const std = @import("std");
pub const available = @import("genz_options").generated;
const zx = @import("zx");
const generated = @import("generated_printer_module_range");
const Input = std.meta.Child(generated.Input);
const Ast = std.meta.Child(std.meta.Elem(@FieldType(Input, "ast")));
const Storage = @import("../node/storage.zig");
const stored_view = @import("../node/view.zig");
const schema = @import("../node/columns.zig").Schema;
const Range = @import("../node/stored.zig").Declarations;
const selection = @import("generated_printer_selection");
const Selection = std.meta.Child(selection.Input);
const Ranges = std.meta.Child(@typeInfo(@FieldType(Selection, "ranges")).optional.child);
const Shape = enum { range, scoped, indices };

pub fn render(allocator: std.mem.Allocator, workspace: std.mem.Allocator, comptime Module: type, module: anytype) std.mem.Allocator.Error![]u8 {
    var output: zx.memory.ByteWriter = .{ .allocator = allocator };

    defer output.deinit();

    try write(&output, workspace, Module, module);

    return output.finish();
}

/// Source AST payloads stay borrowed until the unified printer has finished.
pub fn write(output: *zx.memory.ByteWriter, workspace: std.mem.Allocator, comptime Module: type, module: anytype) std.mem.Allocator.Error!void {
    const expression_views = if (@hasField(Module, "context")) legacy: {
        const Context = std.meta.Child(@FieldType(Module, "context"));
        const expressions = zx.columns.view(std.meta.Child(@FieldType(Context, "expressions")), module.context.expressions);
        const forms = zx.columns.view(std.meta.Child(@FieldType(Context, "forms")), module.context.forms);

        if (@hasField(Module, "expression_forms")) {
            const additional = zx.columns.view(std.meta.Child(@FieldType(Module, "expression_forms")), module.expression_forms);

            break :legacy if (@hasField(Module, "extra"))
                .{ expressions, forms, zx.columns.view(std.meta.Child(@FieldType(Module, "extra")), module.extra), additional }

            else
                .{ expressions, forms, additional };
        }

        break :legacy if (@hasField(Module, "extra"))
            .{ expressions, forms, zx.columns.view(std.meta.Child(@FieldType(Module, "extra")), module.extra) }
        else
            .{ expressions, forms };
    } else .{zx.columns.view(std.meta.Child(@FieldType(Module, "expressions")), module.expressions)};

    const declarations = zx.columns.view(std.meta.Child(@FieldType(Module, "declarations")), module.declarations);
    const expression_columns = project(std.meta.Child(@FieldType(Ast, "expressions")), expression_views);
    const statement_columns = project(std.meta.Child(@FieldType(Ast, "statements")), if (@hasField(Module, "statements")) .{zx.columns.view(std.meta.Child(@FieldType(Module, "statements")), module.statements)} else .{});
    const declaration_columns = project(std.meta.Child(@FieldType(Ast, "declarations")), .{declarations});
    const field_columns = project(std.meta.Child(@FieldType(Ast, "fields")), if (@hasField(Module, "fields")) .{zx.columns.view(std.meta.Child(@FieldType(Module, "fields")), module.fields)} else .{});
    const arm_columns = project(std.meta.Child(@FieldType(Ast, "arms")), if (@hasField(Module, "arms")) .{zx.columns.view(std.meta.Child(@FieldType(Module, "arms")), module.arms)} else .{});

    const ast: Ast = .{
        .expressions = &expression_columns,
        .statements = &statement_columns,
        .declarations = &declaration_columns,
        .fields = &field_columns,
        .arms = &arm_columns,
    };

    const first = if (@hasField(Module, "first")) module.first else 0;
    const count = if (@hasField(Module, "count")) module.count else null;
    const chunks = (try rangeChunks(workspace, &ast, first, count)) orelse return error.OutOfMemory;

    try writeChunks(output, chunks);
}

pub fn renderStored(allocator: std.mem.Allocator, workspace: std.mem.Allocator, nodes: *Storage, ranges: []const Range, comptime scoped: bool) std.mem.Allocator.Error![]u8 {
    if (scoped) return renderStoredRows(allocator, workspace, nodes, .scoped, ranges);

    return renderStoredRows(allocator, workspace, nodes, .range, ranges[0]);
}

