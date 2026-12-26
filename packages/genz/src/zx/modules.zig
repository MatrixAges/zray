const std = @import("std");
const zx = @import("zx");
const ir = @import("zx").ir;
const render_host = @import("render.zig");
const mapFacadeError = render_host.mapFacadeError;

pub const Analysis = @import("function_analysis.zig");

pub const Names = struct {
    types: []const []const u8,
    functions: []const []const u8,
    shard_functions: bool = false,
};

/// `function` is one function's file; a value function's file holds only its value variant. `regular` is the same file
/// with the pointer-ABI `call` as well, for value functions some caller reaches through it.
pub const Unit = union(enum) { entry, function: ir.FunctionId, types, regular: ir.FunctionId };

pub const FunctionUnit = struct {
    id: ir.FunctionId,
    regular: bool,
    pub fn unit(self: FunctionUnit) Unit {
        return if (self.regular) .{ .regular = self.id } else .{ .function = self.id };
    }
};

pub const abi_view = AbiView;
pub const Error = std.mem.Allocator.Error || error{ InvalidNames, InvalidFunction, InternalOverflow };
pub const PublicMember = struct { name: []const u8, function: ir.FunctionId };

pub fn typeNames(owned: std.mem.Allocator, _: std.mem.Allocator, program: ir.Program, base_names: []const []const u8, state_plan: @import("state_value/root.zig").Analysis) render_host.Error![]const []const u8 {
    const generated = zx.facade.Operation(@import("generated_genz_analysis_facade"), "AbiTypeNames", "abi_type_names");
    const Input = zx.facade.DerefOne(generated.Input);

    const input: Input = .{
        .kinds = program.types.kinds,
        .names = base_names,
        .selected = state_plan.selected,
        .keys = std.mem.sliceAsBytes(state_plan.keys),
    };

    return generated.executeCanonical(owned, input) catch |err| return mapFacadeError(err);
}

pub fn renderDeclarationSlices(allocator: std.mem.Allocator, workspace: std.mem.Allocator, bundle: *const PureAstBundle, rows: []const u32) @import("../render.zig").Error![]const []const u8 {
    return renderDeclarationSlicesWith(allocator, workspace, bundle, rows, true);
}

pub fn renderDeclarationSlicesWith(allocator: std.mem.Allocator, workspace: std.mem.Allocator, bundle: *const PureAstBundle, rows: []const u32, compact: bool) @import("../render.zig").Error![]const []const u8 {
    return @import("../render.zig").renderPureSlicesWith(allocator, workspace, bundle, rows, compact);
}

pub const Rendered = @import("../render.zig").Rendered;
pub const PureAstBundle = @import("../render.zig").PureAstBundle;
pub const renderPureOp = @import("../render.zig").renderPureOp;

