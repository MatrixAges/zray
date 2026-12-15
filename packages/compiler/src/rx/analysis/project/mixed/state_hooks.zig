const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const Zx = @import("zx.zig");
const State = @import("state.zig");
const AppState = @import("../../app_state.zig");

const lower_rule = zx.facade.Operation(
    @import("generated_rx_analysis_facade"),
    "RxLowerStateHooks",
    "rx_lower_state_hooks",
);

const SliceMeta = std.meta.Elem(@FieldType(lower_rule.ValueInput, "all_slices"));
const ReducerMeta = std.meta.Elem(@FieldType(lower_rule.ValueInput, "all_reducers"));
const StateImportMeta = std.meta.Elem(@FieldType(lower_rule.ValueInput, "state_imports"));
const SelectorImportMeta = std.meta.Elem(@FieldType(lower_rule.ValueInput, "selector_imports"));
const ActionImportMeta = std.meta.Elem(@FieldType(lower_rule.ValueInput, "action_imports"));
const RawContextImportMeta = std.meta.Elem(@FieldType(lower_rule.ValueInput, "raw_context_imports"));
const RawContextCalleeMeta = std.meta.Elem(@FieldType(lower_rule.ValueInput, "raw_context_callees"));
const RefImportMeta = std.meta.Elem(@FieldType(lower_rule.ValueInput, "ref_imports"));
pub const ListenedEventMeta = std.meta.Elem(@FieldType(lower_rule.ValueInput, "listened_events"));

const SynthImport = struct {
    alias: []const u8,
    id: zx.ir.FunctionId,
    input_type: zx.ir.TypeId,
    output_type: zx.ir.TypeId,
};

