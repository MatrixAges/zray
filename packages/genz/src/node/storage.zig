const std = @import("std");
const zx = @import("zx");
const node = @import("../node.zig");
const Rows = @import("columns.zig").Rows;
const Columns = @import("columns.zig").Columns;
const payloads = @import("import_payloads.zig");
const Plain = payloads.Plain;
const Header = packed struct(u64) { offset: u32, tag: u32 };
const schema = @import("columns.zig").Schema;
pub const stored = @import("stored.zig");

const Self = @This();

allocator: std.mem.Allocator,
expressions: Rows(stored.Value(node.Expression), schema.Expressions) = .init(),
statements: Rows(stored.Value(node.Statement), schema.Statements) = .init(),
declaration_rows: Rows(stored.Value(node.Declaration), schema.Declarations) = .init(),
field_columns: Columns(node.Field, schema.Fields, "") = .init(),
arm_columns: Columns(node.SelectionArm, schema.Arms, "") = .init(),
pub fn init(allocator: std.mem.Allocator) Self {
    return .{ .allocator = allocator };
}

pub fn append(self: *Self, allocator: std.mem.Allocator, value: node.Expression) std.mem.Allocator.Error!node.ExpressionId {
    return @fromBackingInt(try self.appendDirect(allocator, "expressions", @as([]const node.Expression, &.{value})));
}

pub fn get(self: *const Self, id: node.ExpressionId) stored.Value(node.Expression) {
    return self.expressions.get(@backingInt(id));
}

pub fn block(self: *Self, allocator: std.mem.Allocator, values: []const node.Statement) std.mem.Allocator.Error!node.Block {
    return .{
        .start = try self.appendDirect(allocator, "statements", values),
        .len = @intCast(values.len),
    };
}

pub fn fields(self: *Self, allocator: std.mem.Allocator, values: []const node.Field) std.mem.Allocator.Error!stored.Fields {
    const start: u32 = @intCast(self.field_columns.count());

    try Plain.appendBorrowedRows(allocator, &self.field_columns, values);

    return .{ .start = start, .len = @intCast(values.len) };
}

pub fn arms(self: *Self, allocator: std.mem.Allocator, values: []const node.SelectionArm) std.mem.Allocator.Error!stored.Arms {
    const start: u32 = @intCast(self.arm_columns.count());

    try Plain.appendBorrowedRows(allocator, &self.arm_columns, values);

    return .{ .start = start, .len = @intCast(values.len) };
}

pub fn declarations(self: *Self, allocator: std.mem.Allocator, values: []const node.Declaration) std.mem.Allocator.Error!stored.Declarations {
    return .{
        .start = try self.appendDirect(allocator, "declaration_rows", values),
        .len = @intCast(values.len),
    };
}

fn appendDirect(self: *Self, allocator: std.mem.Allocator, comptime field: []const u8, values: anytype) std.mem.Allocator.Error!u32 {
    const entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "DirectAstRange", "direct_ast_range");
    const table = &@field(self, field);
    const start = table.tags.items.len;

    if (values.len == 0) return @intCast(start);
    if (values.len > std.math.maxInt(u32) - start) return error.OutOfMemory;
    try table.tags.ensureUnusedCapacity(allocator, values.len);
    try table.offsets.ensureUnusedCapacity(allocator, values.len);

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var local: [256]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&local, arena.allocator());
    const headers = try scratch.allocator().alloc(u64, values.len);
    var count: usize = 0;

    for (values, headers) |source, *packed_header| {
        const value = stored.copy(self, allocator, source) catch break;
        const header = table.prepare(allocator, value) catch break;
        packed_header.* = @bitCast(Header{ .offset = header.offset, .tag = @backingInt(header.tag) });
        count += 1;
    }

    const input: std.meta.Child(entry.Input) = .{ .headers = headers[0..count], .requested = values.len };

    const result = @import("zx").columns.invoke(entry.executeValue, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    payloads.appendHeaders(table, result.tags, result);

    return if (result.complete) @intCast(start) else error.OutOfMemory;
}
