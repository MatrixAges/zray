const std = @import("std");
const frontend = @import("frontend");
const zx = @import("zx");
const State = @import("state.zig");
const Zx = @import("zx.zig");
const AppState = @import("../../app_state.zig");
const StateHooks = @import("state_hooks.zig");
const Listeners = @import("listeners.zig");
const wrapper_rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxBuildEffectWrapperIr", "rx_build_effect_wrapper_ir");

pub fn resolveEffectEnvType(
    temp: std.mem.Allocator,
    state: *State,
    prepared: Zx.Prepared,
    type_aliases: []const zx.ir.Export,
    f_bindings: []const frontend.project.FunctionImport,
    store_bindings: @FieldType(frontend.Context, "stores"),
    path: []const u8,
    effects_probe_program: anytype,
    effects_probe_atoms: []const u8,
) State.Error!zx.ir.TypeId {
    const probe_bindings = try temp.alloc(frontend.project.FunctionImport, f_bindings.len);
    var b_n: usize = 0;

    for (f_bindings) |b| {
        if (std.mem.eql(u8, b.name, "__zx_apply_fn")) continue;

        probe_bindings[b_n], b_n = .{ b, b_n + 1 };
    }

    const probe = try StateHooks.analyzeProbePub(temp, state, path, prepared, &effects_probe_program.?, effects_probe_atoms, type_aliases, probe_bindings[0..b_n], store_bindings, "failed to merge effect env type");

    for (probe.ir.symbols.names, 0..) |nm, si| if (std.mem.eql(u8, nm, "__zx_eff_env")) return probe.map[probe.ir.symbols.types[si]];

    unreachable;
}

