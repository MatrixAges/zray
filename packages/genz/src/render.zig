const std = @import("std");
const zx = @import("zx");
const node = @import("node.zig");
const Printer = @import("printer.zig");
const Range = @import("node/stored.zig").Declarations;
const Storage = @import("node/storage.zig");

pub fn render(allocator: std.mem.Allocator, nodes: *@import("node/storage.zig"), declarations: []const node.Declaration) std.mem.Allocator.Error![]u8 {
    return renderStored(allocator, nodes, try nodes.declarations(nodes.allocator, declarations));
}

pub fn renderStored(allocator: std.mem.Allocator, nodes: *@import("node/storage.zig"), selected: Range) std.mem.Allocator.Error![]u8 {
    return renderWithWorkspace(allocator, nodes.allocator, nodes, &.{selected}, false);
}

pub fn renderStoredScoped(allocator: std.mem.Allocator, workspace: std.mem.Allocator, nodes: *@import("node/storage.zig"), ranges: []const Range) std.mem.Allocator.Error![]u8 {
    return renderWithWorkspace(allocator, workspace, nodes, ranges, true);
}

pub fn renderIndices(allocator: std.mem.Allocator, nodes: *@import("node/storage.zig"), indices: []const u32) (std.mem.Allocator.Error || error{InvalidAst})![]u8 {
    if (Generated.available) return Generated.renderIndices(allocator, nodes.allocator, nodes, indices);

    return renderStored(allocator, nodes, try nodes.selectDeclarations(nodes.allocator, indices));
}

fn renderWithWorkspace(allocator: std.mem.Allocator, workspace: std.mem.Allocator, nodes: *@import("node/storage.zig"), ranges: []const Range, comptime scoped: bool) std.mem.Allocator.Error![]u8 {
    if (Generated.available) return Generated.renderStored(allocator, workspace, nodes, ranges, scoped);

    var printer = Printer{ .allocator = allocator, .nodes = nodes };

    defer printer.output.deinit(allocator);

    for (ranges) |range| {
        for (0..range.len) |index| {
            try printer.declaration(nodes.declaration_rows.get(range.start + @as(u32, @intCast(index))));
            try printer.write("\n");
        }
    }

    return printer.output.toOwnedSlice(allocator);
}

/// The rendered chunks are borrowed until copied to the destination allocator.
pub fn generatedChunks(allocator: std.mem.Allocator, workspace: std.mem.Allocator, comptime entry: type, input: entry.Input, comptime rejected: anytype) SourceError(rejected)![]u8 {
    var arena = std.heap.ArenaAllocator.init(workspace);

    defer arena.deinit();

    return copyGeneratedChunks(allocator, arena.allocator(), entry, input, rejected);
}

pub fn copyGeneratedChunks(allocator: std.mem.Allocator, scratch: std.mem.Allocator, comptime entry: type, input: entry.Input, comptime rejected: anytype) SourceError(rejected)![]u8 {
    const rendered = (if (comptime @typeInfo(entry.Input).pointer.size == .slice)
        entry.executeValue(scratch, input)
    else
        zx.columns.invoke(entry.executeValue, scratch, input)) catch |err| switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    if (comptime @TypeOf(rejected) != @TypeOf(null)) {
        if (rendered.rejected) return rejected;

        return chunkBytes(allocator, rendered.chunks orelse return error.OutOfMemory);
    }

    return chunkBytes(allocator, rendered orelse return error.OutOfMemory);
}

fn SourceError(comptime rejected: anytype) type {
    return std.mem.Allocator.Error || if (@TypeOf(rejected) == @TypeOf(null)) error{} else @TypeOf(rejected);
}

pub fn chunkBytes(allocator: std.mem.Allocator, chunks: []const []const u8) std.mem.Allocator.Error![]u8 {
    var size: u64 = 0;

    for (chunks) |chunk| size = std.math.add(u64, size, chunk.len) catch return error.OutOfMemory;

    return measuredBytes(allocator, chunks, size);
}

pub fn measuredBytes(allocator: std.mem.Allocator, chunks: []const []const u8, size: u64) std.mem.Allocator.Error![]u8 {
    const count = std.math.cast(usize, size) orelse return error.OutOfMemory;
    const output = try allocator.alloc(u8, count);
    var cursor: usize = 0;

    for (chunks) |chunk| {
        @memcpy(output[cursor..][0..chunk.len], chunk);

        cursor += chunk.len;
    }

    return output;
}

