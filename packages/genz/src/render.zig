const std = @import("std");
const zx = @import("zx");
const Range = @import("node/stored.zig").Declarations;
const Storage = @import("node/storage.zig");
pub const Error = std.mem.Allocator.Error || error{InternalOverflow};

pub fn renderStored(allocator: std.mem.Allocator, nodes: *@import("node/storage.zig"), selected: Range) Error![]u8 {
    return Generated.renderStored(allocator, nodes.allocator, nodes, &.{selected}, false);
}

pub fn renderStoredScoped(allocator: std.mem.Allocator, workspace: std.mem.Allocator, nodes: *@import("node/storage.zig"), ranges: []const Range) Error![]u8 {
    return Generated.renderStored(allocator, workspace, nodes, ranges, true);
}

pub fn renderPureSlices(allocator: std.mem.Allocator, workspace: std.mem.Allocator, bundle: *const @import("zx/modules.zig").PureAstBundle, rows: []const u32) Error![]const []const u8 {
    return Generated.renderPureSlices(allocator, workspace, bundle, rows);
}

pub fn renderPureSpans(allocator: std.mem.Allocator, workspace: std.mem.Allocator, bundle: *const @import("zx/modules.zig").PureAstBundle) Error![]u8 {
    return Generated.renderPureSpans(allocator, workspace, bundle);
}

/// The rendered chunks are borrowed until copied to the destination allocator.
pub fn generatedChunks(allocator: std.mem.Allocator, workspace: std.mem.Allocator, comptime entry: type, input: entry.ValueInput, comptime rejected: anytype) SourceError(rejected)![]u8 {
    var arena = std.heap.ArenaAllocator.init(workspace);

    defer arena.deinit();

    return copyGeneratedChunks(allocator, arena.allocator(), entry, input, rejected);
}

pub fn copyGeneratedChunks(allocator: std.mem.Allocator, scratch: std.mem.Allocator, comptime entry: type, input: entry.ValueInput, comptime rejected: anytype) SourceError(rejected)![]u8 {
    const info = @typeInfo(entry.ValueInput);

    const rendered = (if (comptime info == .pointer and info.pointer.size == .slice)
        entry.executeValue(scratch, input)
    else
        zx.columns.invoke(entry.executeValue, scratch, &input)) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.IntegerOverflow, error.Overflow, error.TableFull => return error.InternalOverflow,
        else => unreachable,
    };

    if (comptime @TypeOf(rejected) != @TypeOf(null)) {
        if (rendered.rejected) return rejected;

        return chunkBytes(allocator, rendered.chunks orelse return error.OutOfMemory);
    }

    return chunkBytes(allocator, rendered orelse return error.OutOfMemory);
}

fn SourceError(comptime rejected: anytype) type {
    return Error || if (@TypeOf(rejected) == @TypeOf(null)) error{} else @TypeOf(rejected);
}

pub fn chunkBytes(allocator: std.mem.Allocator, chunks: []const []const u8) Error![]u8 {
    if (chunks.len == 1) return allocator.dupe(u8, chunks[0]);

    var size: u64 = 0;

    for (chunks) |chunk| size = std.math.add(u64, size, chunk.len) catch return error.OutOfMemory;

    return measuredBytes(allocator, chunks, size);
}