pub fn compileWithEffects(
    temp: std.mem.Allocator,
    state: *State,
    cache: *frontend.project.ParseCache,
    scratch: *zx.Arena,
    index: usize,
    path: []const u8,
    prepared: Zx.Prepared,
    filtered_prepared_in: Zx.Prepared,
    flat_slices: []const *const AppState.Slice,
    flat_reducers: []const *const AppState.SliceReducer,
    local_objects: []const @import("../../store.zig").Object,
    local_refs: []const AppState.StateRef,
    listened_events: []const StateHooks.ListenedEventMeta,
    f_bindings: []const frontend.project.FunctionImport,
    store_bindings: @FieldType(frontend.Context, "stores"),
    lowered_src: []const u8,
    used_context_reqs: []const State.ContextReq,
    orig_input_type: zx.ir.TypeId,
    orig_output_type: zx.ir.TypeId,
    orig_output_void: bool,
    res: anytype,
    destination: State.Finished.Destination,
) State.Error!void {
    const void_id = frontend.types.scalarId(.void);

    const env_type: ?zx.ir.TypeId = if (res.effects_has_env)
        try resolveEffectEnvType(temp, state, prepared, filtered_prepared_in.signature.type_imports, f_bindings, store_bindings, path, res.effects_probe_program, res.effects_probe_atoms)
    else
        null;

    const eff_loaded = try compileEffectsFn(temp, state, scratch, path, prepared, filtered_prepared_in, flat_slices, flat_reducers, local_objects, local_refs, listened_events, f_bindings, env_type, res);
    var inner_prep = filtered_prepared_in;
    const inner_path = try std.fmt.allocPrint(state.allocator, "{s}::__zx_eff_inner", .{path});
    const inner_parsed = frontend.ModuleResult.fromProgram(temp, lowered_src, inner_path, &res.lowered_program.?);

    inner_prep.source = lowered_src;
    inner_prep.parsed = &inner_parsed;
    inner_prep.checked = true;
    inner_prep.bindings.functions = f_bindings;
    inner_prep.signature.signature.exports = &.{};
    inner_prep.signature.signature.constant_exports = &.{};

    if (env_type) |et| {
        inner_prep.signature.type_imports = try appendEffectAliases(temp, inner_prep.signature.type_imports, et, if (orig_output_void) null else orig_output_type);
    }

    var inner_outcome = try Zx.analyze(state, temp, temp, scratch, true, inner_prep, store_bindings);

    if (inner_outcome == .diagnostic) return StateHooks.reportDiag(state, prepared.source, inner_outcome.diagnostic);
    if (res.apply_program != null) try StateHooks.patchApplyHandlesPub(temp, &inner_outcome.analyzed.result.value.ir, res.used_slices, res.apply_conflicts);

    const inner_loaded = try linkEffectPart(temp, state, inner_outcome.analyzed, res.used_listeners, path, "__zx_eff_inner_tx");
    const inner_fn_id = inner_loaded.function.?;
    const eff_fn_id = eff_loaded.function.?;
    const inner_stores = state.functions.stores.items[@intCast(inner_fn_id)];
    const eff_stores = state.functions.stores.items[@intCast(eff_fn_id)];
    const needs_context = inner_stores.count() > 0 or eff_stores.count() > 0 or ((flat_slices.len > 0 or local_refs.len > 0) and isCalledByRx(state, index));
    var defer_fn_id = eff_fn_id;
    var defer_stores = eff_stores;

    if (needs_context) {
        var fallback_path: ?[]const u8 = null;
        var fallback_type = void_id;

        if (eff_stores.count() == 0) {
            if (inner_stores.count() > 0) {
                fallback_path = inner_stores.paths[0];
                fallback_type = @fromBackingInt(inner_stores.types[0]);
            } else if (flat_slices.len > 0) {
                fallback_path = flat_slices[0].identity;
                fallback_type = flat_slices[0].state_type;
            } else {
                fallback_path = local_refs[0].identity;
                fallback_type = local_refs[0].value_type orelse void_id;
            }
        }

        const fn_name = try std.fmt.allocPrint(state.allocator, "{s}::__zx_eff_defer", .{path});
        const wrapper = try buildDeferWrapperPub(temp, temp, state, fn_name, eff_loaded.surface.input_type, !res.effects_has_env, eff_fn_id, eff_stores, fallback_path, fallback_type, "__zx_eff_defer");
        defer_fn_id, defer_stores = .{ wrapper.fn_id, wrapper.stores };
    }

    const union_res = if (needs_context)
        try buildUnionStoresPub(temp, inner_stores, defer_stores)
    else
        UnionStores{ .stores = inner_stores };

    var out_idx: u32 = 0;
    var env_idx: u32 = 0;

    if (res.effects_has_env and !orig_output_void) {
        const obj_names = state.types.items.view().get(inner_loaded.surface.output_type).object.names;

        for (obj_names, 0..) |nm, k| {
            if (std.mem.eql(u8, nm, "__out")) out_idx = @intCast(k);
            if (std.mem.eql(u8, nm, "__env")) env_idx = @intCast(k);
        }
    }

    const w_input_type = inner_loaded.surface.input_type;

    const w_res = wrapper_rule.executeCanonical(temp, .{
        .is_defer = false,
        .input_type = @backingInt(w_input_type),
        .input_void = @backingInt(w_input_type) == @backingInt(void_id),
        .orig_output_type = @backingInt(orig_output_type),
        .orig_output_void = orig_output_void,
        .has_env = res.effects_has_env,
        .env_type = if (env_type) |et| @backingInt(et) else @backingInt(void_id),
        .inner_fn_id = inner_fn_id,
        .inner_output_type = @backingInt(inner_loaded.surface.output_type),
        .inner_slots = union_res.a_slots,
        .target_fn_id = defer_fn_id,
        .defer_slots = union_res.b_slots,
        .out_field_idx = out_idx,
        .env_field_idx = env_idx,
    }) catch |err| return @import("ahead.zig").Preparation.mapFacadeError(err);

    const w_mode: zx.ir.StoreMode = if (needs_context) .orchestration else .transaction;

    if (used_context_reqs.len != 0 and index == state.graph.entry) {
        try StateHooks.requireEntryContextDefaultsPub(state, used_context_reqs);

        var wrap_loaded: frontend.project.artifact.source_link.Loaded = undefined;

        try linkSyntheticProgramPub(temp, state, try std.fmt.allocPrint(state.allocator, "{s}::__zx_eff_ctx", .{path}), w_input_type, orig_output_type, w_mode, union_res.stores, &.{}, &.{}, w_res, .{ .value = wrap_loaded.destination() });
        try StateHooks.compileEntryContextWrapperFn(temp, state, path, prepared, wrap_loaded.function.?, wrap_loaded.surface.input_type, state.functions.stores.items[@intCast(wrap_loaded.function.?)], used_context_reqs, orig_input_type, destination);

        Zx.releaseSyntax(state, cache, index);

        return;
    }

    try linkSyntheticProgramPub(temp, state, path, w_input_type, orig_output_type, w_mode, union_res.stores, prepared.signature.signature.exports, prepared.signature.signature.constant_exports, w_res, destination);
    try StateHooks.registerContextMetaPub(state, destination, used_context_reqs, orig_input_type);

    Zx.releaseSyntax(state, cache, index);
}

