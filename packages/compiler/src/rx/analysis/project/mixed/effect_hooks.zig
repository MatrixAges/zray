const std = @import("std");
const frontend = @import("frontend");
const zx = @import("zx");
const State = @import("state.zig");
const Zx = @import("zx.zig");
const AppState = @import("../../app_state.zig");
const StateHooks = @import("state_hooks.zig");
const wrapper_rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxBuildEffectWrapperIr", "rx_build_effect_wrapper_ir");

pub fn resolveEffectEnvType(
    temp: std.mem.Allocator,
    state: *State,
    prepared: Zx.Prepared,
    type_aliases: []const zx.ir.Export,
    f_bindings: []const frontend.project.FunctionImport,
    store_bindings: @FieldType(frontend.Context, "stores"),
    lowered_parsed: *const frontend.ModuleResult,
    lowered_src: []const u8,
    probe_body: u64,
) State.Error!zx.ir.TypeId {
    var probe_parsed = lowered_parsed.*;
    probe_parsed.indexed.output.body = probe_body;
    const orig_imps = probe_parsed.indexed.output.imports;
    const kept_imps = try temp.alloc(@TypeOf(orig_imps[0]), orig_imps.len);
    var i_n: usize = 0;

    for (orig_imps) |imp| {
        const drop_apply = if (imp.count == 1) blk: {
            const sp = probe_parsed.indexed.output.import_names[imp.first];

            break :blk std.mem.eql(u8, lowered_src[@intCast(sp.start)..@intCast(sp.end)], "__zx_apply_fn");
        } else false;

        const drop_eff_alias = if (imp.kind == .TypeOnly and imp.count > 0) blk: {
            const sp = probe_parsed.indexed.output.import_names[imp.first];

            break :blk std.mem.startsWith(u8, lowered_src[@intCast(sp.start)..@intCast(sp.end)], "__ZxEff");
        } else false;

        if (!drop_apply and !drop_eff_alias) {
            kept_imps[i_n], i_n = .{ imp, i_n + 1 };
        }
    }

    probe_parsed.indexed.output.imports = kept_imps[0..i_n];
    const probe_bindings = try temp.alloc(frontend.project.FunctionImport, f_bindings.len);
    var b_n: usize = 0;

    for (f_bindings) |b| {
        if (std.mem.eql(u8, b.name, "__zx_apply_fn")) continue;

        probe_bindings[b_n], b_n = .{ b, b_n + 1 };
    }

    const filtered_probe_bindings = probe_bindings[0..b_n];
    const orig_nodes = probe_parsed.indexed.output.types.nodes;
    const patched_nodes = try temp.dupe(@TypeOf(orig_nodes[0]), orig_nodes);
    const probe_src = try std.mem.concat(temp, u8, &.{ lowered_src, "void" });

    for (probe_parsed.indexed.output.declarations) |d| {
        if (!d.enumeration and std.mem.eql(u8, lowered_src[@intCast(d.name.start)..@intCast(d.name.end)], "Output")) {
            patched_nodes[@intCast(d.value)] = .{
                .kind = .Named,
                .name = .{ .start = @intCast(lowered_src.len), .end = @intCast(lowered_src.len + 4) },
                .child = 0,
                .head = 0,
                .count = 0,
            };
        }
    }

    probe_parsed.indexed.source = probe_src;
    probe_parsed.indexed.output.types.nodes = patched_nodes;

    var p = try frontend.analyzeResolvedIn(temp, &probe_parsed, .{ .types = state.types.items.view(), .nominal_types = state.types.origins.items.view(), .native_modules = state.native_modules.view(), .stores = store_bindings, .base_index = &state.types.base_index }, .{ .aliases = type_aliases, .constant_imports = prepared.signature.constant_imports, .imports = filtered_probe_bindings, .functions = state.functions.view(), .verified_functions = state.verifiedFunctions(), .store_initializers = state.initializers.items, .generator_modules = if (prepared.bindings.generator_imports.len != 0) state.generator_modules.items else &.{}, .generator_imports = prepared.bindings.generator_imports });

    if (p.value == .diagnostic and std.mem.eql(u8, p.value.diagnostic.message, "unused private function") and probe_parsed.indexed.output.private_functions.len != 0) {
        probe_parsed.indexed.output.private_functions = &.{};
        p = try frontend.analyzeResolvedIn(temp, &probe_parsed, .{ .types = state.types.items.view(), .nominal_types = state.types.origins.items.view(), .native_modules = state.native_modules.view(), .stores = store_bindings, .base_index = &state.types.base_index }, .{ .aliases = type_aliases, .constant_imports = prepared.signature.constant_imports, .imports = filtered_probe_bindings, .functions = state.functions.view(), .verified_functions = state.verifiedFunctions(), .store_initializers = state.initializers.items, .generator_modules = if (prepared.bindings.generator_imports.len != 0) state.generator_modules.items else &.{}, .generator_imports = prepared.bindings.generator_imports });
    }

    if (p.value == .diagnostic) return StateHooks.reportDiag(state, prepared.source, p.value.diagnostic);

    const prev_types = state.types.items.count();
    const map = state.types.appendAnalyzed(temp, temp, p.value.ir.types, p.nominal_types, prev_types) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else state.fail(.{ .offset = 0, .line = 1, .column = 1 }, "failed to merge effect env type");

    if (state.types.items.count() > prev_types) state.types.base_index.invalidate();
    for (p.value.ir.symbols.names, 0..) |nm, si| if (std.mem.eql(u8, nm, "__zx_eff_env")) return map[p.value.ir.symbols.types[si]];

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
    lowered_parsed_in: *const frontend.ModuleResult,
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
        try resolveEffectEnvType(temp, state, prepared, filtered_prepared_in.signature.type_imports, f_bindings, store_bindings, lowered_parsed_in, lowered_src, res.effects_probe_body.?)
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

    if (res.effects_has_env) {
        inner_prep.signature.type_imports = try appendEffectAliases(temp, inner_prep.signature.type_imports, env_type.?, orig_output_type, orig_output_void);
    }

    var inner_outcome = try Zx.analyze(state, temp, temp, scratch, true, inner_prep, store_bindings);

    if (inner_outcome == .diagnostic) return StateHooks.reportDiag(state, prepared.source, inner_outcome.diagnostic);

    if (res.apply_program != null) {
        const handles = try temp.dupe([]const u8, inner_outcome.analyzed.result.value.ir.stores.handles);
        var slot: usize = 0;

        for (res.used_slices, 0..) |u, u_idx| if (u.has_read or u.has_write) {
            handles[slot] = try std.fmt.allocPrint(temp, "__zx_apply:{d}{d}", .{ @intFromBool(u.has_write), @intFromBool(res.apply_conflicts[u_idx]) });
            slot += 1;
        };

        inner_outcome.analyzed.result.value.ir.stores.handles = handles;
    }

    var inner_loaded: frontend.project.artifact.source_link.Loaded = undefined;

    try Zx.link(state, inner_outcome.analyzed, .{ .value = inner_loaded.destination() });

    if (res.used_listeners.len != 0 and StateHooks.hasWritableSlice(state.functions.stores.items[@intCast(inner_loaded.function.?)])) {
        var wrapped_inner: frontend.project.artifact.source_link.Loaded = undefined;

        try StateHooks.wrapTxIfNeededPub(temp, state, try std.fmt.allocPrint(state.allocator, "{s}::__zx_eff_inner_tx", .{path}), inner_loaded.function.?, inner_loaded.surface.input_type, inner_loaded.surface.output_type, &.{}, &.{}, .{ .value = wrapped_inner.destination() });

        inner_loaded = wrapped_inner;
    }

    const inner_fn_id = inner_loaded.function.?;
    const eff_fn_id = eff_loaded.function.?;
    const inner_stores = state.functions.stores.items[@intCast(inner_fn_id)];
    const eff_stores = state.functions.stores.items[@intCast(eff_fn_id)];
    const needs_context = inner_stores.count() > 0 or eff_stores.count() > 0 or ((flat_slices.len > 0 or local_refs.len > 0) and isCalledByRx(state, index));
    var defer_fn_id = eff_fn_id;
    var defer_stores = eff_stores;

    if (needs_context) {
        const d_stores: zx.ir.StoreTable = if (eff_stores.count() > 0) blk: {
            const handles = try temp.dupe([]const u8, eff_stores.handles);

            handles[0] = "__zx_eff_defer";

            break :blk .{ .paths = eff_stores.paths, .types = eff_stores.types, .handles = handles, .readable = eff_stores.readable, .writable = eff_stores.writable };
        } else if (inner_stores.count() > 0) .{
            .paths = try temp.dupe([]const u8, &.{inner_stores.paths[0]}),
            .types = try temp.dupe(u32, &.{inner_stores.types[0]}),
            .handles = try temp.dupe([]const u8, &.{"__zx_eff_defer"}),
            .readable = try temp.dupe(bool, &.{false}),
            .writable = try temp.dupe(bool, &.{false}),
        } else if (flat_slices.len > 0) .{
            .paths = try temp.dupe([]const u8, &.{flat_slices[0].identity}),
            .types = try temp.dupe(u32, &.{@backingInt(flat_slices[0].state_type)}),
            .handles = try temp.dupe([]const u8, &.{"__zx_eff_defer"}),
            .readable = try temp.dupe(bool, &.{false}),
            .writable = try temp.dupe(bool, &.{false}),
        } else .{
            .paths = try temp.dupe([]const u8, &.{local_refs[0].identity}),
            .types = try temp.dupe(u32, &.{@backingInt(local_refs[0].value_type orelse void_id)}),
            .handles = try temp.dupe([]const u8, &.{"__zx_eff_defer"}),
            .readable = try temp.dupe(bool, &.{false}),
            .writable = try temp.dupe(bool, &.{false}),
        };

        const eff_slots = try temp.alloc(u32, eff_stores.count());

        for (eff_slots, 0..) |*s, k| s.* = @intCast(k);

        const d_res = executeWrapperRule(temp, .{
            .is_defer = true,
            .input_type = @backingInt(eff_loaded.surface.input_type),
            .input_void = !res.effects_has_env,
            .orig_output_type = @backingInt(void_id),
            .orig_output_void = true,
            .has_env = res.effects_has_env,
            .env_type = if (env_type) |et| @backingInt(et) else @backingInt(void_id),
            .inner_fn_id = inner_fn_id,
            .inner_output_type = @backingInt(void_id),
            .inner_slots = &.{},
            .target_fn_id = eff_fn_id,
            .defer_slots = eff_slots,
            .out_field_idx = 0,
            .env_field_idx = 0,
        }) catch |err| return mapWrapperErr(err);

        var d_loaded: frontend.project.artifact.source_link.Loaded = undefined;

        try linkSyntheticProgram(temp, state, try std.fmt.allocPrint(state.allocator, "{s}::__zx_eff_defer", .{path}), eff_loaded.surface.input_type, void_id, .orchestration, d_stores, &.{}, &.{}, d_res, .{ .value = d_loaded.destination() });

        defer_fn_id = d_loaded.function.?;
        defer_stores = d_stores;
    }

    const union_res = if (needs_context)
        try buildUnionStores(temp, inner_stores, defer_stores)
    else
        UnionStores{ .stores = inner_stores, .inner_slots = &.{}, .defer_slots = &.{} };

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

    const w_res = executeWrapperRule(temp, .{
        .is_defer = false,
        .input_type = @backingInt(w_input_type),
        .input_void = @backingInt(w_input_type) == @backingInt(void_id),
        .orig_output_type = @backingInt(orig_output_type),
        .orig_output_void = orig_output_void,
        .has_env = res.effects_has_env,
        .env_type = if (env_type) |et| @backingInt(et) else @backingInt(void_id),
        .inner_fn_id = inner_fn_id,
        .inner_output_type = @backingInt(inner_loaded.surface.output_type),
        .inner_slots = union_res.inner_slots,
        .target_fn_id = defer_fn_id,
        .defer_slots = union_res.defer_slots,
        .out_field_idx = out_idx,
        .env_field_idx = env_idx,
    }) catch |err| return mapWrapperErr(err);

    const w_mode: zx.ir.StoreMode = if (needs_context) .orchestration else .transaction;

    if (used_context_reqs.len != 0 and index == state.graph.entry) {
        for (used_context_reqs) |req| {
            if (req.default_program == null) {
                return state.reject(.{ .offset = 0, .line = 1, .column = 1 }, "capability", try std.fmt.allocPrint(state.allocator, "Context '{s}' requires an enclosing <Provider context=\"...\" value={{...}} /> or a default value", .{req.identity}));
            }
        }

        var wrap_loaded: frontend.project.artifact.source_link.Loaded = undefined;

        try linkSyntheticProgram(temp, state, try std.fmt.allocPrint(state.allocator, "{s}::__zx_eff_ctx", .{path}), w_input_type, orig_output_type, w_mode, union_res.stores, &.{}, &.{}, w_res, .{ .value = wrap_loaded.destination() });
        try StateHooks.compileEntryContextWrapperFn(temp, state, path, prepared, wrap_loaded.function.?, wrap_loaded.surface.input_type, state.functions.stores.items[@intCast(wrap_loaded.function.?)], used_context_reqs, orig_input_type, destination);

        Zx.releaseSyntax(state, cache, index);

        return;
    }

    try linkSyntheticProgram(temp, state, path, w_input_type, orig_output_type, w_mode, union_res.stores, prepared.signature.signature.exports, prepared.signature.signature.constant_exports, w_res, destination);

    if (used_context_reqs.len != 0) {
        if (destination.value.function.*) |fn_id| {
            try state.fn_contexts.put(state.allocator, fn_id, used_context_reqs);
            try state.fn_context_meta.put(state.allocator, fn_id, .{ .orig_input = orig_input_type, .wrap_kind = .struct_wrap });
        }
    }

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
        const prev = eff_prep.signature.type_imports;
        const next = try temp.alloc(zx.ir.Export, prev.len + 1);

        @memcpy(next[0..prev.len], prev);

        next[prev.len] = .{ .name = "__ZxEffEnv", .type_id = et };
        eff_prep.signature.type_imports = next;
    }

    const outcome = try Zx.analyze(state, temp, temp, scratch, true, eff_prep, eff_stores);

    if (outcome == .diagnostic) return StateHooks.reportDiag(state, prepared.source, outcome.diagnostic);

    var loaded: frontend.project.artifact.source_link.Loaded = undefined;

    try Zx.link(state, outcome.analyzed, .{ .value = loaded.destination() });

    if (res.effect_used_listeners.len != 0 and StateHooks.hasWritableSlice(state.functions.stores.items[@intCast(loaded.function.?)])) {
        var wrapped_eff: frontend.project.artifact.source_link.Loaded = undefined;

        try StateHooks.wrapTxIfNeededPub(temp, state, try std.fmt.allocPrint(state.allocator, "{s}::__zx_effects_tx", .{path}), loaded.function.?, loaded.surface.input_type, loaded.surface.output_type, &.{}, &.{}, .{ .value = wrapped_eff.destination() });

        return wrapped_eff;
    }

    return loaded;
}

