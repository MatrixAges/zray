const std = @import("std");
const zx = @import("zx");
pub const Error = std.mem.Allocator.Error || error{InternalOverflow};

pub const Schema = struct {
    const printer = zx.facade.OperationWith(@import("generated_host_facade"), "PrinterSelection", "printer_selection", .{ .wrap_out = true });
    pub const Ast = zx.facade.DerefOne(std.meta.Elem(@FieldType(zx.facade.DerefOne(printer.Input), "ast")));
    pub const Expressions = table("expressions");
    pub const Statements = table("statements");
    pub const Declarations = table("declarations");
    pub const Fields = table("fields");
    pub const Arms = table("arms");

    fn table(comptime name: []const u8) type {
        return zx.facade.DerefField(Ast, name);
    }
};

pub const PureAstBundle = struct {
    const schema = Schema;
    pub const render = Generated;
    expressions: schema.Expressions,
    statements: schema.Statements,
    declarations: schema.Declarations,
    fields: schema.Fields,
    arms: schema.Arms,
    range_starts: []const u32,
    range_lens: []const u32,
    pub fn fromSource(source: anytype, range_starts: []const u32, range_lens: []const u32) PureAstBundle {
        return .{ .expressions = zx.columns.view(schema.Expressions, source.expressions), .statements = zx.columns.view(schema.Statements, source.statements), .declarations = zx.columns.view(schema.Declarations, source.declarations), .fields = zx.columns.view(schema.Fields, source.fields), .arms = zx.columns.view(schema.Arms, source.arms), .range_starts = range_starts, .range_lens = range_lens };
    }
    pub fn collectRegularCalls(self: *const PureAstBundle, allocator: std.mem.Allocator) Error![]const []const u8 {
        const expr = self.expressions;
        var names: std.StringArrayHashMapUnmanaged(void) = .empty;

        defer names.deinit(allocator);

        for (expr.tags, expr.offsets) |tag, offset| {
            if (tag != .Field or !std.mem.eql(u8, expr.field_name[offset], "call")) continue;

            const path = self.regularModule(expr.field_target[offset]) orelse continue;
            const name = if (std.mem.endsWith(u8, path, ".zig")) path[0 .. path.len - 4] else path;

            try names.put(allocator, name, {});
        }

        return Rendered.dupeCalls(allocator, names.keys());
    }
    fn regularModule(self: *const PureAstBundle, row: usize) ?[]const u8 {
        const expr = self.expressions;

        if (expr.tags[row] != .Field) return self.importName(row);

        const offset = expr.offsets[row];
        const base = expr.field_target[offset];

        if (expr.tags[base] == .Identifier) {
            if (!std.mem.eql(u8, expr.identifier[expr.offsets[base]], "zx_fns")) return null;
        } else {
            const path = self.importName(base) orelse return null;

            if (!std.mem.eql(u8, path, "functions.zig")) return null;
        }

        return expr.field_name[offset];
    }
    fn importName(self: *const PureAstBundle, row: usize) ?[]const u8 {
        const expr = self.expressions;
        const offset = expr.offsets[row];

        if (expr.tags[row] != .Builtin or expr.builtin_name[offset] != .Import) return null;

        const args = expr.builtin_arguments[offset];

        if (args.len != 1 or expr.tags[args[0]] != .String) return null;

        return expr.string[expr.offsets[args[0]]];
    }

    pub fn referencesImport(self: *const PureAstBundle, module_name: []const u8) bool {
        for (0..self.expressions.tags.len) |row| if (self.importName(row)) |path| {
            if (std.mem.eql(u8, path, module_name)) return true;
        };

        return false;
    }

    pub fn Borrowed(comptime Target: type) type {
        return struct {
            expressions: zx.facade.DerefField(Target, "expressions"),
            statements: zx.facade.DerefField(Target, "statements"),
            declarations: zx.facade.DerefField(Target, "declarations"),
            fields: zx.facade.DerefField(Target, "fields"),
            arms: zx.facade.DerefField(Target, "arms"),
            pub fn bind(self: *const @This()) Target {
                return .{ .expressions = zx.facade.ref(@FieldType(Target, "expressions"), &self.expressions), .statements = zx.facade.ref(@FieldType(Target, "statements"), &self.statements), .declarations = zx.facade.ref(@FieldType(Target, "declarations"), &self.declarations), .fields = zx.facade.ref(@FieldType(Target, "fields"), &self.fields), .arms = zx.facade.ref(@FieldType(Target, "arms"), &self.arms) };
            }
        };
    }

    pub fn borrow(self: *const PureAstBundle, comptime Target: type) Borrowed(Target) {
        const B = Borrowed(Target);

        return .{ .expressions = zx.columns.view(@FieldType(B, "expressions"), self.expressions), .statements = zx.columns.view(@FieldType(B, "statements"), self.statements), .declarations = zx.columns.view(@FieldType(B, "declarations"), self.declarations), .fields = zx.columns.view(@FieldType(B, "fields"), self.fields), .arms = zx.columns.view(@FieldType(B, "arms"), self.arms) };
    }
    pub fn asPrinterAst(self: *const PureAstBundle) schema.Ast {
        return .{ .expressions = zx.facade.ref(@FieldType(schema.Ast, "expressions"), &self.expressions), .statements = zx.facade.ref(@FieldType(schema.Ast, "statements"), &self.statements), .declarations = zx.facade.ref(@FieldType(schema.Ast, "declarations"), &self.declarations), .fields = zx.facade.ref(@FieldType(schema.Ast, "fields"), &self.fields), .arms = zx.facade.ref(@FieldType(schema.Ast, "arms"), &self.arms) };
    }
};