pub fn renderIndices(allocator: std.mem.Allocator, workspace: std.mem.Allocator, nodes: *Storage, indices: []const u32) (std.mem.Allocator.Error || error{InvalidAst})![]u8 {
    return renderStoredRows(allocator, workspace, nodes, .indices, indices);
}

fn renderStoredRows(
    allocator: std.mem.Allocator,
    workspace: std.mem.Allocator,
    nodes: *Storage,
    comptime shape: Shape,
    rows: switch (shape) {
        .range => Range,
        .scoped => []const Range,
        .indices => []const u32,
    },
) (std.mem.Allocator.Error || if (shape == .indices) error{InvalidAst} else error{})![]u8 {
    const expressions = stored_view.rows(schema.Expressions, &nodes.expressions);
    const statements = stored_view.rows(schema.Statements, &nodes.statements);
    const declaration_rows = stored_view.rows(schema.Declarations, &nodes.declaration_rows);
    const fields = stored_view.members(schema.Fields, &nodes.field_columns);
    const arms = stored_view.members(schema.Arms, &nodes.arm_columns);

    const ast = schema.Ast{
        .expressions = &expressions,
        .statements = &statements,
        .declarations = &declaration_rows,
        .fields = &fields,
        .arms = &arms,
    };

    var arena = zx.Arena.init(workspace);

    defer arena.deinit();

    var output: zx.memory.ByteWriter = .{ .allocator = allocator };

    defer output.deinit();

    if (comptime shape == .range) {
        const chunks = (try rangeChunks(arena.allocator(), &ast, rows.start, rows.len)) orelse unreachable;

        try writeChunks(&output, chunks);
    } else {
        const starts = if (shape == .scoped) zx.memory.borrowReadColumn(u32, "start", rows) else {};
        const lengths = if (shape == .scoped) zx.memory.borrowReadColumn(u32, "len", rows) else {};

        const ranges: Ranges = if (shape == .scoped) .{
            .starts = @ptrCast(&starts),
            .lengths = @ptrCast(&lengths),
            .count = rows.len,
        } else undefined;

        const input: Selection = .{
            .ast = &.{&ast},
            .ranges = if (shape == .scoped) &ranges else null,
            .indices = if (shape == .indices) rows else null,
        };

        const result = zx.columns.invoke(selection.executeValue, arena.allocator(), &input) catch |err| return failure(err);
        const chunks = result orelse if (comptime shape == .indices) return error.InvalidAst else unreachable;

        try writeChunks(&output, chunks);
    }

    return output.finish();
}

fn rangeChunks(allocator: std.mem.Allocator, ast: *const Ast, first: u32, count: ?u32) std.mem.Allocator.Error!?[]const []const u8 {
    const input: Input = .{
        .ast = &.{ast},
        .first = first,
        .count = count,
    };

    return zx.columns.invoke(generated.executeValue, allocator, &input) catch |err| return failure(err);
}

fn failure(err: anyerror) std.mem.Allocator.Error {
    return switch (err) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
        else => unreachable,
    };
}

pub fn writeChunks(output: *zx.memory.ByteWriter, chunks: []const []const u8) std.mem.Allocator.Error!void {
    return writeGroups(output, &.{chunks});
}

pub fn writeGroups(output: *zx.memory.ByteWriter, groups: []const []const []const u8) std.mem.Allocator.Error!void {
    var size: usize = 0;

    for (groups) |chunks| {
        for (chunks) |chunk| size = std.math.add(usize, size, chunk.len) catch return error.OutOfMemory;
    }

    try output.buffer.ensureUnusedCapacity(output.allocator, size);

    for (groups) |chunks| {
        for (chunks) |chunk| output.buffer.appendSliceAssumeCapacity(chunk);
    }
}

fn project(comptime Target: type, sources: anytype) Target {
    @setEvalBranchQuota(100_000);

    var result: Target = undefined;

    inline for (@typeInfo(Target).@"struct".field_names) |name| {
        const Field = @FieldType(Target, name);

        @field(result, name) = found: {
            inline for (sources) |source| {
                if (@hasField(@TypeOf(source), name)) break :found zx.columns.slice(Field, @field(source, name));
            }

            break :found &.{};
        };
    }

    return result;
}