pub fn functionSignatureDeclarations(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, facts: Analysis, units: []const FunctionUnit, thread_needed: []const bool) Error!PureAstBundle {
    _ = backing;

    if (names.types.len != program.types.count() or names.functions.len != program.functions.count()) return error.InvalidNames;

    const entry_op = zx.facade.Operation(@import("generated_execution_genz_facade"), "LowerModuleSignatures", "lower_module_signatures");
    const Input = zx.facade.DerefOne(entry_op.Input);
    const Program = zx.facade.DerefField(Input, "program");
    const columns = zx.memory.borrowReadFields(.{ .ids = "id", .regular = "regular" }, units);
    const types_view = ir.TypeTable.borrow(zx.facade.DerefField(Program, "types"), program.types);
    const FunctionsView = zx.facade.DerefField(Program, "functions");
    const FunctionsExtField = @FieldType(FunctionsView, "external");
    var functions_view: FunctionsView = undefined;
    var functions_ext: zx.facade.DerefOne(FunctionsExtField) = undefined;

    ir.FunctionTable.bind(FunctionsView, &functions_view, &functions_ext, &program.functions);

    const NativeSignatures = zx.facade.DerefField(Input, "native_signatures");
    const NativeSigExtField = @FieldType(NativeSignatures, "external");
    var native_signatures: NativeSignatures = undefined;
    var native_signatures_ext: zx.facade.DerefOne(NativeSigExtField) = undefined;

    ir.SignatureTable.bind(NativeSignatures, &native_signatures, &native_signatures_ext, &program.functions);

    const units_view = columns.bind(zx.facade.DerefField(Input, "units"));
    const known_errors: ?[]const ?[]const []const u8 = if (facts.errors.len == program.functions.count()) facts.errors else null;

    const program_val: Program = .{
        .types = zx.facade.ref(@FieldType(Program, "types"), &types_view),
        .functions = zx.facade.ref(@FieldType(Program, "functions"), &functions_view),
        .local = facts.value.local,
        .pure = facts.value.pure,
        .io = facts.io,
        .process = facts.process,
        .tasks = facts.tasks,
        .state_queries = zx.columns.slice(@FieldType(Program, "state_queries"), facts.value.state.queries),
        .borrowed = facts.value.state.borrowed,
        .known_errors = known_errors,
    };

    const input: Input = .{
        .units = zx.facade.ref(@FieldType(Input, "units"), &units_view),
        .names = names.functions,
        .externals = program.functions.externals,
        .value_functions = facts.value.values,
        .thread_needed = thread_needed,
        .native_signatures = zx.facade.ref(@FieldType(Input, "native_signatures"), &native_signatures),
        .program = zx.facade.ref(@FieldType(Input, "program"), &program_val),
        .type_names = names.types,
        .state_selected = facts.value.state.selected,
        .state_borrowed = facts.value.state.borrowed,
        .val_aliases_abi = facts.value.state.val_aliases_abi,
        .view_aliases_abi = facts.value.state.view_aliases_abi,
        .state_keys = std.mem.sliceAsBytes(facts.value.state.keys),
    };

    const output = entry_op.executeCanonical(allocator, input) catch |err| return mapFacadeError(err);

    if (!output.valid) return error.InvalidFunction;

    const bundle = output.bundle orelse return error.OutOfMemory;

    return PureAstBundle.fromSource(bundle.ast, bundle.range_starts, bundle.range_lens);
}

pub fn typeDeclarationNodes(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, facts: Analysis) Error!PureAstBundle {
    return typeDeclarationNodesReachable(allocator, backing, program, names, facts, null, false);
}

pub fn typeDeclarationNodesReachable(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, facts: Analysis, reachable_functions: ?[]const bool, prune_types: bool) Error!PureAstBundle {
    if (names.types.len != program.types.count() or names.functions.len != program.functions.count()) return error.InvalidNames;

    return TypeBundle.buildWithReachable(allocator, backing, program, names.types, facts.value.state, reachable_functions, prune_types);
}

pub fn publicEntry(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, facts: Analysis, members: []const PublicMember) Error![]u8 {
    return (try entryRendered(allocator, backing, program, names, facts, members)).takeSource(allocator);
}

pub fn entry(allocator: std.mem.Allocator, program: ir.Program, names: Names) Error![]u8 {
    return generate(allocator, program, names, .entry);
}

pub fn types(allocator: std.mem.Allocator, program: ir.Program, names: Names) Error![]u8 {
    return generate(allocator, program, names, .types);
}

pub fn function(allocator: std.mem.Allocator, program: ir.Program, id: ir.FunctionId, names: Names) Error![]u8 {
    return generate(allocator, program, names, .{ .function = id });
}

fn generate(allocator: std.mem.Allocator, program: ir.Program, names: Names, unit: Unit) Error![]u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    return prepared(allocator, try @import("render.zig").prepare(arena.allocator(), program), names, unit);
}

pub fn prepared(allocator: std.mem.Allocator, program: ir.Program, names: Names, unit: Unit) Error![]u8 {
    if (unit == .function and @backingInt(unit.function) >= program.functions.count()) return error.InvalidFunction;
    if (names.types.len != program.types.count() or names.functions.len != program.functions.count()) return error.InvalidNames;

    var analysis = try Analysis.create(allocator, program);

    defer analysis.deinit();

    return analyzed(allocator, allocator, program, names, unit, analysis.value);
}