pub fn compile(
    state: *State,
    cache: *frontend.project.ParseCache,
    index: usize,
    prepared: Zx.Prepared,
    destination: State.Finished.Destination,
) State.Error!void {
    state.owner = index;
    const temp = state.scratch.allocator();
    var scratch = zx.Arena.init(temp);

    defer scratch.deinit();

    var slice_count: usize = 0;
    var reducer_count: usize = 0;

    for (state.definitions) |def| {
        slice_count += def.slices.len;

        for (def.slices) |sl| reducer_count += sl.reducers.len;
    }

    const flat_slices = try temp.alloc(*const AppState.Slice, slice_count);
    const flat_reducers = try temp.alloc(*const AppState.SliceReducer, reducer_count);
    const all_slices = try temp.alloc(SliceMeta, slice_count);
    const all_reducers = try temp.alloc(ReducerMeta, reducer_count);
    var s_pos: usize = 0;
    var r_pos: usize = 0;

    for (state.definitions) |def| {
        for (def.slices) |*sl| {
            const first_r = r_pos;

            for (sl.reducers) |*r| {
                flat_reducers[r_pos] = r;

                all_reducers[r_pos] = .{
                    .name = r.name,
                    .is_extra = r.is_extra,
                    .has_payload = r.payload_type != null,
                    .payload_type = if (r.payload_type) |pt| @backingInt(pt) else null,
                };

                r_pos += 1;
            }

            flat_slices[s_pos] = sl;
            all_slices[s_pos] = .{ .identity = sl.identity, .first_reducer = first_r, .reducer_count = sl.reducers.len };
            s_pos += 1;
        }
    }

    const state_imports = try temp.alloc(StateImportMeta, prepared.bindings.state_imports.len);

    for (prepared.bindings.state_imports, state_imports) |imp, *slot| {
        slot.* = .{ .local_name = imp.local_name, .slice_index = findSliceIndex(flat_slices, imp.slice) };
    }

    const selector_imports = try temp.alloc(SelectorImportMeta, prepared.bindings.selector_imports.len);

    for (prepared.bindings.selector_imports, selector_imports, 0..) |imp, *slot, idx| {
        slot.* = .{
            .local_name = imp.local_name,
            .slice_index = findSliceIndex(flat_slices, imp.slice),
            .selector_index = idx,
            .has_arg = imp.selector.arg_type != null,
        };
    }

    const action_imports = try temp.alloc(ActionImportMeta, prepared.bindings.action_imports.len);

    for (prepared.bindings.action_imports, action_imports) |imp, *slot| {
        slot.* = .{
            .local_name = imp.local_name,
            .action_type = imp.action.action_type,
            .has_payload = imp.action.payload_type != null,
            .payload_type = if (imp.action.payload_type) |pt| @backingInt(pt) else null,
        };
    }

    const raw_prog = prepared.parsed.programOutput();
    const import_count = raw_prog.imports.len;
    const dep_edges = state.graph.modules.items(.dependencies)[index];
    const state_source_edges = try temp.alloc(bool, import_count);

    for (raw_prog.imports, 0..) |imp, i| {
        const matched_edge = if (imp.span.start != 0) blk: {
            for (dep_edges) |edge| if (edge.location.offset == imp.span.start) break :blk edge;

            break :blk null;
        } else if (i < dep_edges.len) dep_edges[i] else null;

        state_source_edges[i] = if (matched_edge) |edge| edge.target == .source and edge.target.source >= state.graph.sources.rx_end else false;
    }

    const listened_events = try temp.alloc(ListenedEventMeta, state.listener_keys.items.len);

    for (state.listener_keys.items, listened_events, 0..) |k, *slot, li| {
        const disp = state.listener_dispatchers.get(k).?;

        slot.* = .{
            .key = k,
            .alias = try std.fmt.allocPrint(temp, "__zx_lst_{d}", .{li}),
            .takes_payload = disp.payload_type != null,
        };
    }

    const raw_context_imports = try temp.alloc(RawContextImportMeta, prepared.bindings.context_imports.len);

    for (prepared.bindings.context_imports, raw_context_imports) |imp, *slot| {
        slot.* = .{ .local_name = imp.local_name, .identity = imp.context.identity };
    }

    const raw_context_callees = try temp.alloc(RawContextCalleeMeta, prepared.bindings.context_callees.len);

    for (prepared.bindings.context_callees, raw_context_callees) |callee, *slot| {
        const ids = try temp.alloc([]const u8, callee.contexts.len);

        for (callee.contexts, ids) |req, *id_slot| id_slot.* = req.identity;

        slot.* = .{
            .local_name = callee.local_name,
            .orig_input_void = callee.orig_input_void,
            .identities = ids,
        };
    }

    const ref_imports = try temp.alloc(RefImportMeta, prepared.bindings.ref_imports.len);

    for (prepared.bindings.ref_imports, ref_imports) |imp, *slot| {
        slot.* = .{ .local_name = imp.local_name, .identity = imp.ref.identity };
    }

    const void_id = @backingInt(frontend.types.scalarId(.void));
    const orig_input_type = prepared.signature.signature.ports.input_type;
    const orig_output_type = prepared.signature.signature.ports.output_type;
    const orig_input_void = @backingInt(orig_input_type) == void_id;
    const orig_output_void = @backingInt(orig_output_type) == void_id;

    const res = lower_rule.executeCanonical(temp, .{
        .source = prepared.source,
        .program = zx.columns.pointer(@FieldType(lower_rule.ValueInput, "program"), &raw_prog),
        .state_source_edges = state_source_edges,
        .use_state_names = prepared.bindings.use_state_names,
        .use_reducer_names = prepared.bindings.use_reducer_names,
        .use_memo_names = prepared.bindings.use_memo_names,
        .use_effect_names = prepared.bindings.use_effect_names,
        .use_emit_names = prepared.bindings.use_emit_names,
        .use_selector_names = prepared.bindings.use_selector_names,
        .use_dispatch_names = prepared.bindings.use_dispatch_names,
        .use_context_names = prepared.bindings.use_context_names,
        .use_ref_names = prepared.bindings.use_ref_names,
        .orig_input_void = orig_input_void,
        .orig_output_void = orig_output_void,
        .all_slices = all_slices,
        .all_reducers = all_reducers,
        .listened_events = listened_events,
        .state_imports = state_imports,
        .selector_imports = selector_imports,
        .action_imports = action_imports,
        .raw_context_imports = raw_context_imports,
        .raw_context_callees = raw_context_callees,
        .ref_imports = ref_imports,
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
        else => unreachable,
    };

    if (res.diagnostic) |issue| {
        const offset: usize = @intCast(issue.offset);
        const loc = zx.source.locate(prepared.source, offset);

        return state.reject(.{ .offset = offset, .line = loc.line, .column = loc.column }, issue.code, issue.message);
    }

    const used_context_reqs = try state.allocator.alloc(State.ContextReq, res.used_context_identities.len);

    for (res.used_context_identities, used_context_reqs) |ctx_id, *slot| {
        slot.* = resolveContextReq(prepared.bindings, ctx_id);
    }

    const path = prepared.signature.path;
    const helper_synths = try registerHelpers(temp, state, prepared.bindings.selector_imports, flat_reducers, res.helpers);
    const synths = try appendListenerSynths(temp, state, listened_events, res.used_listeners, helper_synths);
    var f_bindings = try filterAndAppendHookBindings(temp, prepared.bindings.functions, synths);
    const local_refs = try @import("local_refs.zig").compile(temp, state, path, prepared, res.local_refs, f_bindings);
    var filtered_prepared = prepared;

    if (used_context_reqs.len != 0) {
        const base_aliases = prepared.signature.type_imports;
        const extra_count: usize = (if (orig_input_void) @as(usize, 0) else 1) + used_context_reqs.len;
        const next_aliases = try temp.alloc(zx.ir.Export, base_aliases.len + extra_count);

        @memcpy(next_aliases[0..base_aliases.len], base_aliases);

        var a_pos = base_aliases.len;

        if (!orig_input_void) {
            next_aliases[a_pos] = .{ .name = "__ZxOrigInput", .type_id = orig_input_type };
            a_pos += 1;
        }

        for (used_context_reqs, 0..) |req, k| {
            next_aliases[a_pos] = .{ .name = try std.fmt.allocPrint(temp, "__ZxCtx{d}", .{k}), .type_id = req.value_type };
            a_pos += 1;
        }

        filtered_prepared.signature.type_imports = next_aliases;
    }

    const lowered_prog = res.lowered_program.?;
    const lowered_src = try joinSource(temp, prepared.source, res.lowered_atoms);
    const lowered_parsed = frontend.ModuleResult.fromProgram(temp, lowered_src, path, &lowered_prog);
    const partial_stores = try buildStoreBindings(temp, state, flat_slices, &.{}, res.used_slices, prepared.bindings.ref_imports, res.used_refs, local_refs, &.{});
    const local_res = try @import("local_states.zig").compile(temp, state, path, prepared, &lowered_parsed, lowered_src, filtered_prepared.signature.type_imports, f_bindings, partial_stores, res.local_states, res.local_probe_body);

    if (local_res.synths.len != 0) {
        f_bindings = try filterAndAppendHookBindings(temp, f_bindings, @ptrCast(local_res.synths));
    }

    const store_bindings = try buildStoreBindings(temp, state, flat_slices, local_res.objects, res.used_slices, prepared.bindings.ref_imports, res.used_refs, local_refs, res.used_listeners);

    if (res.apply_program != null) {
        const apply_synth = try compileApplyModule(temp, state, &scratch, path, filtered_prepared, flat_slices, local_res.objects, f_bindings, store_bindings, &lowered_parsed, lowered_src, orig_output_type, orig_output_void, res);

        f_bindings = try filterAndAppendHookBindings(temp, f_bindings, &.{apply_synth});
    }

    if (res.effects_program != null) {
        return @import("effect_hooks.zig").compileWithEffects(
            temp,
            state,
            cache,
            &scratch,
            index,
            path,
            prepared,
            filtered_prepared,
            flat_slices,
            flat_reducers,
            local_res.objects,
            local_refs,
            listened_events,
            f_bindings,
            store_bindings,
            &lowered_parsed,
            lowered_src,
            used_context_reqs,
            orig_input_type,
            orig_output_type,
            orig_output_void,
            res,
            destination,
        );
    }

    filtered_prepared.source, filtered_prepared.parsed, filtered_prepared.checked, filtered_prepared.bindings.functions = .{ lowered_src, &lowered_parsed, true, f_bindings };

    var outcome = try Zx.analyze(state, temp, temp, &scratch, true, filtered_prepared, store_bindings);

    if (outcome == .diagnostic) return reportDiag(state, prepared.source, outcome.diagnostic);

    if (res.apply_program != null) {
        const handles = try temp.dupe([]const u8, outcome.analyzed.result.value.ir.stores.handles);
        var slot: usize = 0;

        for (res.used_slices, 0..) |u, u_idx| if (u.has_read or u.has_write) {
            handles[slot] = try std.fmt.allocPrint(temp, "__zx_apply:{d}{d}", .{ @intFromBool(u.has_write), @intFromBool(res.apply_conflicts[u_idx]) });
            slot += 1;
        };

        outcome.analyzed.result.value.ir.stores.handles = handles;
    }

    if (used_context_reqs.len != 0 and index == state.graph.entry) {
        for (used_context_reqs) |req| {
            if (req.default_program == null) {
                return state.reject(.{ .offset = 0, .line = 1, .column = 1 }, "capability", try std.fmt.allocPrint(state.allocator, "Context '{s}' requires an enclosing <Provider context=\"...\" value={{...}} /> or a default value", .{req.identity}));
            }
        }

        if (res.used_listeners.len != 0 and hasWritableSlice(outcome.analyzed.result.value.ir.stores)) {
            var inner_loaded: frontend.project.artifact.source_link.Loaded = undefined;
            outcome.analyzed.result.value.ir.file_name = try std.fmt.allocPrint(state.allocator, "{s}::__zx_tx_inner", .{path});
            outcome.analyzed.signature.signature.exports = &.{};
            outcome.analyzed.signature.signature.constant_exports = &.{};

            try Zx.link(state, outcome.analyzed, .{ .value = inner_loaded.destination() });

            var tx_loaded: frontend.project.artifact.source_link.Loaded = undefined;

            try wrapTxIfNeededPub(temp, state, try std.fmt.allocPrint(state.allocator, "{s}::__zx_tx_wrap", .{path}), inner_loaded.function.?, inner_loaded.surface.input_type, inner_loaded.surface.output_type, &.{}, &.{}, .{ .value = tx_loaded.destination() });
            try compileEntryContextWrapperFn(temp, state, path, prepared, tx_loaded.function.?, tx_loaded.surface.input_type, state.functions.stores.items[@intCast(tx_loaded.function.?)], used_context_reqs, orig_input_type, destination);
        } else {
            try compileEntryContextWrapper(temp, state, path, prepared, outcome.analyzed, used_context_reqs, orig_input_type, destination);
        }

        Zx.releaseSyntax(state, cache, index);

        return;
    }

    if (res.used_listeners.len != 0 and hasWritableSlice(outcome.analyzed.result.value.ir.stores)) {
        var inner_loaded: frontend.project.artifact.source_link.Loaded = undefined;
        const exp_save = outcome.analyzed.signature.signature.exports;
        const cexp_save = outcome.analyzed.signature.signature.constant_exports;
        outcome.analyzed.result.value.ir.file_name = try std.fmt.allocPrint(state.allocator, "{s}::__zx_tx_inner", .{path});
        outcome.analyzed.signature.signature.exports = &.{};
        outcome.analyzed.signature.signature.constant_exports = &.{};

        try Zx.link(state, outcome.analyzed, .{ .value = inner_loaded.destination() });
        try wrapTxIfNeededPub(temp, state, path, inner_loaded.function.?, inner_loaded.surface.input_type, inner_loaded.surface.output_type, exp_save, cexp_save, destination);
    } else {
        try Zx.link(state, outcome.analyzed, destination);
    }

    if (used_context_reqs.len != 0) {
        if (destination.value.function.*) |fn_id| {
            try state.fn_contexts.put(state.allocator, fn_id, used_context_reqs);
            try state.fn_context_meta.put(state.allocator, fn_id, .{ .orig_input = orig_input_type, .wrap_kind = .struct_wrap });
        }
    }

    Zx.releaseSyntax(state, cache, index);
}

pub fn joinSourcePub(temp: std.mem.Allocator, base: []const u8, atoms: []const u8) ![]const u8 {
    return joinSource(temp, base, atoms);
}

pub fn registerHelpersPub(temp: std.mem.Allocator, state: *State, selector_imports: anytype, flat_reducers: []const *const AppState.SliceReducer, helpers: anytype) ![]const SynthImport {
    return registerHelpers(temp, state, selector_imports, flat_reducers, helpers);
}

pub fn buildStoreBindingsPub(temp: std.mem.Allocator, state: *const State, flat_slices: []const *const AppState.Slice, local_objects: []const @import("../../store.zig").Object, used_slices: anytype, ref_imports: []const Zx.RefImport, used_refs: []const u64, local_refs: []const AppState.StateRef, used_listeners: []const u64) ![]std.meta.Child(@FieldType(frontend.Context, "stores")) {
    return buildStoreBindings(temp, state, flat_slices, local_objects, used_slices, ref_imports, used_refs, local_refs, used_listeners);
}

pub fn hasWritableSlice(stores: zx.ir.StoreTable) bool {
    for (stores.paths, stores.writable) |p, w| {
        if (w and !std.mem.startsWith(u8, p, "$ref.") and !std.mem.startsWith(u8, p, "$lref.")) return true;
    }

    return false;
}

pub fn wrapTxIfNeededPub(
    temp: std.mem.Allocator,
    state: *State,
    file_name: []const u8,
    inner_fn_id: u32,
    input_type: zx.ir.TypeId,
    output_type: zx.ir.TypeId,
    exports: []const zx.ir.Export,
    constant_exports: []const zx.ir.Constant,
    destination: State.Finished.Destination,
) State.Error!void {
    const stores = state.functions.stores.items[@intCast(inner_fn_id)];

    const tx_slot: u32 = for (stores.paths, stores.writable, 0..) |p, w, idx| {
        if (w and !std.mem.startsWith(u8, p, "$ref.") and !std.mem.startsWith(u8, p, "$lref.")) break @intCast(idx);
    } else return;

    const alloc = state.allocator;
    const void_type = frontend.types.scalarId(.void);
    const tx_path = stores.paths[tx_slot];
    const tx_type = stores.types[tx_slot];
    const tx_begin_id = try appendTxMarkerFn(alloc, state, "__zx_tx_begin", tx_path, tx_type);
    const tx_commit_id = try appendTxMarkerFn(alloc, state, "__zx_tx_commit", tx_path, tx_type);
    const inner_slots = try temp.alloc(u32, stores.count());

    for (inner_slots, 0..) |*s, k| s.* = @intCast(k);

    const op_rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxListenerOp", "rx_listener_op");

    const req: op_rule.ValueInput = .{ .WrapTx = .{
        .input_type = @backingInt(input_type),
        .input_void = @backingInt(input_type) == @backingInt(void_type),
        .output_type = @backingInt(output_type),
        .output_void = @backingInt(output_type) == @backingInt(void_type),
        .tx_begin_fn_id = tx_begin_id,
        .inner_fn_id = inner_fn_id,
        .tx_commit_fn_id = tx_commit_id,
        .tx_slot = tx_slot,
        .inner_slots = inner_slots,
    } };

    const wrap_res = (op_rule.executeCanonical(temp, req) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
        else => unreachable,
    }).WrapTx;

    try @import("effect_hooks.zig").linkSyntheticProgramPub(temp, state, file_name, input_type, output_type, .orchestration, stores, exports, constant_exports, wrap_res, destination);
}