fn appendEffectAliases(temp: std.mem.Allocator, base: []const zx.ir.Export, env_type: zx.ir.TypeId, orig_output_type: zx.ir.TypeId, orig_output_void: bool) ![]const zx.ir.Export {
    const extra: usize = if (orig_output_void) 1 else 2;
    const out = try temp.alloc(zx.ir.Export, base.len + extra);

    @memcpy(out[0..base.len], base);

    out[base.len] = .{ .name = "__ZxEffEnv", .type_id = env_type };

    if (!orig_output_void) out[base.len + 1] = .{ .name = "__ZxEffOut", .type_id = orig_output_type };

    return out;
}

pub const UnionStores = struct {
    stores: zx.ir.StoreTable,
    inner_slots: []const u32,
    defer_slots: []const u32,
};

pub fn buildUnionStoresPub(temp: std.mem.Allocator, a: zx.ir.StoreTable, b: zx.ir.StoreTable) !UnionStores {
    return buildUnionStores(temp, a, b);
}

fn buildUnionStores(temp: std.mem.Allocator, a: zx.ir.StoreTable, b: zx.ir.StoreTable) !UnionStores {
    var paths: std.ArrayList([]const u8) = .empty;
    var types: std.ArrayList(u32) = .empty;
    var handles: std.ArrayList([]const u8) = .empty;
    var readable: std.ArrayList(bool) = .empty;
    var writable: std.ArrayList(bool) = .empty;
    const a_slots = try temp.alloc(u32, a.count());
    const b_slots = try temp.alloc(u32, b.count());

    for (0..a.count()) |i| {
        const slot = try appendOrMergeStore(temp, &paths, &types, &handles, &readable, &writable, a.paths[i], a.types[i], a.readable[i], a.writable[i]);

        a_slots[i] = slot;
    }

    for (0..b.count()) |i| {
        const slot = try appendOrMergeStore(temp, &paths, &types, &handles, &readable, &writable, b.paths[i], b.types[i], b.readable[i], b.writable[i]);
        b_slots[i] = slot;
    }

    return .{
        .stores = .{
            .paths = try paths.toOwnedSlice(temp),
            .types = try types.toOwnedSlice(temp),
            .handles = try handles.toOwnedSlice(temp),
            .readable = try readable.toOwnedSlice(temp),
            .writable = try writable.toOwnedSlice(temp),
        },
        .inner_slots = a_slots,
        .defer_slots = b_slots,
    };
}

