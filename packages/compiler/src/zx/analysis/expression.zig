const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Parsed = @import("../frontend/parse_expression.zig").Parsed;
const Analyzer = @import("analyzer.zig");
const Types = @import("types.zig");
const ProgramResult = @import("analyze.zig").Result;
pub const Binding = struct { name: []const u8, type_id: ir.TypeId };
pub const BindingStorage = std.MultiArrayList(Binding);

pub const BindingColumns = struct {
    names: []const []const u8 = &.{},
    types: []const ir.TypeId = &.{},
    pub fn view(rows: BindingStorage.Slice) BindingColumns {
        return .{ .names = rows.items(.name), .types = rows.items(.type_id) };
    }

    pub fn at(self: BindingColumns, index: usize) Binding {
        return .{ .name = self.names[index], .type_id = self.types[index] };
    }
};

/// `borrow_types` states that `types` comes from validated programs and outlives the result: the result then
/// borrows its strings, and the table is re-validated only in internal builds. `type_storage`, with `borrow_types`,
/// is the storage `types` views whole: the expression then extends it in place rather than copying the table. The
/// caller can provide `type_allocator` to keep the extended storage alive independently of the result arena.
/// When `borrow_native_modules` is set, the native module table must also outlive the result.
/// Linking programs reserve symbol 0 for the environment. Their value bindings follow consecutively in
/// `bindings` order. Unit bindings do not allocate a symbol.
pub const Options = struct {
    types: ir.TypeTable = .{},
    borrow_types: bool = false,
    type_storage: ?*ir.TypeStorage = null,
    type_allocator: ?std.mem.Allocator = null,
    native_modules: ir.NativeModuleTable = .{},
    borrow_native_modules: bool = false,
    aliases: []const ir.Export = &.{},
    alias_columns: ?BindingColumns = null,
    constants: []const ir.Constant = &.{},
    bindings: []const Binding = &.{},
    binding_columns: ?BindingColumns = null,
    unit_bindings: []const []const u8 = &.{},
    nonnull_bindings: []const []const u8 = &.{},
    expected: ?ir.TypeId = null,
    scratch_backing: ?std.mem.Allocator = null,
    pub fn bindingCount(self: Options) usize {
        return if (self.binding_columns) |columns| columns.names.len else self.bindings.len;
    }

    pub fn bindingAt(self: Options, index: usize) Binding {
        return if (self.binding_columns) |columns| columns.at(index) else self.bindings[index];
    }
    pub fn aliasRows(self: Options, allocator: std.mem.Allocator) std.mem.Allocator.Error![]const ir.Export {
        const columns = self.alias_columns orelse return self.aliases;
        const rows = try allocator.alloc(ir.Export, columns.names.len);

        for (rows, columns.names, columns.types) |*row, name, type_id| {
            row.* = .{ .name = name, .type_id = type_id };
        }

        return rows;
    }
};

pub const Expression = struct { types: ir.TypeTable, symbols: ir.SymbolTable, expressions: ir.ExpressionTable, value: ir.ExprId };

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    value: union(enum) { expression: Expression, diagnostic: zx.Diagnostic },
    pub fn deinit(self: *Result) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

pub fn analyze(allocator: std.mem.Allocator, parsed: Parsed, options: Options) std.mem.Allocator.Error!Result {
    if (@import("../frontend/parse_expression.zig").ExpressionInput.indexed_enabled) return Generated.analyze(allocator, parsed, options);

    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    var reporter: zx.Reporter = .{};

    const expression = analyzeIn(arena.allocator(), parsed, options, &reporter) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return .{ .arena = arena, .value = .{ .diagnostic = reporter.diagnostic.? } };
    };

    return .{ .arena = arena, .value = .{ .expression = expression } };
}