fn appendTxMarkerFn(alloc: std.mem.Allocator, state: *State, handle: []const u8, path: []const u8, type_id: u32) !u32 {
    const void_type = frontend.types.scalarId(.void);
    const fn_id = state.functions.count();
    var exprs: zx.ir.ExpressionStorage = .{};
    const unit_expr: zx.ir.ExprId = @fromBackingInt(try exprs.append(alloc, .{ .type_id = void_type, .span = .{ .start = 0, .end = 0 }, .value = .unit }));
    const symbols = try zx.ir.SymbolTable.fromValues(alloc, &.{.{ .name = "in", .type_id = void_type, .span = .{ .start = 0, .end = 0 }, .ownership = .copy }});

    try state.functions.append(alloc, .{
        .file_name = try std.fmt.allocPrint(alloc, "{s}_{d}", .{ handle, fn_id }),
        .input_type = void_type,
        .output_type = void_type,
        .output_ownership = .copy,
        .store_mode = .transaction,
        .symbols = symbols,
        .expressions = exprs.view(),
        .body = try zx.ir.ControlBody.fromValues(alloc, &.{.{ .result = unit_expr }}),
        .stores = .{
            .paths = try alloc.dupe([]const u8, &.{path}),
            .handles = try alloc.dupe([]const u8, &.{handle}),
            .types = try alloc.dupe(u32, &.{type_id}),
            .readable = try alloc.dupe(bool, &.{false}),
            .writable = try alloc.dupe(bool, &.{true}),
        },
    });

    return @intCast(fn_id);
}