fn compileEffectsFn(
    temp: std.mem.Allocator,
    state: *State,
    scratch: *zx.Arena,
    path: []const u8,
    prepared: Zx.Prepared,
    filtered_prepared_in: Zx.Prepared,
    flat_slices: []const *const AppState.Slice,
    flat_reducers: []const *const AppState.SliceReducer,
    local_objects: []const @import("../../store.zig").Object,
    local_refs: []const AppState.StateRef,
    listened_events: []const StateHooks.ListenedEventMeta,
    f_bindings: []const frontend.project.FunctionImport,
    env_type: ?zx.ir.TypeId,
    res: anytype,
) State.Error!frontend.project.artifact.source_link.Loaded {
    const eff_helper_synths = try StateHooks.registerHelpersPub(temp, state, prepared.bindings.selector_imports, flat_reducers, res.effect_helpers);
    const eff_synths = try StateHooks.appendListenerSynthsPub(temp, state, listened_events, res.effect_used_listeners, eff_helper_synths);
    const base_keep = try temp.alloc(frontend.project.FunctionImport, f_bindings.len + eff_synths.len);
    var n: usize = 0;

    for (f_bindings) |b| {
        if (std.mem.startsWith(u8, b.name, "__zx_sh_") or std.mem.startsWith(u8, b.name, "__zx_lst_") or std.mem.eql(u8, b.name, "__zx_apply_fn")) continue;

        base_keep[n], n = .{ b, n + 1 };
    }

    for (eff_synths) |s| {
        base_keep[n], n = .{ .{ .name = s.alias, .namespace = null, .id = s.id, .input_type = s.input_type, .output_type = s.output_type, .intrinsic = null }, n + 1 };
    }

    const eff_stores = try StateHooks.buildStoreBindingsPub(temp, state, flat_slices, local_objects, res.effect_used_slices, prepared.bindings.ref_imports, res.effect_used_refs, local_refs, res.effect_used_listeners);
    const eff_src = try StateHooks.joinSourcePub(temp, prepared.source, res.effects_atoms);
    const eff_path = try std.fmt.allocPrint(state.allocator, "{s}::__zx_effects", .{path});
    const eff_parsed = frontend.ModuleResult.fromProgram(temp, eff_src, eff_path, &res.effects_program.?);
    var eff_prep = filtered_prepared_in;
    eff_prep.source, eff_prep.parsed, eff_prep.checked = .{ eff_src, &eff_parsed, true };
    eff_prep.signature.signature.exports, eff_prep.signature.signature.constant_exports = .{ &.{}, &.{} };
    eff_prep.bindings.functions, eff_prep.bindings.published = .{ base_keep[0..n], &.{} };

    if (env_type) |et| {
        eff_prep.signature.type_imports = try appendEffectAliases(temp, eff_prep.signature.type_imports, et, null);
    }

    const outcome = try Zx.analyze(state, temp, temp, scratch, true, eff_prep, eff_stores);

    if (outcome == .diagnostic) return StateHooks.reportDiag(state, prepared.source, outcome.diagnostic);

    return linkEffectPart(temp, state, outcome.analyzed, res.effect_used_listeners, path, "__zx_effects_tx");
}

fn linkEffectPart(temp: std.mem.Allocator, state: *State, analyzed: Zx.Analyzed, listeners: []const u64, path: []const u8, suffix: []const u8) State.Error!frontend.project.artifact.source_link.Loaded {
    var loaded: frontend.project.artifact.source_link.Loaded = undefined;

    try Zx.link(state, analyzed, .{ .value = loaded.destination() });

    const id = loaded.function.?;

    if (listeners.len == 0 or !StateHooks.hasWritableSlice(state.functions.stores.items[@intCast(id)])) return loaded;

    var wrapped: frontend.project.artifact.source_link.Loaded = undefined;
    const tx_path = try std.fmt.allocPrint(state.allocator, "{s}::{s}", .{ path, suffix });

    try StateHooks.wrapTxIfNeededPub(temp, state, tx_path, id, loaded.surface.input_type, loaded.surface.output_type, &.{}, &.{}, .{ .value = wrapped.destination() });

    return wrapped;
}

fn appendEffectAliases(temp: std.mem.Allocator, base: []const zx.ir.Export, env_type: zx.ir.TypeId, output: ?zx.ir.TypeId) ![]const zx.ir.Export {
    var aliases = try std.ArrayList(zx.ir.Export).initCapacity(temp, base.len + 1 + @intFromBool(output != null));

    aliases.appendSliceAssumeCapacity(base);
    aliases.appendAssumeCapacity(.{ .name = "__ZxEffEnv", .type_id = env_type });

    if (output) |tid| aliases.appendAssumeCapacity(.{ .name = "__ZxEffOut", .type_id = tid });

    return aliases.items;
}

pub const UnionStores = struct {
    stores: zx.ir.StoreTable,
    a_slots: []const u32 = &.{},
    b_slots: []const u32 = &.{},
};

pub fn buildUnionStoresPub(alloc: std.mem.Allocator, a: zx.ir.StoreTable, b: zx.ir.StoreTable) State.Error!UnionStores {
    const r = (try Listeners.execOp(alloc, "UnionStores", .{
        .a_paths = a.paths,
        .a_types = a.types,
        .a_readable = a.readable,
        .a_writable = a.writable,
        .b_paths = b.paths,
        .b_types = b.types,
        .b_readable = b.readable,
        .b_writable = b.writable,
    })).UnionStores;

    return .{
        .stores = .{
            .paths = r.paths,
            .handles = r.handles,
            .types = r.types,
            .readable = r.readable,
            .writable = r.writable,
        },
        .a_slots = r.a_slots,
        .b_slots = r.b_slots,
    };
}