pub fn analyzed(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, unit: Unit, facts: Analysis) Error![]u8 {
    return analyzedWithThread(allocator, backing, program, names, unit, facts, &.{});
}

pub fn analyzedWithThread(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, unit: Unit, facts: Analysis, thread_needed_list: []const bool) Error![]u8 {
    return (try analyzedRendered(allocator, backing, program, names, unit, facts, thread_needed_list)).takeSource(allocator);
}

pub fn analyzedRendered(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, unit: Unit, facts: Analysis, thread_needed_list: []const bool) Error!Rendered {
    return analyzedRenderedWith(allocator, backing, program, names, unit, facts, thread_needed_list, true);
}

pub fn analyzedRenderedWith(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, unit: Unit, facts: Analysis, thread_needed_list: []const bool, compact: bool) Error!Rendered {
    return switch (unit) {
        .entry => entryRenderedWith(allocator, backing, program, names, facts, &.{}, compact),
        .types => TypeBundle.renderWithDepsWithReachable(allocator, backing, program, names, facts, compact, null, false),
        .function => |id| functionRenderedWith(allocator, backing, program, id, names, facts, false, thread_needed_list, compact),
        .regular => |id| functionRenderedWith(allocator, backing, program, id, names, facts, true, thread_needed_list, compact),
    };
}

pub fn threadNeededFor(program: ir.Program, facts: Analysis, id: ir.FunctionId, thread_needed_list: []const bool) bool {
    const index = @backingInt(id);

    if (index >= program.functions.count()) return false;
    if (index < thread_needed_list.len) return thread_needed_list[index];
    if (!facts.value.values[index]) return false;

    const input_type = program.functions.input_types[index];
    const output_type = program.functions.output_types[index];

    return input_type == output_type and program.types.kinds[output_type] == @backingInt(ir.TypeTable.Rows.Kind.object);
}

pub fn entryRendered(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, facts: Analysis, members: []const PublicMember) Error!Rendered {
    return entryRenderedWith(allocator, backing, program, names, facts, members, true);
}

pub fn entryRenderedWith(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, facts: Analysis, members: []const PublicMember, compact: bool) Error!Rendered {
    if (names.types.len != program.types.count() or names.functions.len != program.functions.count()) return error.InvalidNames;

    return @import("lower.zig").entryRenderedWith(allocator, backing, program, facts, names, true, members, compact);
}

pub fn lowerEntrySource(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, facts: Analysis, names: ?Names, shared_types: bool, members: []const PublicMember) Error![]u8 {
    return lowerEntrySourceWith(allocator, backing, program, facts, names, shared_types, members, true);
}

pub fn lowerEntrySourceWith(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, facts: Analysis, names: ?Names, shared_types: bool, members: []const PublicMember, compact: bool) Error![]u8 {
    return (try @import("lower.zig").entryRenderedWith(allocator, backing, program, facts, names, shared_types, members, compact)).takeSource(allocator);
}

pub fn lowerFunctionSource(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, facts: Analysis, names: Names, id: ir.FunctionId, regular: bool, thread_needed: []const bool) Error![]u8 {
    return (try @import("lower.zig").functionRendered(allocator, backing, program, facts, names, id, regular, thread_needed)).takeSource(allocator);
}

pub fn functionRendered(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, id: ir.FunctionId, names: Names, facts: Analysis, regular: bool, thread_needed: []const bool) Error!Rendered {
    return functionRenderedWith(allocator, backing, program, id, names, facts, regular, thread_needed, true);
}

pub fn functionRenderedWith(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, id: ir.FunctionId, names: Names, facts: Analysis, regular: bool, thread_needed: []const bool, compact: bool) Error!Rendered {
    const index = @backingInt(id);

    if (index >= program.functions.count()) return error.InvalidFunction;
    if (names.types.len != program.types.count() or names.functions.len != program.functions.count()) return error.InvalidNames;
    if (program.functions.externals[index]) |ext| return @import("lower.zig").nativeFunctionWith(allocator, backing, program, index, ext, names, facts, compact);

    return @import("lower.zig").functionRenderedWith(allocator, backing, program, facts, names, id, regular, thread_needed, compact);
}