fn appendOrMergeStore(temp: std.mem.Allocator, paths: *std.ArrayList([]const u8), types: *std.ArrayList(u32), handles: *std.ArrayList([]const u8), readable: *std.ArrayList(bool), writable: *std.ArrayList(bool), path_val: []const u8, type_val: u32, r_val: bool, w_val: bool) !u32 {
    for (paths.items, 0..) |existing, idx| {
        if (std.mem.eql(u8, existing, path_val)) {
            readable.items[idx] = readable.items[idx] or r_val;
            writable.items[idx] = writable.items[idx] or w_val;

            return @intCast(idx);
        }
    }

    const idx: u32 = @intCast(paths.items.len);

    try paths.append(temp, path_val);
    try types.append(temp, type_val);
    try handles.append(temp, try std.fmt.allocPrint(temp, "$__eff_w_{d}", .{idx}));
    try readable.append(temp, r_val);
    try writable.append(temp, w_val);

    return idx;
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
    return linkSyntheticProgram(temp, state, file_name, input_type, output_type, store_mode, stores, exports, constant_exports, res, destination);
}

pub fn executeWrapperRulePub(temp: std.mem.Allocator, arg: wrapper_rule.ValueInput) !wrapper_rule.ValueOutput {
    return executeWrapperRule(temp, arg);
}

pub fn mapWrapperErrPub(err: anyerror) State.Error {
    return mapWrapperErr(err);
}

fn linkSyntheticProgram(temp: std.mem.Allocator, state: *State, file_name: []const u8, input_type: zx.ir.TypeId, output_type: zx.ir.TypeId, store_mode: zx.ir.StoreMode, stores: zx.ir.StoreTable, exports: []const zx.ir.Export, constant_exports: []const zx.ir.Constant, res: anytype, destination: State.Finished.Destination) State.Error!void {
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

fn executeWrapperRule(temp: std.mem.Allocator, arg: wrapper_rule.ValueInput) !wrapper_rule.ValueOutput {
    return wrapper_rule.executeCanonical(temp, arg);
}

fn mapWrapperErr(err: anyerror) State.Error {
    return switch (@as(anyerror, err)) {
        error.OutOfMemory => error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => error.InternalOverflow,
        else => unreachable,
    };
}