fn analyzeIn(allocator: std.mem.Allocator, parsed: Parsed, options: Options, reporter: *zx.Reporter) zx.Error!Expression {
    if (options.types.count() != 0 and !@import("../ir/validate.zig").validateTypes(options.types)) return reporter.fail(.contract, parsed.expression.span, "invalid shared type table");

    const aliases = try options.aliasRows(allocator);

    defer if (options.alias_columns != null) allocator.free(aliases);

    var analyzer = Analyzer{
        .allocator = allocator,
        .reporter = reporter,
        .constants = options.constants,
        .types = .{ .allocator = allocator, .reporter = reporter, .declarations = &.{}, .aliases = aliases },
    };

    try analyzer.types.items.appendDelta(allocator, try @import("semantic/merging/commit.zig").copy(allocator, options.types));
    try analyzer.types.initialize();
    if (!@import("constants/input.zig").nativeValid(analyzer.types.items.view(), options.constants)) return reporter.fail(.contract, parsed.expression.span, "invalid typed constant bindings");
    try checkAliases(aliases, analyzer.types.items.count(), reporter, parsed.expression.span);
    for (options.unit_bindings) |name| try @import("analyzer.zig").ExpressionBindings.bindUnit(&analyzer, .{ .text = name, .span = parsed.expression.span });

    for (0..options.bindingCount()) |index| {
        const binding = options.bindingAt(index);

        if (@backingInt(binding.type_id) >= analyzer.types.items.count()) return reporter.fail(.contract, parsed.expression.span, "expression binding type is missing from the shared type table");
        try @import("analyzer.zig").ExpressionBindings.bind(&analyzer, .{ .text = binding.name, .span = parsed.expression.span }, binding.type_id);
    }

    if (options.expected) |expected| {
        if (@backingInt(expected) >= analyzer.types.items.count()) return reporter.fail(.contract, parsed.expression.span, "expected type is missing from the shared type table");
    }

    const value = try analyzer.expression(parsed.expression, options.expected);

    return .{
        .types = try analyzer.types.items.finish(allocator),
        .symbols = try analyzer.symbols.finish(allocator),
        .expressions = try analyzer.nodes.finish(allocator),
        .value = value,
    };
}

pub fn checkAliases(aliases: []const ir.Export, count: usize, reporter: *zx.Reporter, span: zx.Span) zx.Error!void {
    for (aliases) |alias| {
        if (@backingInt(alias.type_id) >= count) return reporter.fail(.contract, span, "expression type alias is missing from the shared type table");
    }
}

pub fn compile(allocator: std.mem.Allocator, parsed: Parsed, options: Options) std.mem.Allocator.Error!ProgramResult {
    return compileStage(allocator, parsed, options, false);
}

pub fn compileForLinking(allocator: std.mem.Allocator, parsed: Parsed, options: Options) std.mem.Allocator.Error!ProgramResult {
    return compileStage(allocator, parsed, options, true);
}

pub fn compileInput(allocator: std.mem.Allocator, input: *const @import("../frontend/parse_expression.zig").ExpressionInput.Result, options: Options, comptime linking: bool) std.mem.Allocator.Error!ProgramResult {
    return switch (input.*) {
        .native => |result| compileStage(allocator, result.value.parsed, options, linking),
        .indexed => |result| if (@import("../frontend/parse_expression.zig").ExpressionInput.indexed_enabled)
            Generated.compile(allocator, result, options, linking)
        else
            unreachable,
    };
}

fn compileStage(allocator: std.mem.Allocator, parsed: anytype, options: Options, comptime linking: bool) std.mem.Allocator.Error!ProgramResult {
    if (@import("../frontend/parse_expression.zig").ExpressionInput.indexed_enabled) return Generated.compile(allocator, parsed, options, linking);

    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    var reporter: zx.Reporter = .{};

    const program = buildSeedProgram(arena.allocator(), parsed, options, &reporter, linking) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return .{ .arena = arena, .value = .{ .diagnostic = reporter.diagnostic.? } };
    };

    return .{ .arena = arena, .value = .{ .ir = program } };
}

