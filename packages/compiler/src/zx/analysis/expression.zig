const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Parsed = @import("../frontend/parse_expression.zig").Parsed;
const ProgramResult = @import("analyze.zig").Result;
const FunctionImport = @import("../modules/function_import.zig");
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
    function_imports: []const FunctionImport = &.{},
    functions: ir.FunctionTable = .{},
    capability_binding: ?Binding = null,
    bindings: []const Binding = &.{},
    binding_columns: ?BindingColumns = null,
    unit_bindings: []const []const u8 = &.{},
    nonnull_bindings: []const []const u8 = &.{},
    union_tag_label: bool = false,
    draft_state: bool = false,
    expected: ?ir.TypeId = null,
    scratch_backing: ?std.mem.Allocator = null,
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

pub fn analyze(allocator: std.mem.Allocator, parsed: Parsed, options: Options) zx.HostError!Result {
    return Generated.analyze(allocator, parsed, options);
}

pub fn compile(allocator: std.mem.Allocator, parsed: Parsed, options: Options) zx.HostError!ProgramResult {
    return Generated.compile(allocator, parsed, options, false);
}

pub fn compileInput(allocator: std.mem.Allocator, input: *const @import("../frontend/parse_expression.zig").ExpressionInput.Result, options: Options, comptime linking: bool) zx.HostError!ProgramResult {
    return switch (input.*) {
        .native => |result| Generated.compile(allocator, result.value.parsed, options, linking),
        .indexed => |result| Generated.compile(allocator, result, options, linking),
    };
}

