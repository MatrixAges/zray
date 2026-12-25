const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const render = @import("../render.zig");
const modules = @import("modules.zig");
const facade_gen = @import("generated_execution_genz_facade");
const Analysis = modules.Analysis;
const Names = modules.Names;
const PublicMember = modules.PublicMember;
const DriverKind = enum { entry, function };

const FunctionDriverArgs = struct {
    id: u32 = 0,
    regular: bool = false,
    thread_needed: []const bool = &.{},
};

const PublicExportColumns = struct {
    names: @TypeOf(zx.memory.borrowTextColumn("name", @as([]const PublicMember, undefined))),
    functions: @TypeOf(zx.memory.borrowReadColumn(ir.FunctionId, "function", @as([]const PublicMember, undefined))),
    constants: @TypeOf(zx.memory.borrowTextColumn("name", @as(@FieldType(ir.Program, "constant_exports"), undefined))),
    types: @TypeOf(zx.memory.borrowTextColumn("name", @as(@FieldType(ir.Program, "exports"), undefined))),
    fn init(program: ir.Program, members: []const PublicMember) PublicExportColumns {
        return .{
            .names = zx.memory.borrowTextColumn("name", members),
            .functions = zx.memory.borrowReadColumn(ir.FunctionId, "function", members),
            .constants = zx.memory.borrowTextColumn("name", program.constant_exports),
            .types = zx.memory.borrowTextColumn("name", program.exports),
        };
    }
    fn bind(self: *const PublicExportColumns, comptime Target: type, program: ir.Program, facts: Analysis, names: Names, count: usize, type_only: bool) Target {
        return .{
            .names = zx.columns.pointer(@FieldType(Target, "names"), &self.names),
            .functions = zx.columns.pointer(@FieldType(Target, "functions"), &self.functions),
            .count = count,
            .paths = names.functions,
            .shard_functions = names.shard_functions,
            .values = facts.value.values,
            .type_only = type_only,
            .constants = zx.columns.pointer(@FieldType(Target, "constants"), &self.constants),
            .constant_count = program.constant_exports.len,
            .types = zx.columns.pointer(@FieldType(Target, "types"), &self.types),
            .type_count = program.exports.len,
        };
    }
};

pub fn entrySource(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, facts: Analysis, names: ?Names, shared_types: bool, members: []const PublicMember) render.Error![]u8 {
    return (try entryRendered(allocator, backing, program, facts, names, shared_types, members)).source;
}

pub fn entryRendered(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, facts: Analysis, names: ?Names, shared_types: bool, members: []const PublicMember) render.Error!render.Rendered {
    return entryRenderedWith(allocator, backing, program, facts, names, shared_types, members, true);
}

pub fn entryRenderedWith(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, facts: Analysis, names: ?Names, shared_types: bool, members: []const PublicMember, compact: bool) render.Error!render.Rendered {
    if (program.type_only and program.c_exports.len == 0) return lowerTypeOnlyWith(allocator, backing, program, names, facts, members, compact);

    const op = zx.facade.Operation(facade_gen, "LowerEntryDeclarations", "lower_entry_declarations");
    var input_arena = std.heap.ArenaAllocator.init(backing);

    defer input_arena.deinit();

    return lowerDriver(op, .entry, allocator, backing, input_arena.allocator(), program, facts, names, shared_types, members, .{}, compact);
}

pub fn functionSource(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, facts: Analysis, names: Names, id: ir.FunctionId, regular: bool, thread_needed: []const bool) render.Error![]u8 {
    return (try functionRendered(allocator, backing, program, facts, names, id, regular, thread_needed)).source;
}

pub fn functionRendered(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, facts: Analysis, names: Names, id: ir.FunctionId, regular: bool, thread_needed: []const bool) render.Error!render.Rendered {
    return functionRenderedWith(allocator, backing, program, facts, names, id, regular, thread_needed, true);
}