pub fn measuredBytes(allocator: std.mem.Allocator, chunks: []const []const u8, size: u64) Error![]u8 {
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
    const selection = zx.facade.OperationWith(@import("generated_host_facade"), "PrinterSelection", "printer_selection", .{ .wrap_out = true });
    const Selection = zx.facade.DerefOne(selection.Input);
    const AstElem = std.meta.Elem(@FieldType(Selection, "ast"));
    const Ast = zx.facade.DerefOne(AstElem);
    const Batch = @typeInfo(@typeInfo(@TypeOf(selection.executeValue)).@"fn".return_type.?).error_union.payload;
    const schema = @import("node/columns.zig").Schema;
    const view = @import("node/view.zig");
    const Shape = enum { range, scoped };

    pub fn render(allocator: std.mem.Allocator, workspace: std.mem.Allocator, comptime Module: type, module: anytype) Error![]u8 {
        var output: zx.memory.ByteWriter = .{ .allocator = allocator };

        defer output.deinit();

        try write(&output, workspace, Module, module);

        return output.finish();
    }
    /// Source AST payloads stay borrowed until the unified printer has finished.
    pub fn write(output: *zx.memory.ByteWriter, workspace: std.mem.Allocator, comptime Module: type, module: anytype) Error!void {
        const expression_views = if (@hasField(Module, "context")) legacy: {
            const Context = zx.facade.DerefField(Module, "context");

            break :legacy .{
                zx.columns.view(zx.facade.DerefField(Context, "expressions"), module.context.expressions),
                zx.columns.view(zx.facade.DerefField(Context, "forms"), module.context.forms),
            } ++
                (if (@hasField(Module, "extra")) .{zx.columns.view(zx.facade.DerefField(Module, "extra"), module.extra)} else .{}) ++
                (if (@hasField(Module, "expression_forms")) .{zx.columns.view(zx.facade.DerefField(Module, "expression_forms"), module.expression_forms)} else .{});
        } else .{zx.columns.view(zx.facade.DerefField(Module, "expressions"), module.expressions)};

        const declarations = zx.columns.view(zx.facade.DerefField(Module, "declarations"), module.declarations);
        const expression_columns = project(zx.facade.DerefField(Ast, "expressions"), expression_views);
        const statement_columns = project(zx.facade.DerefField(Ast, "statements"), if (@hasField(Module, "statements")) .{zx.columns.view(zx.facade.DerefField(Module, "statements"), module.statements)} else .{});
        const declaration_columns = project(zx.facade.DerefField(Ast, "declarations"), .{declarations});
        const field_columns = project(zx.facade.DerefField(Ast, "fields"), if (@hasField(Module, "fields")) .{zx.columns.view(zx.facade.DerefField(Module, "fields"), module.fields)} else .{});
        const arm_columns = project(zx.facade.DerefField(Ast, "arms"), if (@hasField(Module, "arms")) .{zx.columns.view(zx.facade.DerefField(Module, "arms"), module.arms)} else .{});

        const ast: Ast = .{
            .expressions = zx.facade.ref(@FieldType(Ast, "expressions"), &expression_columns),
            .statements = zx.facade.ref(@FieldType(Ast, "statements"), &statement_columns),
            .declarations = zx.facade.ref(@FieldType(Ast, "declarations"), &declaration_columns),
            .fields = zx.facade.ref(@FieldType(Ast, "fields"), &field_columns),
            .arms = zx.facade.ref(@FieldType(Ast, "arms"), &arm_columns),
        };

        const first = if (@hasField(Module, "first")) module.first else 0;
        const count: ?u32 = if (@hasField(Module, "count")) module.count else null;
        const available = std.math.cast(u32, declaration_columns.tags.len) orelse return error.OutOfMemory;

        if (first > available) return error.OutOfMemory;

        const length = count orelse available - first;

        if (length > available - first) return error.OutOfMemory;

        var arena = zx.Arena.init(workspace);

        defer arena.deinit();

        const start = output.buffer.items.len;
        errdefer output.buffer.items.len = start;

        try appendSpan(output.allocator, &output.buffer, &arena, &ast, .{ .start = first, .len = length });
    }
    pub fn renderStored(allocator: std.mem.Allocator, workspace: std.mem.Allocator, nodes: *Storage, ranges: []const Range, comptime scoped: bool) Error![]u8 {
        return if (scoped)
            renderStoredRows(allocator, workspace, nodes, .scoped, ranges)
        else
            renderStoredRows(allocator, workspace, nodes, .range, ranges[0]);
    }

    const BorrowedAst = struct {
        expressions: schema.Expressions,
        statements: schema.Statements,
        declarations: schema.Declarations,
        fields: schema.Fields,
        arms: schema.Arms,
        fn init(nodes: *const Storage) @This() {
            return .{ .expressions = view.rows(schema.Expressions, &nodes.expressions), .statements = view.rows(schema.Statements, &nodes.statements), .declarations = view.rows(schema.Declarations, &nodes.declaration_rows), .fields = view.members(schema.Fields, &nodes.field_columns), .arms = view.members(schema.Arms, &nodes.arm_columns) };
        }
        fn bind(self: *const @This()) schema.Ast {
            return .{ .expressions = zx.facade.ref(@FieldType(schema.Ast, "expressions"), &self.expressions), .statements = zx.facade.ref(@FieldType(schema.Ast, "statements"), &self.statements), .declarations = zx.facade.ref(@FieldType(schema.Ast, "declarations"), &self.declarations), .fields = zx.facade.ref(@FieldType(schema.Ast, "fields"), &self.fields), .arms = zx.facade.ref(@FieldType(schema.Ast, "arms"), &self.arms) };
        }
    };
    fn chunksForSpan(allocator: std.mem.Allocator, ast: *const schema.Ast, first: u32, count: u32) Error!@typeInfo(Batch).optional.child {
        const span_value: zx.facade.DerefOptionalField(Selection, "span") = .{ .first = first, .count = count };
        const ast_item = zx.facade.ref(AstElem, ast);

        return (try selectedChunks(allocator, &.{ .ast = &.{ast_item}, .span = zx.facade.ref(@FieldType(Selection, "span"), &span_value), .ranges = null, .indices = null, .slices = null })) orelse return error.OutOfMemory;
    }
    pub fn renderPureSlices(allocator: std.mem.Allocator, workspace: std.mem.Allocator, bundle: *const @import("zx/modules.zig").PureAstBundle, rows: []const u32) Error![]const []const u8 {
        const ast = bundle.asPrinterAst();
        const ast_item = zx.facade.ref(AstElem, &ast);
        var arena = zx.Arena.init(workspace);

        defer arena.deinit();

        const batch = (try selectedChunks(arena.allocator(), &.{ .ast = &.{ast_item}, .span = null, .ranges = null, .indices = null, .slices = rows })) orelse return error.OutOfMemory;
        const size = std.math.cast(usize, batch.size) orelse return error.OutOfMemory;
        const text = try allocator.alloc(u8, size);

        errdefer allocator.free(text);

        const sources = try allocator.alloc([]const u8, batch.chunks.len);
        var cursor: usize = 0;

        for (batch.chunks, sources) |chunk, *dst| {
            @memcpy(text[cursor..][0..chunk.len], chunk);

            dst.* = if (chunk.len == 0) &.{} else text[cursor .. cursor + chunk.len];
            cursor += chunk.len;
        }

        return sources;
    }
    pub fn renderPureSpans(allocator: std.mem.Allocator, workspace: std.mem.Allocator, bundle: *const @import("zx/modules.zig").PureAstBundle) Error![]u8 {
        const ast = bundle.asPrinterAst();
        var arena = zx.Arena.init(workspace);

        defer arena.deinit();

        var output: std.ArrayList(u8) = .empty;

        errdefer output.deinit(allocator);

        for (bundle.range_starts, bundle.range_lens) |start, len| {
            try appendSpan(allocator, &output, &arena, &ast, .{ .start = start, .len = len });
        }

        return output.toOwnedSlice(allocator);
    }
    fn renderStoredRows(
        allocator: std.mem.Allocator,
        workspace: std.mem.Allocator,
        nodes: *Storage,
        comptime shape: Shape,
        rows: switch (shape) {
            .range => Range,
            .scoped => []const Range,
        },
    ) Error![]u8 {
        const borrowed = BorrowedAst.init(nodes);
        const ast = borrowed.bind();
        var arena = zx.Arena.init(workspace);

        defer arena.deinit();

        if (shape == .scoped or (shape == .range and rows.len > 256)) {
            var output: std.ArrayList(u8) = .empty;

            errdefer output.deinit(allocator);

            if (shape == .scoped) {
                for (rows) |range| try appendSpan(allocator, &output, &arena, &ast, range);
            } else try appendSpan(allocator, &output, &arena, &ast, rows);

            return output.toOwnedSlice(allocator);
        }

        const batch = try chunksForSpan(arena.allocator(), &ast, rows.start, rows.len);

        return measuredBytes(allocator, batch.chunks, batch.size);
    }
    fn appendSpan(allocator: std.mem.Allocator, output: *std.ArrayList(u8), arena: *zx.Arena, ast: *const Ast, range: Range) Error!void {
        var offset: u32 = 0;

        while (offset < range.len) {
            const step: u32 = @min(256, range.len - offset);
            const batch = try chunksForSpan(arena.allocator(), ast, range.start + offset, step);
            const size = std.math.cast(usize, batch.size) orelse return error.OutOfMemory;

            if (output.capacity == 0) {
                const batches = (range.len - offset + step - 1) / step;

                try output.ensureTotalCapacityPrecise(allocator, if (batches > 1) size *| batches else size);
            } else try output.ensureUnusedCapacity(allocator, size);

            for (batch.chunks) |chunk| output.appendSliceAssumeCapacity(chunk);

            arena.reset(512 << 10);

            offset += step;
        }
    }
    fn selectedChunks(allocator: std.mem.Allocator, input: *const Selection) Error!Batch {
        return zx.columns.invoke(selection.executeValue, allocator, input) catch |err| return failure(err);
    }

    fn failure(err: anyerror) Error {
        return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.Overflow, error.IntegerOverflow, error.TableFull => error.InternalOverflow,
            else => unreachable,
        };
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