pub fn appendListenerSynthsPub(
    temp: std.mem.Allocator,
    state: *const State,
    listened_events: []const ListenedEventMeta,
    used: []const u64,
    base: []const SynthImport,
) ![]const SynthImport {
    return appendListenerSynths(temp, state, listened_events, used, base);
}

fn appendListenerSynths(
    temp: std.mem.Allocator,
    state: *const State,
    listened_events: []const ListenedEventMeta,
    used: []const u64,
    base: []const SynthImport,
) ![]const SynthImport {
    if (used.len == 0) return base;

    var out: std.ArrayList(SynthImport) = .empty;
    var seen: std.AutoHashMapUnmanaged(u64, void) = .{};

    try out.appendSlice(temp, base);

    const void_type = frontend.types.scalarId(.void);

    for (used) |idx| {
        if (seen.contains(idx)) continue;
        try seen.put(temp, idx, {});

        const meta = listened_events[@intCast(idx)];
        const disp = state.listener_dispatchers.get(meta.key).?;

        try out.append(temp, .{ .alias = meta.alias, .id = disp.defer_fn_id, .input_type = disp.payload_type orelse void_type, .output_type = void_type });
    }

    return out.items;
}

fn joinSource(temp: std.mem.Allocator, base: []const u8, atoms: []const u8) ![]const u8 {
    return if (atoms.len == 0) base else std.mem.concat(temp, u8, &.{ base, atoms });
}