const Generated = struct {
    const generated = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ExpressionAnalysis", "expression_analysis");
    const borrow = @import("zx").columns;
    const diagnostic = @import("../frontend/parse.zig").Diagnostics;
    const Input = generated.ValueInput;
    const Mode = @FieldType(Input, "mode");
    const Output = generated.ValueOutput;
    const body_publication = @import("analyzer/host/root.zig").Published;
    const type_table = @import("semantic/merging/commit.zig");

    pub fn compile(allocator: std.mem.Allocator, parsed: anytype, options: Options, comptime linking: bool) zx.HostError!ProgramResult {
        return run(if (linking) .Linking else .Program, allocator, parsed, options);
    }

    pub fn analyze(allocator: std.mem.Allocator, parsed: Parsed, options: Options) zx.HostError!Result {
        return run(.Expression, allocator, parsed, options);
    }

    fn run(comptime mode: Mode, allocator: std.mem.Allocator, parsed: anytype, options: Options) zx.HostError!(if (mode == .Expression) Result else ProgramResult) {
        var arena = std.heap.ArenaAllocator.init(allocator);

        errdefer arena.deinit();

        var scratch = std.heap.ArenaAllocator.init(options.scratch_backing orelse allocator);

        defer scratch.deinit();

        const output = execute(mode, &scratch, parsed, options) catch |err| {
            if (err == error.IntegerOverflow or err == error.Overflow or err == error.TableFull) return error.InternalOverflow;

            const issue = try diagnostic.generatedFailure(arena.allocator(), "expression analysis", err);

            return .{ .arena = arena, .value = .{ .diagnostic = issue } };
        };

        if (output.diagnostic) |issue| {
            const published = try diagnostic.publish(arena.allocator(), issue);

            return .{ .arena = arena, .value = .{ .diagnostic = published } };
        }

        const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "AnalysisPublishBody", "analysis_publish_body");
        const PublishInput = rule.ValueInput;
        const native_modules = borrow.columns(@FieldType(PublishInput, "native_modules"), options.native_modules);

        const input: PublishInput = .{
            .analysis = borrow.pointer(@FieldType(PublishInput, "analysis"), &output),
            .mode = @fromBackingInt(@backingInt(mode)),
            .file_name = parsed.file_name,
            .native_modules = native_modules,
            .borrow_native_modules = options.borrow_native_modules,
        };

        const published = borrow.invoke(rule.executeCanonical, arena.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
            else => unreachable,
        };

        const types = try extended(arena.allocator(), &output, options);

        if (mode == .Expression) {
            const value = published.expression.?;

            return .{ .arena = arena, .value = .{ .expression = .{
                .types = types,
                .symbols = borrow.columns(ir.SymbolTable, value.symbols),
                .expressions = borrow.columns(ir.ExpressionTable, value.expressions),
                .value = @fromBackingInt(value.value),
            } } };
        }

        const program = published.program.?;
        const body = try body_publication.bodyView(arena.allocator(), program.body);

        return .{ .arena = arena, .value = .{ .ir = .{
            .file_name = program.file_name,
            .types = types,
            .native_modules = borrow.view(ir.NativeModuleTable, program.native_modules),
            .input_type = @fromBackingInt(program.input_type),
            .output_type = @fromBackingInt(program.output_type),
            .output_ownership = @fromBackingInt(@backingInt(program.output_ownership)),
            .symbols = body.symbols,
            .expressions = body.expressions,
            .body = body.control,
            .functions = options.functions,
            .stores = body.stores,
        } } };
    }

    fn execute(comptime mode: Mode, scratch: *std.heap.ArenaAllocator, parsed: anytype, options: Options) @typeInfo(@TypeOf(generated.executeCanonical)).@"fn".return_type.? {
        const bindings = options.binding_columns orelse BindingColumns{};
        const binding_rows = zx.memory.borrowReadFields(.{ .names = "name", .types = "type_id" }, options.bindings);
        const BindingRows = @typeInfo(@FieldType(Input, "binding_rows")).optional.child;
        const row_view = binding_rows.bind(BindingRows);
        const aliases = options.alias_columns orelse BindingColumns{};
        const rows = zx.ir.Export.borrowNames(if (options.alias_columns == null) options.aliases else &.{});
        const Syntax = @typeInfo(@FieldType(Input, "syntax")).optional.child;

        const syntax = if (@TypeOf(parsed) == Parsed)
            if (parsed.analysis == .indexed) borrow.pointer(Syntax, parsed.analysis.indexed) else null
        else
            borrow.pointer(Syntax, parsed.output);

        const literal = if (comptime @TypeOf(parsed) == Parsed) parsed.analysis == .literal else false;
        const constants = @import("constants/input.zig").Rows.borrow(options.constants);
        const type_base = ir.TypeTable.borrow(@FieldType(Input, "type_base"), options.types);
        const constant_rows = constants.view(@FieldType(Input, "constant_rows"));
        const CF = @typeInfo(@FieldType(Input, "complete_functions")).optional.child;
        var cf: CF = undefined;
        var ce: @FieldType(CF, "external") = undefined;

        if (options.functions.count() != 0) ir.FunctionTable.bind(CF, &cf, &ce, &options.functions);

        const imps = FunctionImport.borrowColumns(options.function_imports);

        const input = Input{
            .bytes = if (literal) parsed.analysis.literal else parsed.source,
            .syntax = syntax,
            .literal_end = if (literal) parsed.source.len else 0,
            .type_base = type_base,
            .constant_rows = constant_rows,
            .import_columns = if (options.function_imports.len != 0) imps.bind(@typeInfo(@FieldType(Input, "import_columns")).optional.child) else null,
            .complete_functions = if (options.functions.count() != 0) cf else null,
            .native_modules = if (options.native_modules.specifiers.len != 0) borrow.columns(@typeInfo(@FieldType(Input, "native_modules")).optional.child, options.native_modules) else null,
            .capability_name = if (options.capability_binding) |cb| cb.name else null,
            .capability_type = if (options.capability_binding) |cb| @backingInt(cb.type_id) else null,
            .binding_names = bindings.names,
            .binding_types = @ptrCast(bindings.types),
            .binding_rows = if (options.binding_columns == null) row_view else null,
            .alias_rows = borrow.pointer(@FieldType(Input, "alias_rows"), &rows),
            .alias_names = aliases.names,
            .alias_ids = @ptrCast(aliases.types),
            .unit_bindings = options.unit_bindings,
            .nonnull_bindings = options.nonnull_bindings,
            .union_tag_label = options.union_tag_label,
            .draft_state = options.draft_state,
            .expected = if (options.expected) |expected| @backingInt(expected) else null,
            .mode = mode,
            .existing_type_storage = if (options.type_storage) |storage| storage.count() != 0 else false,
            .borrow_types = options.borrow_types,
        };

        return generated.executeCanonical(scratch.allocator(), input);
    }

    /// The table of `options` with the types the expression added: in the storage the caller lends, or in a copy.
    fn extended(allocator: std.mem.Allocator, output: *const Output, options: Options) std.mem.Allocator.Error!ir.TypeTable {
        const has_storage = if (options.type_storage) |storage| storage.count() != 0 else false;

        if (output.prefix_publication == null and output.type_publication == null) {
            if (has_storage) return options.type_storage.?.view();
            if (options.borrow_types) return options.types;
        }

        const type_allocator = options.type_allocator orelse allocator;
        var types = if (has_storage) options.type_storage.?.* else if (output.prefix_publication) |plan| try type_table.snapshotPlan(type_allocator, plan) else ir.TypeStorage{};

        defer if (options.type_storage) |storage| {
            storage.* = types;
        };

        try type_table.commitPlan(type_allocator, &types, null, output.type_publication.?);

        return types.view();
    }
};