pub fn functionRenderedWith(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, facts: Analysis, names: Names, id: ir.FunctionId, regular: bool, thread_needed: []const bool, compact: bool) render.Error!render.Rendered {
    const op = zx.facade.Operation(facade_gen, "LowerFunctionDeclarations", "lower_function_declarations");

    return lowerDriver(op, .function, allocator, backing, null, program, facts, names, true, &.{}, .{ .id = @backingInt(id), .regular = regular, .thread_needed = thread_needed }, compact);
}

pub fn nativeFunction(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, index: u32, ext: u32, names: Names, facts: Analysis) render.Error!render.Rendered {
    return nativeFunctionWith(allocator, backing, program, index, ext, names, facts, true);
}

pub fn nativeFunctionWith(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, index: u32, ext: u32, names: Names, facts: Analysis, compact: bool) render.Error!render.Rendered {
    const op = zx.facade.Operation(facade_gen, "LowerNativeFunction", "lower_native_function");
    const Input = zx.facade.DerefOne(op.Input);
    const types_view = ir.TypeTable.borrow(zx.facade.DerefField(Input, "types"), program.types);
    const Sigs = zx.facade.DerefField(Input, "native_signatures");
    var sigs: Sigs = undefined;
    var sigs_ext: zx.facade.DerefOne(@FieldType(Sigs, "external")) = undefined;

    ir.SignatureTable.bind(Sigs, &sigs, &sigs_ext, &program.functions);

    const input: Input = .{
        .id = index,
        .shard_functions = names.shard_functions,
        .module_name = if (names.shard_functions) names.functions[index] else "",
        .native_modules = program.native_modules.import_names,
        .native_module = program.functions.external.modules[ext],
        .native_signatures = zx.facade.ref(@FieldType(Input, "native_signatures"), &sigs),
        .types = zx.facade.ref(@FieldType(Input, "types"), &types_view),
        .type_names = names.types,
        .state_selected = facts.value.state.selected,
        .state_borrowed = facts.value.state.borrowed,
        .val_aliases_abi = facts.value.state.val_aliases_abi,
        .view_aliases_abi = facts.value.state.view_aliases_abi,
        .state_keys = std.mem.sliceAsBytes(facts.value.state.keys),
        .store_types = program.functions.stores[index].types,
        .pending_name = "zx_pending",
    };

    return render.renderPureOpRenderedWith(allocator, backing, op, input, compact);
}

fn lowerTypeOnly(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: ?Names, facts: Analysis, members: []const PublicMember) render.Error!render.Rendered {
    return lowerTypeOnlyWith(allocator, backing, program, names, facts, members, true);
}

fn lowerTypeOnlyWith(allocator: std.mem.Allocator, backing: std.mem.Allocator, program: ir.Program, names: ?Names, facts: Analysis, members: []const PublicMember, compact: bool) render.Error!render.Rendered {
    const op = zx.facade.Operation(facade_gen, "LowerTypeOnlyEntry", "lower_type_only_entry");
    const Input = zx.facade.DerefOne(op.Input);
    const types_view = ir.TypeTable.borrow(zx.facade.DerefField(Input, "types"), program.types);
    const constants = zx.memory.borrowReadFields(.{ .names = "name", .types = "type_id", .values = "value" }, program.constant_exports);
    const exports = zx.memory.borrowReadFields(.{ .names = "name", .types = "type_id" }, program.exports);
    const const_view = constants.bind(zx.facade.DerefField(Input, "constants"));
    const exp_view = exports.bind(zx.facade.DerefField(Input, "exports"));
    const PublicExports = zx.facade.DerefOptionalField(Input, "public_exports");
    const pub_cols = if (members.len != 0) PublicExportColumns.init(program, members) else undefined;
    const pub_exports: PublicExports = if (members.len != 0) pub_cols.bind(PublicExports, program, facts, names.?, members.len, true) else undefined;

    const input: Input = .{
        .local = names == null,
        .native_modules = program.native_modules.import_names,
        .types = zx.facade.ref(@FieldType(Input, "types"), &types_view),
        .type_names = if (names) |n| n.types else null,
        .state_selected = facts.value.state.selected,
        .state_borrowed = facts.value.state.borrowed,
        .val_aliases_abi = facts.value.state.val_aliases_abi,
        .view_aliases_abi = facts.value.state.view_aliases_abi,
        .state_keys = std.mem.sliceAsBytes(facts.value.state.keys),
        .constants = zx.facade.ref(@FieldType(Input, "constants"), &const_view),
        .exports = zx.facade.ref(@FieldType(Input, "exports"), &exp_view),
        .io = facts.entry_flags.io,
        .process = facts.entry_flags.process,
        .public_exports = if (members.len != 0) zx.facade.ref(@FieldType(Input, "public_exports"), &pub_exports) else null,
    };

    return render.renderPureOpRenderedWith(allocator, backing, op, input, compact);
}