pub fn reportDiag(state: *State, orig_source: []const u8, issue: zx.Diagnostic) State.Error {
    var d = issue;

    if (d.span.start >= orig_source.len) d.span = .{ .start = 0, .end = 0 };

    return Zx.diagnostic(state, orig_source, d);
}

fn compileApplyModule(temp: std.mem.Allocator, state: *State, scratch: *zx.Arena, path: []const u8, prepared: Zx.Prepared, flat_slices: []const *const AppState.Slice, local_objects: []const @import("../../store.zig").Object, f_bindings: []const frontend.project.FunctionImport, store_bindings: @FieldType(frontend.Context, "stores"), lowered_parsed: *const frontend.ModuleResult, lowered_src: []const u8, orig_output_type: zx.ir.TypeId, orig_output_void: bool, res: anytype) State.Error!SynthImport {
    const txn_type = if (res.apply_has_txn) try resolveTxnType(temp, state, prepared, f_bindings, store_bindings, lowered_parsed, lowered_src, orig_output_type, orig_output_void, res.effects_has_env, res.apply_probe_body.?) else null;
    const base_n = prepared.signature.type_imports.len;
    const aliases = try temp.alloc(zx.ir.Export, base_n + res.apply_written_slices.len + @intFromBool(txn_type != null));

    @memcpy(aliases[0..base_n], prepared.signature.type_imports);

    for (res.apply_written_slices, 0..) |w_idx, k| {
        const s_idx: usize = @intCast(res.used_slices[@intCast(w_idx)].slice_index);
        const st_tid = if (s_idx < flat_slices.len) flat_slices[s_idx].state_type else local_objects[s_idx - flat_slices.len].initial.output_type;
        aliases[base_n + k] = .{ .name = try std.fmt.allocPrint(temp, "__ZxApplySlice{d}", .{k}), .type_id = st_tid };
    }

    if (txn_type) |tt| aliases[aliases.len - 1] = .{ .name = "__ZxApplyTxn", .type_id = tt };

    const apply_bindings = try temp.alloc(frontend.project.FunctionImport, f_bindings.len);
    var n: usize = 0;

    for (f_bindings) |b| if (!std.mem.startsWith(u8, b.name, "__zx_") or containsStr(res.apply_helper_aliases, b.name)) {
        apply_bindings[n], n = .{ b, n + 1 };
    };

    const apply_src = try joinSource(temp, prepared.source, res.apply_atoms);
    const apply_path = try std.fmt.allocPrint(state.allocator, "{s}::__zx_apply", .{path});
    const parsed = frontend.ModuleResult.fromProgram(temp, apply_src, apply_path, &res.apply_program.?);
    var prep = prepared;
    prep.source, prep.parsed, prep.checked = .{ apply_src, &parsed, true };
    prep.signature.type_imports, prep.signature.constant_imports = .{ aliases, &.{} };
    prep.signature.signature.exports, prep.signature.signature.constant_exports = .{ &.{}, &.{} };
    prep.bindings.functions, prep.bindings.published, prep.bindings.generator_imports = .{ apply_bindings[0..n], &.{}, &.{} };

    const outcome = try Zx.analyze(state, temp, temp, scratch, true, prep, &.{});

    if (outcome == .diagnostic) return reportDiag(state, prepared.source, outcome.diagnostic);

    var loaded: frontend.project.artifact.source_link.Loaded = undefined;

    try Zx.link(state, outcome.analyzed, .{ .value = loaded.destination() });

    return .{ .alias = "__zx_apply_fn", .id = @fromBackingInt(loaded.function.?), .input_type = loaded.surface.input_type, .output_type = loaded.surface.output_type };
}