pub const Generated = struct {
    pub const available = @import("genz_options").generated;
    const selection = @import("generated_printer_selection");
    const Selection = std.meta.Child(selection.Input);
    const Ast = std.meta.Child(std.meta.Elem(@FieldType(Selection, "ast")));
    const Batch = @typeInfo(@typeInfo(@TypeOf(selection.executeValue)).@"fn".return_type.?).error_union.payload;
    const schema = @import("node/columns.zig").Schema;
    const view = @import("node/view.zig");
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

            break :legacy .{
                zx.columns.view(std.meta.Child(@FieldType(Context, "expressions")), module.context.expressions),
                zx.columns.view(std.meta.Child(@FieldType(Context, "forms")), module.context.forms),
            } ++
                (if (@hasField(Module, "extra")) .{zx.columns.view(std.meta.Child(@FieldType(Module, "extra")), module.extra)} else .{}) ++
                (if (@hasField(Module, "expression_forms")) .{zx.columns.view(std.meta.Child(@FieldType(Module, "expression_forms")), module.expression_forms)} else .{});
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

        const input: Selection = .{
            .ast = &.{&ast},
            .span = &.{ .first = first, .count = count },
            .ranges = null,
            .indices = null,
        };

        const batch = (try selectedChunks(workspace, &input)) orelse return error.OutOfMemory;

        try writeMeasured(output, zx.columns.view([]const []const u8, batch.chunks), batch.size);
    }
    pub fn renderStored(allocator: std.mem.Allocator, workspace: std.mem.Allocator, nodes: *Storage, ranges: []const Range, comptime scoped: bool) std.mem.Allocator.Error![]u8 {
        return if (scoped)
            renderStoredRows(allocator, workspace, nodes, .scoped, ranges)
        else
            renderStoredRows(allocator, workspace, nodes, .range, ranges[0]);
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
        const expressions = view.rows(schema.Expressions, &nodes.expressions);
        const statements = view.rows(schema.Statements, &nodes.statements);
        const declaration_rows = view.rows(schema.Declarations, &nodes.declaration_rows);
        const fields = view.members(schema.Fields, &nodes.field_columns);
        const arms = view.members(schema.Arms, &nodes.arm_columns);

        const ast = schema.Ast{
            .expressions = &expressions,
            .statements = &statements,
            .declarations = &declaration_rows,
            .fields = &fields,
            .arms = &arms,
        };

        var arena = zx.Arena.init(workspace);

        defer arena.deinit();

        if (shape == .scoped or (shape == .range and rows.len > 256)) {
            var output: std.ArrayList(u8) = .empty;

            errdefer output.deinit(allocator);

            if (shape == .scoped) {
                for (rows) |range| try appendSpan(allocator, &output, &arena, &ast, range);
            } else {
                try appendSpan(allocator, &output, &arena, &ast, rows);
            }

            return output.toOwnedSlice(allocator);
        }

        const input: Selection = .{
            .ast = &.{&ast},
            .span = if (shape == .range) &.{ .first = rows.start, .count = rows.len } else null,
            .ranges = null,
            .indices = if (shape == .indices) rows else null,
        };

        const result = try selectedChunks(arena.allocator(), &input);
        const batch = result orelse if (comptime shape == .indices) return error.InvalidAst else unreachable;

        return measuredBytes(allocator, batch.chunks, batch.size);
    }
    fn appendSpan(allocator: std.mem.Allocator, output: *std.ArrayList(u8), arena: *zx.Arena, ast: *const Ast, range: Range) std.mem.Allocator.Error!void {
        var offset: u32 = 0;

        while (offset < range.len) {
            const step: u32 = @min(256, range.len - offset);
            const input: Selection = .{ .ast = &.{ast}, .span = &.{ .first = range.start + offset, .count = step }, .ranges = null, .indices = null };
            const batch = (try selectedChunks(arena.allocator(), &input)) orelse unreachable;
            const count = std.math.cast(usize, batch.size) orelse return error.OutOfMemory;

            try output.ensureUnusedCapacity(allocator, count);
            for (batch.chunks) |chunk| output.appendSliceAssumeCapacity(chunk);

            arena.reset(512 << 10);

            offset += step;
        }
    }
    fn selectedChunks(allocator: std.mem.Allocator, input: *const Selection) std.mem.Allocator.Error!Batch {
        return zx.columns.invoke(selection.executeValue, allocator, input) catch |err| return failure(err);
    }
    fn failure(err: anyerror) std.mem.Allocator.Error {
        return switch (err) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
            else => unreachable,
        };
    }
    fn writeMeasured(output: *zx.memory.ByteWriter, chunks: []const []const u8, size: u64) std.mem.Allocator.Error!void {
        const count = std.math.cast(usize, size) orelse return error.OutOfMemory;

        try output.buffer.ensureUnusedCapacity(output.allocator, count);
        for (chunks) |chunk| output.buffer.appendSliceAssumeCapacity(chunk);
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
};