const AbiView = struct {
    const printer = @import("../render.zig").Generated;
    const abi_generator = zx.facade.Operation(@import("generated_genz_analysis_facade"), "AbiView", "abi_view");
    const AbiInput = zx.facade.DerefOne(abi_generator.Input);
    pub const Alias = zx.facade.DerefOne(std.meta.Elem(@FieldType(AbiInput, "aliases")));

    pub fn render(allocator: std.mem.Allocator, type_names: []const []const u8, aliases: []const Alias, imported: bool) @import("../render.zig").Error![]u8 {
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        const temporary = arena.allocator();
        const input: AbiInput = .{ .names = type_names, .aliases = aliases, .imported = imported };

        const output = abi_generator.executeCanonical(temporary, input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.IntegerOverflow, error.Overflow, error.TableFull => return error.InternalOverflow,
            else => unreachable,
        };

        if (!output.valid) return error.OutOfMemory;

        return printer.render(allocator, temporary, zx.facade.DerefOne(abi_generator.Output), output);
    }
};

fn collectRootTypes(allocator: std.mem.Allocator, program: ir.Program, reachable_functions: ?[]const bool) ![]const u32 {
    const Roots = struct {
        seen: []bool,
        ids: std.ArrayList(u32),
        fn add(self: *@This(), id: u32) void {
            if (id >= self.seen.len or self.seen[id]) return;

            self.seen[id] = true;

            self.ids.appendAssumeCapacity(id);
        }
        fn body(self: *@This(), symbols: ir.SymbolTable, expressions: ir.ExpressionTable, contracts: ir.ContractTable, stores: ir.StoreTable) void {
            for (symbols.types) |id| self.add(id);
            for (expressions.types) |id| self.add(id);
            for (stores.types) |id| self.add(id);

            for (contracts.symbols, contracts.expressions) |locals, predicates| {
                for (locals.types) |id| self.add(id);
                for (predicates.types) |id| self.add(id);
            }
        }
    };

    const count = program.types.count();
    var roots = Roots{ .ids = try .initCapacity(allocator, count), .seen = try allocator.alloc(bool, count) };

    defer allocator.free(roots.seen);
    @memset(roots.seen, false);
    roots.add(@backingInt(program.input_type));
    roots.add(@backingInt(program.output_type));
    roots.body(program.symbols, program.expressions, program.contracts, program.stores);

    for (program.exports) |item| roots.add(@backingInt(item.type_id));
    for (program.constant_exports) |item| roots.add(@backingInt(item.type_id));

    for (program.c_exports) |item| {
        roots.add(@backingInt(item.return_type));
        for (item.param_types) |param| roots.add(@backingInt(param));
    }

    // Native namespaces publish type bindings independently of function calls.
    for (program.native_modules.type_ids) |bindings| {
        for (bindings) |id| roots.add(id);
    }

    const functions = &program.functions;

    for (0..functions.count()) |i| {
        if (reachable_functions) |needed| if (!needed[i]) continue;

        roots.add(functions.input_types[i]);
        roots.add(functions.output_types[i]);
        roots.body(functions.symbols[i], functions.expressions[i], functions.contracts[i], functions.stores[i]);
    }

    return roots.ids.items;
}