fn containsStr(list: []const []const u8, target: []const u8) bool {
    for (list) |item| if (std.mem.eql(u8, item, target)) return true;

    return false;
}

fn resolveTxnType(temp: std.mem.Allocator, state: *State, prepared: Zx.Prepared, f_bindings: []const frontend.project.FunctionImport, store_bindings: @FieldType(frontend.Context, "stores"), lowered_parsed: *const frontend.ModuleResult, lowered_src: []const u8, orig_output_type: zx.ir.TypeId, orig_output_void: bool, effects_has_env: bool, probe_body: u64) State.Error!zx.ir.TypeId {
    var probe_parsed = lowered_parsed.*;
    probe_parsed.indexed.output.body = probe_body;
    const orig_imps = probe_parsed.indexed.output.imports;
    const kept_imps = try temp.alloc(@TypeOf(orig_imps[0]), orig_imps.len);
    var i_n: usize = 0;

    for (orig_imps) |imp| {
        const drop_tail = if (imp.count == 1) blk: {
            const sp = probe_parsed.indexed.output.import_names[imp.first];

            break :blk std.mem.eql(u8, lowered_src[@intCast(sp.start)..@intCast(sp.end)], "__zx_apply_fn");
        } else false;

        const eff_alias = effects_has_env and imp.kind == .TypeOnly and imp.count > 0 and blk: {
            const sp = probe_parsed.indexed.output.import_names[imp.first];

            break :blk std.mem.startsWith(u8, lowered_src[@intCast(sp.start)..@intCast(sp.end)], "__ZxEff");
        };

        if (eff_alias) {
            if (!orig_output_void) {
                var patched_imp = imp;

                patched_imp.count = 1;
                kept_imps[i_n], i_n = .{ patched_imp, i_n + 1 };
            }
        } else if (!drop_tail) {
            kept_imps[i_n], i_n = .{ imp, i_n + 1 };
        }
    }

    probe_parsed.indexed.output.imports = kept_imps[0..i_n];

    var aliases = prepared.signature.type_imports;

    if (effects_has_env) {
        const repl_name = if (orig_output_void) "void" else "__ZxEffOut";
        const orig_nodes = probe_parsed.indexed.output.types.nodes;
        const patched_nodes = try temp.dupe(@TypeOf(orig_nodes[0]), orig_nodes);
        const probe_src = try std.mem.concat(temp, u8, &.{ lowered_src, repl_name });

        for (probe_parsed.indexed.output.declarations) |d| {
            if (!d.enumeration and std.mem.eql(u8, lowered_src[@intCast(d.name.start)..@intCast(d.name.end)], "Output")) {
                patched_nodes[@intCast(d.value)] = .{
                    .kind = .Named,
                    .name = .{ .start = @intCast(lowered_src.len), .end = @intCast(lowered_src.len + repl_name.len) },
                    .child = 0,
                    .head = 0,
                    .count = 0,
                };
            }
        }

        probe_parsed.indexed.source = probe_src;
        probe_parsed.indexed.output.types.nodes = patched_nodes;

        if (!orig_output_void) {
            const next_aliases = try temp.alloc(zx.ir.Export, aliases.len + 1);

            @memcpy(next_aliases[0..aliases.len], aliases);

            next_aliases[aliases.len] = .{ .name = "__ZxEffOut", .type_id = orig_output_type };
            aliases = next_aliases;
        }
    }

    const p = try frontend.analyzeResolvedIn(temp, &probe_parsed, .{ .types = state.types.items.view(), .nominal_types = state.types.origins.items.view(), .native_modules = state.native_modules.view(), .stores = store_bindings, .base_index = &state.types.base_index }, .{ .aliases = aliases, .constant_imports = prepared.signature.constant_imports, .imports = f_bindings, .functions = state.functions.view(), .verified_functions = state.verifiedFunctions(), .store_initializers = state.initializers.items, .generator_modules = if (prepared.bindings.generator_imports.len != 0) state.generator_modules.items else &.{}, .generator_imports = prepared.bindings.generator_imports });

    if (p.value == .diagnostic) return reportDiag(state, prepared.source, p.value.diagnostic);

    const map = state.types.appendAnalyzed(temp, temp, p.value.ir.types, p.nominal_types, state.types.items.count()) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else state.fail(.{ .offset = 0, .line = 1, .column = 1 }, "failed to merge apply txn type");

    for (p.value.ir.symbols.names, 0..) |nm, si| if (std.mem.eql(u8, nm, "__zx_txn")) return map[p.value.ir.symbols.types[si]];

    unreachable;
}