fn lowerDriver(comptime op: type, comptime kind: DriverKind, allocator: std.mem.Allocator, backing: std.mem.Allocator, scratch_opt: ?std.mem.Allocator, program: ir.Program, facts: Analysis, names: ?Names, shared_types: bool, members: []const PublicMember, fn_args: FunctionDriverArgs, compact: bool) render.Error!render.Rendered {
    const Input = zx.facade.DerefOne(op.Input);
    const Program = zx.facade.DerefField(Input, "program");
    const types_view = ir.TypeTable.borrow(zx.facade.DerefField(Program, "types"), program.types);
    const FunctionsView = zx.facade.DerefField(Program, "functions");
    var functions_view: FunctionsView = undefined;
    var functions_ext: zx.facade.DerefOne(@FieldType(FunctionsView, "external")) = undefined;

    ir.FunctionTable.bind(FunctionsView, &functions_view, &functions_ext, &program.functions);

    const FnSymElem = std.meta.Elem(@FieldType(Program, "function_symbols"));

    const fn_syms: @FieldType(Program, "function_symbols") = if (kind == .entry) blk: {
        const syms = try scratch_opt.?.alloc(FnSymElem, program.functions.symbols.len);

        for (program.functions.symbols, syms) |*sym, *dst| dst.* = zx.columns.borrow(FnSymElem, @as(*const ir.SymbolTable, sym));

        break :blk syms;
    } else &.{};

    const native_modules_view = zx.columns.view(zx.facade.DerefField(Program, "native_modules"), &program.native_modules);
    const NativeSignatures = zx.facade.DerefField(Program, "native_signatures");
    var native_signatures: NativeSignatures = undefined;
    var native_signatures_ext: zx.facade.DerefOne(@FieldType(NativeSignatures, "external")) = undefined;

    ir.SignatureTable.bind(NativeSignatures, &native_signatures, &native_signatures_ext, &program.functions);

    const constants = zx.memory.borrowReadFields(.{ .names = "name", .types = "type_id", .values = "value" }, program.constant_exports);
    const exports = zx.memory.borrowReadFields(.{ .names = "name", .types = "type_id" }, program.exports);
    const const_view = constants.bind(zx.facade.DerefField(Program, "constants"));
    const exp_view = exports.bind(zx.facade.DerefField(Program, "exports"));
    const CExports = zx.facade.DerefOptionalField(Program, "c_exports");
    const c_exports_fields = if (program.c_exports.len != 0) zx.memory.borrowReadFields(.{ .symbol_names = "symbol_name", .function_ids = "function_id", .param_names = "param_names", .param_types = "param_types", .return_types = "return_type" }, program.c_exports) else undefined;
    const c_exports_val: CExports = if (program.c_exports.len != 0) c_exports_fields.bind(CExports) else undefined;
    const PublicExports = zx.facade.DerefOptionalField(Program, "public_exports");
    const pub_cols = if (members.len != 0) PublicExportColumns.init(program, members) else undefined;
    const pub_exports: PublicExports = if (members.len != 0) pub_cols.bind(PublicExports, program, facts, names.?, members.len, program.type_only) else undefined;
    const entry_flags_val = zx.columns.view(zx.facade.DerefField(Program, "entry_flags"), facts.entry_flags);
    const StatePlan = zx.facade.DerefField(Program, "state_plan");

    const state_plan_val: StatePlan = .{
        .selected = facts.value.state.selected,
        .element_storage = facts.value.state.element_storage,
        .state_elements = facts.value.state.state_elements,
        .borrowed = facts.value.state.borrowed,
        .unboxed = facts.value.state.unboxed,
        .val_aliases_abi = facts.value.state.val_aliases_abi,
        .view_aliases_abi = facts.value.state.view_aliases_abi,
        .keys = std.mem.sliceAsBytes(facts.value.state.keys),
        .queries = zx.columns.slice(@FieldType(StatePlan, "queries"), facts.value.state.queries),
    };

    const EntryPlan = zx.facade.DerefField(Program, "entry_plan");
    const entry_renewals: zx.facade.DerefField(EntryPlan, "renewals") = .{ .keys = facts.uniqueness.entry.renewals.keys, .paths = facts.uniqueness.entry.renewals.paths };
    const entry_plan_val: EntryPlan = .{ .flags = std.mem.sliceAsBytes(facts.uniqueness.entry.flags), .slot_first = facts.uniqueness.entry.slot_first, .transfers = facts.uniqueness.entry.transfers, .renewals = zx.facade.ref(@FieldType(EntryPlan, "renewals"), &entry_renewals) };
    const FnPlanElem = std.meta.Elem(@FieldType(Program, "function_plans"));

    const fn_plans: @FieldType(Program, "function_plans") = if (kind == .entry) blk: {
        const scratch = scratch_opt.?;
        const fn_renewals = try scratch.alloc(zx.facade.DerefField(FnPlanElem, "renewals"), facts.uniqueness.functions.len);
        const plans = try scratch.alloc(FnPlanElem, facts.uniqueness.functions.len);

        for (facts.uniqueness.functions, fn_renewals, plans) |plan, *renewals_dst, *dst| {
            renewals_dst.* = .{ .keys = plan.renewals.keys, .paths = plan.renewals.paths };
            dst.* = .{ .flags = std.mem.sliceAsBytes(plan.flags), .slot_first = plan.slot_first, .transfers = plan.transfers, .renewals = zx.facade.ref(@FieldType(FnPlanElem, "renewals"), renewals_dst) };
        }

        break :blk plans;
    } else &.{};

    const TargetSym = zx.facade.DerefOptionalField(Program, "target_symbol");
    const TargetPlan = zx.facade.DerefOptionalField(Program, "target_plan");
    const target_idx: usize = if (kind == .function) fn_args.id else 0;
    const target_sym: TargetSym = if (kind == .function) zx.columns.borrow(TargetSym, @as(*const ir.SymbolTable, &program.functions.symbols[target_idx])) else undefined;
    const target_renewals: zx.facade.DerefField(TargetPlan, "renewals") = if (kind == .function) .{ .keys = facts.uniqueness.functions[target_idx].renewals.keys, .paths = facts.uniqueness.functions[target_idx].renewals.paths } else undefined;
    const target_plan: TargetPlan = if (kind == .function) .{ .flags = std.mem.sliceAsBytes(facts.uniqueness.functions[target_idx].flags), .slot_first = facts.uniqueness.functions[target_idx].slot_first, .transfers = facts.uniqueness.functions[target_idx].transfers, .renewals = zx.facade.ref(@FieldType(TargetPlan, "renewals"), &target_renewals) } else undefined;

    const program_ctx: Program = .{
        .types = zx.facade.ref(@FieldType(Program, "types"), &types_view), .functions = zx.facade.ref(@FieldType(Program, "functions"), &functions_view), .function_symbols = fn_syms, .function_files = program.functions.files, .function_store_modes = zx.columns.slice(@FieldType(Program, "function_store_modes"), program.functions.store_modes),
        .native_modules = zx.facade.ref(@FieldType(Program, "native_modules"), &native_modules_view), .native_signatures = zx.facade.ref(@FieldType(Program, "native_signatures"), &native_signatures),
        .entry_mut_mask = program.mut_mask,
        .entry_input_type = @backingInt(program.input_type), .entry_output_type = @backingInt(program.output_type), .entry_symbols = zx.columns.pointer(@FieldType(Program, "entry_symbols"), &program.symbols), .entry_expressions = zx.columns.pointer(@FieldType(Program, "entry_expressions"), &program.expressions), .entry_control = zx.columns.pointer(@FieldType(Program, "entry_control"), program.body.control), .entry_root = if (program.body.root) |root| @backingInt(root) else null, .entry_stores = zx.columns.pointer(@FieldType(Program, "entry_stores"), &program.stores), .entry_store_mode = @fromBackingInt(@backingInt(program.store_mode)), .entry_contracts = zx.columns.borrow(@FieldType(Program, "entry_contracts"), &program.contracts), .entry_flags = zx.facade.ref(@FieldType(Program, "entry_flags"), &entry_flags_val),
        .constants = zx.facade.ref(@FieldType(Program, "constants"), &const_view), .exports = zx.facade.ref(@FieldType(Program, "exports"), &exp_view), .type_only = program.type_only, .shared_types = shared_types, .pending_name = "zx_pending",
        .shard_functions = if (names) |n| n.shard_functions else false,
        .type_names = if (names) |n| n.types else null, .function_modules = if (names) |n| n.functions else null, .c_exports = if (program.c_exports.len != 0) zx.facade.ref(@FieldType(Program, "c_exports"), &c_exports_val) else null, .public_exports = if (members.len != 0) zx.facade.ref(@FieldType(Program, "public_exports"), &pub_exports) else null,
        .state_plan = zx.facade.ref(@FieldType(Program, "state_plan"), &state_plan_val), .layout_types = zx.columns.slice(@FieldType(Program, "layout_types"), facts.layout_types), .slot_counts = facts.basis.slots.counts,
        .growth_functions = facts.grows, .io_functions = facts.io, .process_functions = facts.process, .task_functions = facts.tasks, .value_functions = facts.value.values, .pure_functions = facts.value.pure, .identity_free_functions = facts.identity_free, .local_functions = facts.value.local, .callee_allocates = facts.callee_allocates, .callee_drop_safe = facts.callee_drop_safe, .opaque_types = facts.opaque_types, .internal_functions = facts.internal_functions, .fresh_outputs = facts.fresh_outputs, .constructed_outputs = facts.constructed_outputs, .heap_first = facts.heap_first, .heap_flags = facts.heap_flags,
        .function_errors = if (facts.errors.len == program.functions.count()) facts.errors else null, .entry_plan = zx.facade.ref(@FieldType(Program, "entry_plan"), &entry_plan_val), .function_plans = fn_plans,
        .target_symbol = if (kind == .function) zx.facade.ref(@FieldType(Program, "target_symbol"), &target_sym) else null, .target_plan = if (kind == .function) zx.facade.ref(@FieldType(Program, "target_plan"), &target_plan) else null,
    };

    const input: Input = switch (kind) {
        .entry => .{ .program = zx.facade.ref(@FieldType(Input, "program"), &program_ctx) },
        .function => .{ .program = zx.facade.ref(@FieldType(Input, "program"), &program_ctx), .id = fn_args.id, .regular = fn_args.regular, .thread_needed = fn_args.thread_needed },
    };

    return render.renderPureOpRenderedWith(allocator, backing, op, input, compact);
}