fn buildSeedProgram(allocator: std.mem.Allocator, parsed: anytype, options: Options, reporter: *zx.Reporter, comptime linking: bool) zx.Error!ir.Program {
    const span = parsed.expression.span;
    const trusted = options.borrow_types and !@import("../ir/validate.zig").internal;

    if (!trusted and options.types.count() != 0 and !@import("../ir/validate.zig").validateTypes(options.types)) return reporter.fail(.contract, span, "invalid shared type table");

    const aliases = try options.aliasRows(allocator);

    defer if (options.alias_columns != null) allocator.free(aliases);

    var analyzer = Analyzer{
        .allocator = allocator,
        .reporter = reporter,
        .constants = options.constants,
        .types = .{ .allocator = options.type_allocator orelse allocator, .reporter = reporter, .declarations = &.{}, .aliases = aliases },
    };

    if (options.type_storage) |storage| {
        analyzer.types.items = storage.*;
    } else try analyzer.types.items.appendDelta(allocator, if (options.borrow_types) options.types else try @import("semantic/merging/commit.zig").copy(allocator, options.types));

    defer if (options.type_storage) |storage| {
        storage.* = analyzer.types.items;
    };

    try analyzer.types.initialize();
    if (!@import("constants/input.zig").nativeValid(analyzer.types.items.view(), options.constants)) return reporter.fail(.contract, parsed.expression.span, "invalid typed constant bindings");
    try checkAliases(aliases, analyzer.types.items.count(), reporter, span);

    const children = try allocator.alloc(ir.TypeId, options.bindingCount());

    for (children, 0..) |*child, index| {
        const binding = options.bindingAt(index);

        if (@backingInt(binding.type_id) >= analyzer.types.items.view().count()) return reporter.fail(.contract, span, "expression binding type is missing from the shared type table");

        child.* = binding.type_id;
    }

    if (options.expected) |expected| {
        if (@backingInt(expected) >= analyzer.types.items.view().count()) return reporter.fail(.contract, span, "expected type is missing from the shared type table");
    }

    const input_type = if (children.len == 0) Types.scalarId(.void) else try analyzer.types.tuple(children);
    const input_symbol = try analyzer.bind(.{ .text = "@environment", .span = span }, input_type, 0);
    const input = try analyzer.append(.{ .span = span, .type_id = input_type, .value = .{ .reference = input_symbol } });
    var body: std.ArrayList(ir.Statement) = .empty;

    for (options.unit_bindings) |name| try @import("analyzer.zig").ExpressionBindings.bindUnit(&analyzer, .{ .text = name, .span = span });

    for (0..options.bindingCount()) |index| {
        const binding = options.bindingAt(index);

        try @import("analyzer.zig").ExpressionBindings.bind(&analyzer, .{ .text = binding.name, .span = span }, binding.type_id);

        const symbol = analyzer.expression_bindings.items[index];
        const value = try analyzer.append(.{ .span = span, .type_id = binding.type_id, .value = .{ .tuple_field = .{ .target = input, .index = @intCast(index) } } });

        try body.append(allocator, .{ .constant = .{ .symbol = symbol, .value = value } });
    }

    if (options.nonnull_bindings.len != 0) {
        if (!linking) return reporter.fail(.contract, span, "external branch facts require expression linking");

        for (options.nonnull_bindings) |name| {
            try @import("analyzer.zig").Refinement.addFact(&analyzer, options, name, span);
        }
    }

    const result = try analyzer.expression(parsed.expression, options.expected);
    const output_type = analyzer.node(result).type_id;

    try body.append(allocator, .{ .result = result });

    var program = ir.Program{
        .file_name = try allocator.dupe(u8, parsed.file_name),
        .types = if (options.type_storage != null) analyzer.types.items.view() else try analyzer.types.items.finish(allocator),
        .native_modules = if (options.borrow_native_modules) options.native_modules else try @import("../modules/native.zig").Context.copy(allocator, options.native_modules),
        .symbols = try analyzer.symbols.finish(allocator),
        .expressions = try analyzer.nodes.finish(allocator),
        .input_type = input_type,
        .output_type = output_type,
        .body = try ir.ControlBody.fromValues(allocator, body.items),
    };

    if (!linking) program.output_ownership = try @import("../ownership/check.zig").analyze(allocator, program, reporter);

    return program;
}