fn findSliceIndex(flat_slices: []const *const AppState.Slice, target: *const AppState.Slice) usize {
    for (flat_slices, 0..) |sl, idx| if (sl == target or std.mem.eql(u8, sl.identity, target.identity)) return idx;

    unreachable;
}

fn registerHelpers(temp: std.mem.Allocator, state: *State, selector_imports: anytype, flat_reducers: []const *const AppState.SliceReducer, helpers: anytype) ![]const SynthImport {
    const out = try temp.alloc(SynthImport, helpers.len);

    for (helpers, out) |h, *slot| {
        const prog, const name_prefix = if (h.is_selector) blk: {
            const sel = selector_imports[@intCast(h.target_index)].selector;

            break :blk .{ sel.program, sel.name };
        } else blk: {
            const red = flat_reducers[@intCast(h.target_index)];

            break :blk .{ red.program, red.name };
        };

        const fn_slot = state.functions.count();
        var func = frontend.functionFromProgram(prog);

        func.file_name = try std.fmt.allocPrint(state.allocator, "{s}::{d}", .{ name_prefix, fn_slot });

        try state.functions.append(state.allocator, func);

        slot.* = .{ .alias = h.alias, .id = @fromBackingInt(@as(u32, @intCast(fn_slot))), .input_type = prog.input_type, .output_type = prog.output_type };
    }

    return out;
}

fn buildStoreBindings(temp: std.mem.Allocator, state: *const State, flat_slices: []const *const AppState.Slice, local_objects: []const @import("../../store.zig").Object, used_slices: anytype, ref_imports: []const Zx.RefImport, used_refs: []const u64, local_refs: []const AppState.StateRef, used_listeners: []const u64) ![]std.meta.Child(@FieldType(frontend.Context, "stores")) {
    const StoreBind = std.meta.Child(@FieldType(frontend.Context, "stores"));
    var bindings: std.ArrayList(StoreBind) = .empty;

    for (used_slices, 0..) |u, u_idx| {
        if (!u.has_read and !u.has_write) continue;

        const idx: usize = @intCast(u.slice_index);

        if (idx >= flat_slices.len and idx - flat_slices.len >= local_objects.len) continue;

        const id_str, const type_id = if (idx < flat_slices.len)
            .{ flat_slices[idx].identity, flat_slices[idx].state_type }

        else blk: {
            const obj = local_objects[idx - flat_slices.len];

            break :blk .{ obj.identity, obj.initial.output_type };
        };

        try bindings.append(temp, .{ .handle = try std.fmt.allocPrint(temp, "$__state_{d}", .{u_idx}), .path = id_str, .type_id = type_id, .readable = u.has_read, .writable = u.has_write });
    }

    for (used_refs, 0..) |ref_idx, r_slot| {
        const rf = ref_imports[@intCast(ref_idx)].ref;

        try bindings.append(temp, .{ .handle = try std.fmt.allocPrint(temp, "$__ref_{d}", .{r_slot}), .path = rf.identity, .type_id = rf.value_type.?, .readable = true, .writable = !rf.sync });
    }

    for (local_refs, 0..) |lr, l_slot| {
        try bindings.append(temp, .{ .handle = try std.fmt.allocPrint(temp, "$__lref_{d}", .{l_slot}), .path = lr.identity, .type_id = lr.value_type.?, .readable = true, .writable = true });
    }

    var extra_idx: usize = 0;

    for (used_listeners) |li| {
        const key = state.listener_keys.items[@intCast(li)];
        const disp = state.listener_dispatchers.get(key).?;

        for (disp.stores.paths, disp.stores.types, disp.stores.readable, disp.stores.writable) |p, t, r, w| {
            if (for (bindings.items) |*existing| {
                if (std.mem.eql(u8, existing.path, p)) break existing;
            } else null) |existing| {
                existing.readable = existing.readable or r;
                existing.writable = existing.writable or w;
            } else {
                try bindings.append(temp, .{ .handle = try std.fmt.allocPrint(temp, "$__zx_listener_slot_{d}", .{extra_idx}), .path = p, .type_id = @fromBackingInt(t), .readable = r, .writable = w });

                extra_idx += 1;
            }
        }
    }

    return bindings.items;
}

fn filterAndAppendHookBindings(alloc: std.mem.Allocator, bindings: []const frontend.project.FunctionImport, synths: []const SynthImport) ![]const frontend.project.FunctionImport {
    var keep: usize = 0;

    for (bindings) |b| if (!isDroppedStateHookIntrinsic(b.intrinsic)) {
        keep += 1;
    };

    if (keep == bindings.len and synths.len == 0) return bindings;

    const out = try alloc.alloc(frontend.project.FunctionImport, keep + synths.len);
    var pos: usize = 0;

    for (bindings) |b| if (!isDroppedStateHookIntrinsic(b.intrinsic)) {
        out[pos], pos = .{ b, pos + 1 };
    };

    for (synths) |s| {
        out[pos] = .{ .name = s.alias, .namespace = null, .id = s.id, .input_type = s.input_type, .output_type = s.output_type, .intrinsic = null };
        pos += 1;
    }

    return out;
}