pub const TypeBundle = struct {
    const printer = @import("../render.zig");

    pub fn renderPrepared(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, type_names: ?[]const []const u8, state_plan: @import("state_value/root.zig").Analysis) render_host.Error![]u8 {
        return renderPreparedWith(allocator, backing, program, type_names, state_plan, true, null, false);
    }
    pub fn renderPreparedWith(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, type_names: ?[]const []const u8, state_plan: @import("state_value/root.zig").Analysis, compact: bool, reachable_functions: ?[]const bool, prune_types: bool) render_host.Error![]u8 {
        return (try renderWithDepsWith(allocator, backing, program, type_names, state_plan, compact, reachable_functions, prune_types)).source;
    }
    pub fn renderWithDepsWithReachable(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: Names, facts: Analysis, compact: bool, reachable_functions: ?[]const bool, prune_types: bool) Error!Rendered {
        if (names.types.len != program.types.count() or names.functions.len != program.functions.count()) return error.InvalidNames;

        return renderWithDepsWith(allocator, backing, program, names.types, facts.value.state, compact, reachable_functions, prune_types);
    }
    fn renderWithDepsWith(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, type_names: ?[]const []const u8, state_plan: @import("state_value/root.zig").Analysis, compact: bool, reachable_functions: ?[]const bool, prune_types: bool) render_host.Error!Rendered {
        var arena = std.heap.ArenaAllocator.init(backing);

        defer arena.deinit();

        const bundle = try buildWithReachable(arena.allocator(), backing, program, type_names, state_plan, reachable_functions, prune_types);

        return .{ .source = try printer.renderPureSpansWith(allocator, backing, &bundle, compact), .uses_standard = bundle.referencesImport("zxc_standard"), .regular_calls = &.{} };
    }
    pub fn build(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, type_names: ?[]const []const u8, state_plan: @import("state_value/root.zig").Analysis) render_host.Error!PureAstBundle {
        return buildWithReachable(allocator, backing, program, type_names, state_plan, null, false);
    }

    const Definitions = zx.facade.OperationWith(@import("generated_genz_analysis_facade"), "AbiDefinitions", "abi_definitions", .{ .wrap_out = true });
    const RuntimeNeeds = zx.facade.Operation(@import("generated_genz_analysis_facade"), "AbiRuntimeNeeds", "abi_runtime_needs");
    pub const RuntimeNeedsSummary = struct { bits: u32, types_hash: u64 };

    pub fn runtimeNeeds(backing: std.mem.Allocator, program: ir.Program, type_names: ?[]const []const u8, state_plan: @import("state_value/root.zig").Analysis, reachable_functions: ?[]const bool, prune_types: bool) render_host.Error!RuntimeNeedsSummary {
        var arena = std.heap.ArenaAllocator.init(backing);

        defer arena.deinit();

        const result = try invoke(RuntimeNeeds, arena.allocator(), arena.allocator(), &program, type_names, state_plan, reachable_functions, prune_types);

        return .{ .bits = result.bits, .types_hash = result.types_hash };
    }
    fn invoke(comptime generated: type, allocator: std.mem.Allocator, scratch: std.mem.Allocator, program: *const ir.Program, type_names: ?[]const []const u8, state_plan: @import("state_value/root.zig").Analysis, reachable_functions: ?[]const bool, prune_types: bool) render_host.Error!generated.Output {
        const Input = zx.facade.DerefOne(generated.Input);
        const types_view = ir.TypeTable.borrow(zx.facade.DerefField(Input, "types"), program.types);
        const GrowthScan = zx.facade.DerefOptionalField(Input, "growth_scan");
        var scan_ext: zx.facade.DerefOne(@FieldType(@FieldType(GrowthScan, "functions"), "external")) = undefined;
        var growth_scan: GrowthScan = undefined;

        growth_scan.types = ir.TypeTable.borrow(@FieldType(GrowthScan, "types"), program.types);
        growth_scan.body_symbols = zx.columns.borrow(@FieldType(GrowthScan, "body_symbols"), &program.symbols);
        growth_scan.body_expressions = zx.columns.borrow(@FieldType(GrowthScan, "body_expressions"), &program.expressions);
        growth_scan.body_contracts = zx.columns.slice(@FieldType(GrowthScan, "body_contracts"), program.contracts.expressions);
        growth_scan.reachable_functions = reachable_functions;

        ir.FunctionTable.bind(@FieldType(GrowthScan, "functions"), &growth_scan.functions, &scan_ext, &program.functions);

        const fn_syms = try scratch.alloc(std.meta.Elem(@FieldType(GrowthScan, "function_symbols")), program.functions.symbols.len);

        for (program.functions.symbols, 0..) |*sym, i| fn_syms[i] = zx.columns.borrow(@TypeOf(fn_syms[i]), @as(*const ir.SymbolTable, sym));

        growth_scan.function_symbols = fn_syms;

        const NativeNs = zx.facade.DerefOptionalField(Input, "native_namespaces");
        const ns_modules = zx.columns.borrow(zx.facade.DerefField(NativeNs, "modules"), @as(*const ir.NativeModuleTable, &program.native_modules));
        const NsFunctions = zx.facade.DerefField(NativeNs, "functions");
        const NsFunctionsExt = @FieldType(NsFunctions, "external");
        var ns_functions: NsFunctions = undefined;
        var ns_functions_ext: zx.facade.DerefOne(NsFunctionsExt) = undefined;

        ir.FunctionTable.bind(NsFunctions, &ns_functions, &ns_functions_ext, &program.functions);

        const native_namespaces: NativeNs = .{
            .modules = zx.facade.ref(@FieldType(NativeNs, "modules"), &ns_modules),
            .functions = zx.facade.ref(@FieldType(NativeNs, "functions"), &ns_functions),
        };

        const origin: zx.facade.DerefField(Definitions.Input, "origin") = .{ .expression_base = 0, .statement_base = 0, .field_base = 0, .serial = 0, .capture = null };
        const root_types = if (prune_types) try collectRootTypes(scratch, program.*, reachable_functions) else null;

        const input: Input = if (generated == RuntimeNeeds) .{
            .types = zx.facade.ref(@FieldType(Input, "types"), &types_view),
            .selected = state_plan.selected,
            .element_storage = state_plan.element_storage,
            .state_elements = state_plan.state_elements,
            .names_present = type_names != null,
            .reachable_functions = reachable_functions,
            .root_types = root_types,
            .growth_scan = zx.facade.ref(@FieldType(Input, "growth_scan"), &growth_scan),
            .has_stores = program.stores.count() != 0,
            .native_namespaces = zx.facade.ref(@FieldType(Input, "native_namespaces"), &native_namespaces),
        } else .{
            .types = zx.facade.ref(@FieldType(Input, "types"), &types_view),
            .selected = state_plan.selected,
            .element_storage = state_plan.element_storage,
            .state_elements = state_plan.state_elements,
            .borrowed = state_plan.borrowed,
            .unboxed = state_plan.unboxed,
            .keys = std.mem.sliceAsBytes(state_plan.keys),
            .names = type_names,
            .origin = zx.facade.ref(@FieldType(Input, "origin"), &origin),
            .exported = true,
            .declaration_base = 0,
            .shared_types = false,
            .reuse_workspace = false,
            .force_growth = false,
            .reachable_functions = reachable_functions,
            .root_types = root_types,
            .growth_scan = zx.facade.ref(@FieldType(Input, "growth_scan"), &growth_scan),
            .has_stores = program.stores.count() != 0,
            .native_namespaces = zx.facade.ref(@FieldType(Input, "native_namespaces"), &native_namespaces),
        };

        return zx.columns.invoke(generated.executeValue, allocator, &input) catch |err| return mapFacadeError(err);
    }
    fn buildWithReachable(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, type_names: ?[]const []const u8, state_plan: @import("state_value/root.zig").Analysis, reachable_functions: ?[]const bool, prune_types: bool) render_host.Error!PureAstBundle {
        var input_scratch = std.heap.ArenaAllocator.init(backing);

        defer input_scratch.deinit();

        const result = (try invoke(Definitions, allocator, input_scratch.allocator(), &program, type_names, state_plan, reachable_functions, prune_types)) orelse return error.OutOfMemory;
        const bundle = result.bundle orelse return error.OutOfMemory;
        const range_starts = try allocator.alloc(u32, bundle.root_spans.len);
        const range_lens = try allocator.alloc(u32, bundle.root_spans.len);

        for (bundle.root_spans, range_starts, range_lens) |span, *s, *l| {
            s.* = span.start;
            l.* = span.len;
        }

        return PureAstBundle.fromSource(bundle, range_starts, range_lens);
    }
};