pub fn buildDeferWrapperPub(temp: std.mem.Allocator, store_alloc: std.mem.Allocator, state: *State, fn_name: []const u8, in_type: zx.ir.TypeId, input_void: bool, target_fn_id: u32, target_stores: zx.ir.StoreTable, fallback_path: ?[]const u8, fallback_type: zx.ir.TypeId, handle_tag: []const u8) State.Error!struct { fn_id: u32, stores: zx.ir.StoreTable } {
    const void_id = frontend.types.scalarId(.void);

    const stores: zx.ir.StoreTable = if (target_stores.count() > 0) blk: {
        const handles = try store_alloc.dupe([]const u8, target_stores.handles);
        handles[0] = try store_alloc.dupe(u8, handle_tag);

        var tagged = target_stores;
        tagged.handles = handles;

        break :blk tagged;
    } else .{
        .paths = try Listeners.dupeStrings(store_alloc, &.{fallback_path.?}),
        .handles = try Listeners.dupeStrings(store_alloc, &.{handle_tag}),
        .types = try store_alloc.dupe(u32, &.{@backingInt(fallback_type)}),
        .readable = try store_alloc.dupe(bool, &.{false}),
        .writable = try store_alloc.dupe(bool, &.{false}),
    };

    const slots = try temp.alloc(u32, target_stores.count());

    for (slots, 0..) |*slot, i| slot.* = @intCast(i);

    const ir = wrapper_rule.executeCanonical(temp, .{
        .is_defer = true,
        .input_type = @backingInt(in_type),
        .input_void = input_void,
        .orig_output_type = @backingInt(void_id),
        .orig_output_void = true,
        .has_env = false,
        .env_type = @backingInt(void_id),
        .inner_fn_id = target_fn_id,
        .inner_output_type = @backingInt(void_id),
        .inner_slots = &.{},
        .target_fn_id = target_fn_id,
        .defer_slots = slots,
        .out_field_idx = 0,
        .env_field_idx = 0,
    }) catch |err| return @import("ahead.zig").Preparation.mapFacadeError(err);

    var loaded: frontend.project.artifact.source_link.Loaded = undefined;

    try linkSyntheticProgramPub(temp, state, fn_name, in_type, void_id, .orchestration, stores, &.{}, &.{}, ir, .{ .value = loaded.destination() });

    return .{ .fn_id = loaded.function.?, .stores = stores };
}

fn isCalledByRx(state: *const State, index: usize) bool {
    const modules = state.graph.modules.items(.dependencies);

    for (state.graph.sources.zx_count..state.graph.sources.rx_end) |m| {
        for (modules[m]) |edge| {
            if (edge.target == .source and edge.target.source == index) return true;
        }
    }

    return false;
}

pub fn linkSyntheticProgramPub(temp: std.mem.Allocator, state: *State, file_name: []const u8, input_type: zx.ir.TypeId, output_type: zx.ir.TypeId, store_mode: zx.ir.StoreMode, stores: zx.ir.StoreTable, exports: []const zx.ir.Export, constant_exports: []const zx.ir.Constant, res: anytype, destination: State.Finished.Destination) State.Error!void {
    const ctrl_ptr = try temp.create(zx.ir.ControlTable);
    ctrl_ptr.* = zx.columns.view(zx.ir.ControlTable, res.control);

    var prog: zx.ir.Program = .{
        .file_name = file_name,
        .types = state.types.items.view(),
        .functions = state.functions.view(),
        .native_modules = state.native_modules.view(),
        .store_mode = store_mode,
        .stores = stores,
        .exports = exports,
        .constant_exports = constant_exports,
        .input_type = input_type,
        .output_type = output_type,
        .symbols = zx.columns.view(zx.ir.SymbolTable, res.symbols),
        .expressions = zx.columns.view(zx.ir.ExpressionTable, res.expressions),
        .body = .{ .control = ctrl_ptr, .root = @fromBackingInt(res.root) },
    };

    var reporter: zx.Reporter = .{};

    prog.output_ownership = frontend.analyzeOwnership(temp, prog, &reporter) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else state.reject(.{ .offset = 0, .line = 1, .column = 1 }, "ownership", reporter.diagnostic.?.message);

    try @import("../mixed.zig").Body.link(state, &.{ .program = prog, .nominal_types = state.types.origins.items.view(), .owned_declarations = true }, .{ .functions = state.functions.count(), .types = state.types.items.count() }, null, destination);
}