fn resolveContextReq(bindings: Zx.Imports, identity: []const u8) State.ContextReq {
    for (bindings.context_imports) |imp| {
        if (std.mem.eql(u8, imp.context.identity, identity)) return .{ .identity = imp.context.identity, .value_type = imp.context.value_type, .default_program = imp.context.default_program };
    }

    for (bindings.context_callees) |callee| {
        for (callee.contexts) |req| if (std.mem.eql(u8, req.identity, identity)) return req;
    }

    unreachable;
}

fn compileEntryContextWrapper(
    temp: std.mem.Allocator,
    state: *State,
    path: []const u8,
    prepared: Zx.Prepared,
    inner_analyzed: Zx.Analyzed,
    reqs: []const State.ContextReq,
    orig_input_type: zx.ir.TypeId,
    destination: State.Finished.Destination,
) State.Error!void {
    var inner_loaded: frontend.project.artifact.source_link.Loaded = undefined;

    try Zx.link(state, inner_analyzed, .{ .value = inner_loaded.destination() });

    return compileEntryContextWrapperFn(
        temp,
        state,
        path,
        prepared,
        inner_loaded.function.?,
        inner_loaded.surface.input_type,
        state.functions.stores.items[@intCast(inner_loaded.function.?)],
        reqs,
        orig_input_type,
        destination,
    );
}

pub fn compileEntryContextWrapperFn(
    temp: std.mem.Allocator,
    state: *State,
    path: []const u8,
    prepared: Zx.Prepared,
    inner_fn_id: u32,
    inner_input_type: zx.ir.TypeId,
    stores: zx.ir.StoreTable,
    reqs: []const State.ContextReq,
    orig_input_type: zx.ir.TypeId,
    destination: State.Finished.Destination,
) State.Error!void {
    const orig_output_type = prepared.signature.signature.ports.output_type;
    const void_id = @backingInt(frontend.types.scalarId(.void));
    const def_fn_ids, const def_types = .{ try temp.alloc(u32, reqs.len), try temp.alloc(u32, reqs.len) };

    for (reqs, def_fn_ids, def_types) |req, *fid, *tid| {
        fid.* = @backingInt(try state.ensureContextDefaultFn(req));
        tid.* = @backingInt(req.value_type);
    }

    const rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxBuildEntryWrapperIr", "rx_build_entry_wrapper_ir");

    const res = rule.executeCanonical(temp, .{
        .orig_input_type = @backingInt(orig_input_type),
        .orig_output_type = @backingInt(orig_output_type),
        .orig_input_void = @backingInt(orig_input_type) == void_id,
        .orig_output_void = @backingInt(orig_output_type) == void_id,
        .inner_fn_id = inner_fn_id,
        .inner_input_type = @backingInt(inner_input_type),
        .inner_input_field_names = state.types.items.view().get(inner_input_type).object.names,
        .inner_store_count = @intCast(stores.count()),
        .def_fn_ids = def_fn_ids,
        .def_types = def_types,
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
        else => unreachable,
    };

    const ctrl_ptr = try temp.create(zx.ir.ControlTable);

    ctrl_ptr.* = zx.columns.view(zx.ir.ControlTable, res.control);

    var prog: zx.ir.Program = .{
        .file_name = try std.fmt.allocPrint(state.allocator, "{s}::__zx_ctx_entry", .{path}),
        .types = state.types.items.view(),
        .functions = state.functions.view(),
        .native_modules = state.native_modules.view(),
        .stores = stores,
        .exports = prepared.signature.signature.exports,
        .constant_exports = prepared.signature.signature.constant_exports,
        .input_type = orig_input_type,
        .output_type = orig_output_type,
        .symbols = zx.columns.view(zx.ir.SymbolTable, res.symbols),
        .expressions = zx.columns.view(zx.ir.ExpressionTable, res.expressions),
        .body = .{ .control = ctrl_ptr, .root = @fromBackingInt(res.root) },
    };

    var reporter: zx.Reporter = .{};

    prog.output_ownership = frontend.analyzeOwnership(temp, prog, &reporter) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else state.reject(.{ .offset = 0, .line = 1, .column = 1 }, "ownership", reporter.diagnostic.?.message);

    try @import("../mixed.zig").Body.link(state, &.{ .program = prog, .nominal_types = state.types.origins.items.view(), .owned_declarations = true }, .{ .functions = state.functions.count(), .types = state.types.items.count() }, null, destination);
}

fn isDroppedStateHookIntrinsic(intrinsic: anytype) bool {
    const tag = intrinsic orelse return false;

    return tag == .useState or tag == .useReducer or tag == .useMemo or tag == .useEffect or tag == .useEmit or tag == .useSelector or tag == .useDispatch or tag == .useContext or tag == .useRef;
}