fn failure(err: anyerror) Error {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => error.InternalOverflow,
        else => unreachable,
    };
}

pub fn renderPureSlices(allocator: std.mem.Allocator, workspace: std.mem.Allocator, bundle: *const PureAstBundle, rows: []const u32) Error![]const []const u8 {
    return Generated.renderPureSlices(allocator, workspace, bundle, rows);
}

pub fn renderPureSpans(allocator: std.mem.Allocator, workspace: std.mem.Allocator, bundle: *const PureAstBundle) Error![]u8 {
    return Generated.renderPureSpans(allocator, workspace, bundle);
}

pub const renderPureSlicesWith = Generated.renderPureSlicesWith;
pub const renderPureSpansWith = Generated.renderPureSpansWith;

pub const Rendered = struct {
    source: []u8,
    uses_standard: bool,
    regular_calls: []const []const u8 = &.{},
    pub fn dupeCalls(allocator: std.mem.Allocator, calls: []const []const u8) Error![]const []const u8 {
        const result = try allocator.alloc([]const u8, calls.len);
        var count: usize = 0;

        errdefer allocator.free(result);
        errdefer for (result[0..count]) |name| allocator.free(name);

        for (calls, result) |name, *slot| {
            slot.* = try allocator.dupe(u8, name);
            count += 1;
        }

        return result;
    }
    pub fn takeSource(self: Rendered, allocator: std.mem.Allocator) []u8 {
        for (self.regular_calls) |name| allocator.free(name);

        allocator.free(self.regular_calls);

        return self.source;
    }
};

pub fn renderPureOp(allocator: std.mem.Allocator, backing: std.mem.Allocator, comptime op: type, input: anytype) Error![]u8 {
    return (try renderPureOpRendered(allocator, backing, op, input)).takeSource(allocator);
}

pub fn renderPureOpRendered(allocator: std.mem.Allocator, backing: std.mem.Allocator, comptime op: type, input: anytype) Error!Rendered {
    return renderPureOpRenderedWith(allocator, backing, op, input, true);
}