const Generated = struct {
    const generated = @import("generated_expression_analysis");
    const borrow = @import("zx").columns;
    const diagnostic = @import("../frontend/parse.zig").Diagnostics;
    const Input = std.meta.Child(generated.Input);
    const Mode = @FieldType(Input, "mode");
    const Output = std.meta.Child(generated.Output);
    const body_publication = @import("analyzer/host/root.zig").Published;
    const type_table = @import("semantic/merging/commit.zig");
    const publication = @import("semantic/merging/commit.zig");

    pub fn compile(allocator: std.mem.Allocator, parsed: anytype, options: Options, comptime linking: bool) std.mem.Allocator.Error!ProgramResult {
        return run(if (linking) .Linking else .Program, allocator, parsed, options);
    }

    pub fn analyze(allocator: std.mem.Allocator, parsed: Parsed, options: Options) std.mem.Allocator.Error!Result {
        return run(.Expression, allocator, parsed, options);
    }

    fn run(comptime mode: Mode, allocator: std.mem.Allocator, parsed: anytype, options: Options) std.mem.Allocator.Error!(if (mode == .Expression) Result else ProgramResult) {
        var arena = std.heap.ArenaAllocator.init(allocator);

        errdefer arena.deinit();

        var scratch = std.heap.ArenaAllocator.init(options.scratch_backing orelse allocator);

        defer scratch.deinit();

        var reporter: zx.Reporter = .{};

        const output = execute(mode, &scratch, arena.allocator(), parsed, options, &reporter) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;

            return .{ .arena = arena, .value = .{ .diagnostic = reporter.diagnostic.? } };
        };

        if (mode == .Expression) {
            const value = try publishExpression(arena.allocator(), output, options);

            return .{ .arena = arena, .value = .{ .expression = value } };
        }

        const value = try publishProgram(arena.allocator(), output, options, parsed.file_name);

        return .{ .arena = arena, .value = .{ .ir = value } };
    }
    fn execute(comptime mode: Mode, scratch: *std.heap.ArenaAllocator, allocator: std.mem.Allocator, parsed: anytype, options: Options, reporter: *zx.Reporter) zx.Error!generated.Output {
        const temporary = scratch.allocator();
        const bindings = options.binding_columns orelse try marshal(temporary, options.bindings);
        const rows = zx.ir.Export.borrowNames(options.aliases);
        const Aliases = std.meta.Child(@FieldType(Input, "aliases"));

        const aliases: Aliases = if (options.alias_columns) |columns|
            .{ .group = null, .rows = null, .row_count = 0, .names = columns.names, .ids = @ptrCast(columns.types) }

        else
            @import("types/resolve.zig").Batch.viewAliasRows(Aliases, &rows);

        const types = zx.ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "type_base")), options.types);
        const Syntax = @typeInfo(@FieldType(Input, "syntax")).optional.child;

        const syntax = if (@TypeOf(parsed) == Parsed)
            if (parsed.analysis == .indexed) borrow.pointer(Syntax, parsed.analysis.indexed) else null
        else
            borrow.pointer(Syntax, parsed.output);

        const literal = if (comptime @TypeOf(parsed) == Parsed) parsed.analysis == .literal else false;
        const ConstantTable = std.meta.Child(@FieldType(Input, "constant_rows"));
        const constant_rows = @import("constants/input.zig").Rows.borrow(options.constants);
        const constants = constant_rows.view(ConstantTable);

        const input = Input{
            .bytes = if (literal) parsed.analysis.literal else parsed.source,
            .syntax = syntax,
            .literal_end = if (literal) parsed.source.len else 0,
            .type_base = &types,
            .constant_rows = &constants,
            .binding_names = bindings.names,
            .binding_types = @ptrCast(bindings.types),
            .aliases = &aliases,
            .unit_bindings = options.unit_bindings,
            .nonnull_bindings = options.nonnull_bindings,
            .expected = if (options.expected) |expected| @backingInt(expected) else null,
            .mode = mode,
            .scalar_count = std.enums.values(zx.ir.Scalar).len,
            .maximum_type_count = std.math.maxInt(u32),
        };

        const output = generated.execute(scratch, &input) catch |err| switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => return reporter.fail(.contract, .{ .start = 0, .end = 0 }, try std.fmt.allocPrint(allocator, "internal compiler error: generated expression analysis failed with {s}", .{@errorName(err)})),
        };

        if (output.diagnostic) |issue| return diagnostic.report(allocator, reporter, issue);

        return output;
    }
    fn marshal(allocator: std.mem.Allocator, bindings: anytype) std.mem.Allocator.Error!BindingColumns {
        const names = try allocator.alloc([]const u8, bindings.len);
        const types = try allocator.alloc(zx.ir.TypeId, bindings.len);

        for (bindings, names, types) |binding, *name, *type_id| {
            name.* = binding.name;
            type_id.* = binding.type_id;
        }

        return .{ .names = names, .types = types };
    }
    fn publishProgram(allocator: std.mem.Allocator, output: *const Output, options: Options, file_name: []const u8) std.mem.Allocator.Error!ir.Program {
        const body = try body_publication.body(allocator, output.body, false);

        return .{
            .file_name = try allocator.dupe(u8, file_name),
            .types = try extended(allocator, output, options),
            .native_modules = if (options.borrow_native_modules) options.native_modules else try @import("../modules/native.zig").Context.copy(allocator, options.native_modules),
            .input_type = @fromBackingInt(output.input_type),
            .output_type = @fromBackingInt(output.output_type),
            .output_ownership = switch (output.output_ownership) {
                .Copy => .copy,
                .Borrowed => .borrowed,
                .Owned => .owned,
            },
            .symbols = body.symbols,
            .expressions = body.expressions,
            .body = body.control,
            .stores = body.stores,
        };
    }

    fn publishExpression(allocator: std.mem.Allocator, output: *const Output, options: Options) std.mem.Allocator.Error!Expression {
        const types = try extended(allocator, output, options);
        const values = try body_publication.body(allocator, output.body, true);

        return .{
            .types = types,
            .symbols = values.symbols,
            .expressions = values.expressions,
            .value = @fromBackingInt(output.value),
        };
    }

    /// The table of `options` with the types the expression added: in the storage the caller lends, or in a copy.
    fn extended(allocator: std.mem.Allocator, output: *const Output, options: Options) std.mem.Allocator.Error!ir.TypeTable {
        var types = if (options.type_storage) |storage| storage.* else if (options.borrow_types) try type_table.columns(allocator, options.types) else try type_table.storage(allocator, options.types);

        defer if (options.type_storage) |storage| {
            storage.* = types;
        };

        const backing = options.type_allocator orelse allocator;

        try publication.appendTypes(backing, &types, output.type_delta.*);

        return types.view();
    }
};
