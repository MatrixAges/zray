const std = @import("std");
const node = @import("../node.zig");
const view = @import("../node/view.zig");
const Lower = @import("lower.zig");
const File = @This();

pub fn lower(self: *Lower, with_io: bool) Lower.Error!node.ExpressionId {
    if (!@import("genz_options").generated_analysis) return @import("allocator_seed.zig").lower(self, with_io);

    const entry = @import("generated_allocator_type");
    const Input = std.meta.Child(entry.Input);

    const bases: std.meta.Child(@FieldType(Input, "bases")) = .{
        .capture = null,
        .expression_base = @intCast(self.builder.nodes.expressions.tags.items.len),
        .statement_base = @intCast(self.builder.nodes.statements.tags.items.len),
        .field_base = @intCast(self.builder.nodes.field_columns.count()),
        .serial = self.serial,
    };

    const input: Input = .{
        .with_io = with_io,
        .bases = &bases,
        .declaration_base = @intCast(self.builder.nodes.declaration_rows.tags.items.len),
    };

    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const result = entry.executeIn(memory.allocator(), &input) catch |err| return failure(err);

    if (!result.valid) return error.OutOfMemory;

    const values = view.join(result.expressions.*, result.forms.*);
    const expressions = view.join(values, result.extra.*);

    try append(self, &self.builder.nodes.expressions, &expressions);
    try append(self, &self.builder.nodes.statements, result.statements);
    try append(self, &self.builder.nodes.declaration_rows, result.declarations);

    _ = @import("../node/import_fields.zig").appendBorrowingText(self.allocator, &self.builder.nodes.field_columns, result.fields) catch |err| return failure(err);

    return @fromBackingInt(result.root);
}

fn append(self: *Lower, target: anytype, source: anytype) Lower.Error!void {
    @import("../node/import_rows.zig").appendBorrowingText(self.allocator, target, source) catch |err| return failure(err);
}

fn failure(err: anyerror) Lower.Error {
    return switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        else => unreachable,
    };
}

pub const Tasks = struct {
    const ir = @import("zx").ir;

    /// Which functions start tasks, themselves or through the functions they call.
    pub fn functions(allocator: std.mem.Allocator, program: ir.Program) std.mem.Allocator.Error![]const bool {
        const result = try allocator.alloc(bool, program.functions.count());

        for (0..program.functions.count()) |index| {
            const function = program.functions.at(index);
            result[index] = uses(function.expressions, result[0..index], index);
        }

        return result;
    }
    /// Whether the entry body needs the task allocator, given `functions` of the same program.
    pub fn required(program: ir.Program, task_functions: []const bool) bool {
        return uses(program.expressions, task_functions, null);
    }

    fn uses(expressions: ir.ExpressionTable, task_functions: []const bool, self_function: ?usize) bool {
        for (0..expressions.count()) |expression_index| {
            if (expressions.concurrent(expression_index)) return true;
            if (expressions.callee(expression_index)) |function| if (@backingInt(function) != self_function and (@backingInt(function) >= task_functions.len or task_functions[@backingInt(function)])) return true;
        }

        return false;
    }
    pub fn initialize(self: *Lower, body: *std.ArrayList(node.Statement)) Lower.Error!void {
        const fields = try self.allocator.dupe(node.Field, &.{
            .{ .name = "child", .value = try self.call(try self.field(try self.builder.identifier("arena"), "allocator"), &.{}, false) },
            .{ .name = "io", .value = try self.builder.identifier("io") },
            .{ .name = "mutex", .value = try self.builder.expression(.{ .enum_literal = "init" }) },
        });

        try self.task_declarations.append(self.allocator, .{ .constant = .{ .name = "zx_task_allocator", .value = try File.lower(self, true) } });
        try body.append(self.allocator, .{ .variable = .{ .name = "task_allocator", .value = try self.builder.expression(.{ .object = .{ .type_expr = try self.builder.identifier("zx_task_allocator"), .fields = fields } }) } });
        try body.append(self.allocator, .{ .constant = .{ .name = "allocator", .value = try self.call(try self.field(try self.builder.identifier("task_allocator"), "allocator"), &.{}, false) } });
    }
};