pub fn renderPureOpRenderedWith(allocator: std.mem.Allocator, backing: std.mem.Allocator, comptime op: type, input: anytype, compact: bool) Error!Rendered {
    var arena = zx.Arena.init(backing);

    defer arena.deinit();

    const output = op.executeCanonical(arena.allocator(), input) catch |err| return failure(err);

    if (!output.valid) return error.OutOfMemory;

    const bundle = output.bundle orelse return error.OutOfMemory;
    const pure = PureAstBundle.fromSource(bundle.ast, bundle.range_starts, bundle.range_lens);
    const source = try renderPureSpansWith(allocator, backing, &pure, compact);

    errdefer allocator.free(source);

    return .{ .source = source, .uses_standard = pure.referencesImport("zxc_standard"), .regular_calls = try pure.collectRegularCalls(allocator) };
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
        zx.columns.invoke(entry.executeValue, scratch, &input)) catch |err| return failure(err);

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
    const schema = Schema;
    const Range = struct { start: u32, len: u32 };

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

        try appendSpan(output.allocator, &output.buffer, &arena, &ast, .{ .start = first, .len = length }, true);
    }
    fn chunksForSpan(allocator: std.mem.Allocator, ast: *const schema.Ast, first: u32, count: u32, compact: bool) Error!@typeInfo(Batch).optional.child {
        const span_value: zx.facade.DerefOptionalField(Selection, "span") = .{ .first = first, .count = count };
        const ast_item = zx.facade.ref(AstElem, ast);

        return (try selectedChunks(allocator, &.{
            .ast = &.{ast_item},
            .compact = compact,
            .span = zx.facade.ref(@FieldType(Selection, "span"), &span_value),
            .ranges = null,
            .indices = null,
            .slices = null,
        })) orelse return error.OutOfMemory;
    }
    pub fn renderPureSlices(allocator: std.mem.Allocator, workspace: std.mem.Allocator, bundle: *const PureAstBundle, rows: []const u32) Error![]const []const u8 {
        return Generated.renderPureSlicesWith(allocator, workspace, bundle, rows, true);
    }
    pub fn renderPureSlicesWith(allocator: std.mem.Allocator, workspace: std.mem.Allocator, bundle: *const PureAstBundle, rows: []const u32, compact: bool) Error![]const []const u8 {
        if (rows.len == 0) return &.{};

        const ast = bundle.asPrinterAst();
        const ast_item = zx.facade.ref(AstElem, &ast);
        var arena = zx.Arena.init(workspace);

        defer arena.deinit();

        const sources = try allocator.alloc([]const u8, rows.len);

        errdefer allocator.free(sources);

        var batch_slabs: std.ArrayList([]u8) = .empty;

        defer batch_slabs.deinit(workspace);
        errdefer for (batch_slabs.items) |slab| allocator.free(slab);

        var offset: usize = 0;

        while (offset < rows.len) : (offset += 256) {
            const end = @min(offset + 256, rows.len);

            const batch = (try selectedChunks(arena.allocator(), &.{
                .ast = &.{ast_item},
                .compact = compact,
                .span = null,
                .ranges = null,
                .indices = null,
                .slices = rows[offset..end],
            })) orelse return error.OutOfMemory;

            if (batch.chunks.len != end - offset) return error.OutOfMemory;

            const size = std.math.cast(usize, batch.size) orelse return error.OutOfMemory;

            if (size == 0) {
                @memset(sources[offset..end], &.{});
            } else {
                const text = try allocator.alloc(u8, size);

                batch_slabs.append(workspace, text) catch |err| {
                    allocator.free(text);

                    return err;
                };

                var cursor: usize = 0;

                for (batch.chunks, 0..) |chunk, i| {
                    @memcpy(text[cursor..][0..chunk.len], chunk);

                    sources[offset + i] = if (chunk.len == 0) &.{} else text[cursor .. cursor + chunk.len];
                    cursor += chunk.len;
                }
            }

            arena.reset(512 << 10);
        }

        return sources;
    }
    pub fn renderPureSpans(allocator: std.mem.Allocator, workspace: std.mem.Allocator, bundle: *const PureAstBundle) Error![]u8 {
        return Generated.renderPureSpansWith(allocator, workspace, bundle, true);
    }
    pub fn renderPureSpansWith(allocator: std.mem.Allocator, workspace: std.mem.Allocator, bundle: *const PureAstBundle, compact: bool) Error![]u8 {
        const ast = bundle.asPrinterAst();
        var arena = zx.Arena.init(workspace);

        defer arena.deinit();

        var output: std.ArrayList(u8) = .empty;

        errdefer output.deinit(allocator);

        for (bundle.range_starts, bundle.range_lens) |start, len| {
            try appendSpan(allocator, &output, &arena, &ast, .{ .start = start, .len = len }, compact);
        }

        return output.toOwnedSlice(allocator);
    }
    fn appendSpan(allocator: std.mem.Allocator, output: *std.ArrayList(u8), arena: *zx.Arena, ast: *const Ast, range: Range, compact: bool) Error!void {
        var offset: u32 = 0;

        while (offset < range.len) {
            const step: u32 = @min(256, range.len - offset);
            const batch = try chunksForSpan(arena.allocator(), ast, range.start + offset, step, compact);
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
