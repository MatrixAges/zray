const std = @import("std");
const frontend = @import("frontend");
const zx = @import("zx");
const State = @import("state.zig");
const Zx = @import("zx.zig");
const AppState = @import("../../app_state.zig");
const StateHooks = @import("state_hooks.zig");
const EffectHooks = @import("effect_hooks.zig");
const RefInit = @import("../../store/compile_ref_init.zig");
const op_rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxListenerOp", "rx_listener_op");
pub const op_input = op_rule.ValueInput;
pub const op_output = op_rule.ValueOutput;

const scan_rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxScanAppStateImports", "rx_scan_app_state_imports");
const MixBatch = Zx.MixBatch;
const Preparation = @import("ahead.zig").Preparation;
const AstProgram = @FieldType(@FieldType(op_rule.ValueOutput, "BuildAst"), "program");

const ListenerInfo = struct {
    owner_row: usize,
    lst: *const AppState.StateListener,
    payload_type: ?zx.ir.TypeId,
    takes_payload: bool,
    full_source: []const u8,
    program: AstProgram,
    bindings: Zx.Imports,
    extra_aliases: []const zx.ir.Export,
    outbound: []const []const u8,
};

const CompiledCallee = struct {
    fn_id: u32,
    takes_payload: bool,
    stores: zx.ir.StoreTable,
};

const DispatchGroup = struct {
    key: []const u8,
    event_name: ?[]const u8,
    payload_type: ?zx.ir.TypeId,
    callees: []CompiledCallee,
    remaining: usize,
};

pub fn ensureCompiled(state: *State, cache: *frontend.project.ParseCache, sources: []const frontend.project.Source) State.Error!void {
    if (state.listeners_ready) return;

    state.listeners_ready = true;

    var total: usize = 0;

    for (state.definitions) |def| total += def.listeners.len;
    if (total == 0) return;

    const alloc = state.allocator;
    var arena = std.heap.ArenaAllocator.init(state.scratch.child_allocator);

    defer arena.deinit();

    const temp = arena.allocator();
    const infos = try temp.alloc(ListenerInfo, total);
    const trigger_keys = try temp.alloc([]const u8, total);
    const event_names = try temp.alloc(?[]const u8, total);
    const payload_types = try temp.alloc(?u32, total);
    var pos: usize = 0;

    for (state.definitions, 0..) |def, def_idx| {
        const owner_row = state.graph.sources.rx_end + def_idx;

        for (def.listeners) |*lst| {
            const scanned = scan_rule.executeCanonical(temp, lst.source) catch |err| return Preparation.mapFacadeError(err);
            const target = try resolveTarget(state, temp, def_idx, lst, &scanned);
            const built = try parseAndBuildListenerAst(state, temp, lst, target.payload_type, &scanned);
            const bindings = try collectListenerImports(state, cache, sources, temp, def_idx, owner_row, lst, &scanned);
            const outbound = try scanTriggers(temp, lst, &built.program, bindings, built.state_identities);
            trigger_keys[pos] = target.trigger_key;
            event_names[pos] = target.event_name;
            payload_types[pos] = if (target.payload_type) |pt| @backingInt(pt) else null;

            infos[pos] = .{
                .owner_row = owner_row,
                .lst = lst,
                .payload_type = null,
                .takes_payload = target.payload_type != null and lst.param_name != null,
                .full_source = built.full_source,
                .program = built.program,
                .bindings = bindings,
                .extra_aliases = built.extra_aliases,
                .outbound = outbound,
            };

            pos += 1;
        }
    }

    const plan = (try execOp(temp, "PlanGroups", .{
        .trigger_keys = trigger_keys,
        .event_names = event_names,
        .payload_types = payload_types,
    })).PlanGroups;

    if (!plan.ok) {
        const bad = infos[@intCast(plan.conflict_listener)];

        return state.reject(bad.lst.location, "contract", "conflicting payload types on listeners for the same target");
    }

    const groups = try temp.alloc(DispatchGroup, plan.groups.len);

    for (groups, plan.groups) |*grp, group| {
        grp.* = .{
            .key = group.key,
            .event_name = group.event_name,
            .payload_type = if (group.payload_type) |pt| @fromBackingInt(pt) else null,
            .callees = try temp.alloc(CompiledCallee, @intCast(group.member_count)),
            .remaining = @intCast(group.member_count),
        };
    }

    for (infos, plan.resolved_payload_types) |*info, payload| {
        info.payload_type = if (payload) |pt| @fromBackingInt(pt) else null;
    }

    const cycle_res = try checkCycles(temp, infos, trigger_keys);

    if (!cycle_res.ok) {
        const bad = infos[@intCast(cycle_res.cycle_listener)];

        return state.reject(bad.lst.location, "cycle", try std.fmt.allocPrint(alloc, "listener cycle detected: {s}", .{cycle_res.cycle_desc}));
    }

    var has_app_store = state.local_refs.items.len > 0 or state.local_states.items.len > 0;
    var first_store_path: ?[]const u8 = null;
    var first_store_type: zx.ir.TypeId = frontend.types.scalarId(.void);

    for (state.definitions) |def| {
        if (def.slices.len > 0 or def.refs.len > 0) has_app_store = true;

        if (first_store_path == null and def.slices.len > 0) {
            first_store_path = def.slices[0].identity;
            first_store_type = def.slices[0].state_type;
        } else if (first_store_path == null and def.refs.len > 0) {
            first_store_path = def.refs[0].identity;
            first_store_type = def.refs[0].value_type orelse frontend.types.scalarId(.void);
        }
    }

    for (cycle_res.order) |raw_idx| {
        const idx: usize = @intCast(raw_idx);
        const grp = &groups[@intCast(plan.listener_group[idx])];

        grp.callees[@intCast(plan.listener_slot[idx])] = try compileOneListener(state, cache, temp, &infos[idx]);

        grp.remaining -= 1;

        if (grp.remaining == 0) try finalizeGroup(state, temp, grp, has_app_store, first_store_path, first_store_type);
    }
}

const ResolvedTarget = struct {
    trigger_key: []const u8,
    event_name: ?[]const u8,
    payload_type: ?zx.ir.TypeId,
};

fn resolveTarget(state: *State, temp: std.mem.Allocator, def_idx: usize, lst: *const AppState.StateListener, scanned: *const scan_rule.ValueOutput) State.Error!ResolvedTarget {
    const Input = @FieldType(op_rule.ValueInput, "ResolveTarget");

    var req: Input = .{
        .kind = switch (lst.target_kind) {
            .slice_action => .SliceAction,
            .action_ref => .ActionRef,
            .event_name => .EventName,
        },
        .void_type = @backingInt(frontend.types.scalarId(.void)),
        .explicit_payload = if (lst.payload_type) |pt| @backingInt(pt) else null,
        .has_param = lst.param_name != null,
        .target_root = lst.target_root,
        .target_member = lst.target_member,
        .target_import_export = lst.target_import_export,
        .has_import_source = lst.target_import_source != null,
        .target_import_is_default = lst.target_import_is_default,
        .default_slice = false,
        .slices = &.{},
        .reducers = &.{},
        .actions = &.{},
    };

    if (lst.target_kind != .event_name) {
        const def = try resolveTargetDef(state, temp, def_idx, lst, scanned);
        const slices = try temp.alloc(std.meta.Child(@FieldType(Input, "slices")), def.slices.len);
        const actions = try temp.alloc(std.meta.Child(@FieldType(Input, "actions")), def.actions.len);
        var count: usize = 0;

        for (def.slices) |sl| count += sl.reducers.len;

        const reducers = try temp.alloc(std.meta.Child(@FieldType(Input, "reducers")), count);
        var first: usize = 0;

        for (slices, def.slices) |*row, sl| {
            row.* = .{
                .name = sl.name,
                .export_name = sl.export_name,
                .identity = sl.identity,
                .first_reducer = first,
                .reducer_count = sl.reducers.len,
            };

            for (sl.reducers, reducers[first..][0..sl.reducers.len]) |r, *reducer| {
                reducer.* = .{
                    .name = r.name,
                    .is_extra = r.is_extra,
                    .payload_type = if (r.payload_type) |pt| @backingInt(pt) else null,
                };
            }

            first += sl.reducers.len;
        }

        for (actions, def.actions) |*row, a| {
            row.* = .{
                .name = a.name,
                .action_type = a.action_type,
                .payload_type = if (a.payload_type) |pt| @backingInt(pt) else null,
            };
        }

        req.default_slice = def.default_slice;
        req.slices = slices;
        req.reducers = reducers;
        req.actions = actions;
    }

    const res = (try execOp(temp, "ResolveTarget", req)).ResolveTarget;

    if (!res.ok) return state.reject(lst.location, try state.allocator.dupe(u8, res.error_code), res.error_message);

    return .{
        .trigger_key = try temp.dupe(u8, res.trigger_key),
        .event_name = if (res.event_name) |en| try temp.dupe(u8, en) else null,
        .payload_type = if (res.payload_type) |pt| @fromBackingInt(pt) else null,
    };
}

fn packEdges(temp: std.mem.Allocator, edges: anytype) !struct { offsets: []u64, native_names: [][]const u8, sources: []?u64 } {
    const offsets, const native_names, const sources = .{ try temp.alloc(u64, edges.len), try temp.alloc([]const u8, edges.len), try temp.alloc(?u64, edges.len) };

    for (edges, offsets, native_names, sources) |e, *off, *nm, *src| {
        off.*, nm.*, src.* = .{ e.location.offset, if (e.target == .native) e.target.native else "", if (e.target == .source) e.target.source else null };
    }

    return .{ .offsets = offsets, .native_names = native_names, .sources = sources };
}

fn resolveTargetDef(state: *State, temp: std.mem.Allocator, def_idx: usize, lst: *const AppState.StateListener, scanned: *const scan_rule.ValueOutput) State.Error!*const @import("../../store.zig").Definition {
    const imp_src = lst.target_import_source orelse return &state.definitions[def_idx];
    const pe = try packEdges(temp, state.graph.modules.items(.dependencies)[state.graph.sources.rx_end + def_idx]);

    const found = (try execOp(temp, "ResolveTargetDef", .{
        .target_import_source = imp_src,
        .source = lst.source,
        .imports = scanned.imports,
        .edge_offsets = pe.offsets,
        .edge_sources = pe.sources,
        .rx_end = state.graph.sources.rx_end,
        .def_count = state.definitions.len,
    })).ResolveTargetDef;

    if (found) |target_idx| return &state.definitions[@intCast(target_idx)];

    return state.reject(lst.location, "name", "could not resolve imported state target for createListener");
}

const BuiltAstResult = struct {
    full_source: []const u8,
    program: AstProgram,
    extra_aliases: []const zx.ir.Export,
    state_identities: []const []const u8,
};

fn parseAndBuildListenerAst(state: *State, temp: std.mem.Allocator, lst: *const AppState.StateListener, payload_type: ?zx.ir.TypeId, scanned: *const scan_rule.ValueOutput) State.Error!BuiltAstResult {
    var parsed = if (lst.is_block)
        try frontend.parseStateBlockInput(temp, lst.body_source, lst.identity)
    else
        try frontend.parseExpressionInput(temp, lst.body_source, lst.identity);

    defer parsed.deinit();

    if (parsed.diagnostic()) |diag| {
        var adjusted = diag;
        adjusted.span.start += lst.body_start;
        adjusted.span.end += lst.body_start;

        return Zx.diagnostic(state, lst.source, adjusted);
    }

    const idx_out = parsed.indexed.output;
    const has_payload = payload_type != null and lst.param_name != null;
    const local_aliases = lst.aliases[lst.imported_alias_count..];
    const extra_alias_names = try temp.alloc([]const u8, local_aliases.len);

    for (local_aliases, extra_alias_names) |al, *dst| dst.* = al.name;

    const ast_res = (try execOp(temp, "BuildAst", .{
        .body_start = @intCast(lst.body_start),
        .source_len = @intCast(lst.source.len),
        .expressions = idx_out.expressions,
        .blocks = idx_out.blocks,
        .types = idx_out.types,
        .root = if (lst.is_block) idx_out.expressions.nodes[@intCast(idx_out.result)].first else idx_out.result,
        .is_block = lst.is_block,
        .imports = scanned.imports,
        .import_names = scanned.names,
        .import_sources = scanned.sources,
        .extra_aliases = extra_alias_names,
        .param_name = if (has_payload and !std.mem.eql(u8, lst.param_name.?, "in")) lst.param_name else null,
        .has_payload = has_payload,
    })).BuildAst;

    const full_source = if (ast_res.atoms.len == 0) lst.source else try std.mem.concat(temp, u8, &.{ lst.source, ast_res.atoms });
    var extra_aliases = lst.aliases;

    if (has_payload) {
        const next = try temp.alloc(zx.ir.Export, lst.aliases.len + 1);

        @memcpy(next[0..lst.aliases.len], lst.aliases);

        next[lst.aliases.len] = .{ .name = "__ZxLstIn", .type_id = payload_type.? };
        extra_aliases = next;
    }

    var slice_count: usize = 0;

    for (state.definitions) |def| slice_count += def.slices.len;

    const state_identities = try temp.alloc([]const u8, slice_count);
    var s_pos: usize = 0;

    for (state.definitions) |def| {
        for (def.slices) |sl| {
            state_identities[s_pos] = sl.identity;
            s_pos += 1;
        }
    }

    return .{
        .full_source = full_source,
        .program = ast_res.program,
        .extra_aliases = extra_aliases,
        .state_identities = state_identities,
    };
}

fn collectListenerImports(
    state: *State,
    cache: *frontend.project.ParseCache,
    sources: []const frontend.project.Source,
    temp: std.mem.Allocator,
    def_idx: usize,
    owner_row: usize,
    lst: *const AppState.StateListener,
    scanned: *const scan_rule.ValueOutput,
) State.Error!Zx.Imports {
    const edges = state.graph.modules.items(.dependencies)[owner_row];
    var funcs: std.ArrayList(frontend.project.FunctionImport) = .empty;
    _ = try RefInit.collectImports(temp, lst.source, edges, state.native_modules.view(), state.functions.view(), .{}, &.{}, &funcs);

    const pe = try packEdges(temp, edges);
    const DefSpec = std.meta.Elem(@FieldType(@FieldType(op_rule.ValueInput, "PlanListenerImports"), "defs"));

    const plan = (try execOp(temp, "PlanListenerImports", .{
        .source = lst.source,
        .imports = scanned.imports,
        .names = scanned.names,
        .sources = scanned.sources,
        .edge_offsets = pe.offsets,
        .edge_native_names = pe.native_names,
        .edge_sources = pe.sources,
        .rx_end = state.graph.sources.rx_end,
        .zx_count = state.graph.sources.zx_count,
        .def_idx = def_idx,
        .defs = try Zx.packStateDefs(temp, state.definitions, DefSpec),
    })).PlanListenerImports;

    if (!plan.ok) {
        const offset: usize = @intCast(plan.error_offset);
        const loc = zx.source.locate(lst.source, offset);

        return state.reject(.{ .offset = offset, .line = loc.line, .column = loc.column }, try state.allocator.dupe(u8, plan.error_code), try state.allocator.dupe(u8, plan.error_message));
    }

    const Intr = @typeInfo(@FieldType(frontend.project.FunctionImport, "intrinsic")).optional.child;
    const hook_tags = [9]Intr{ .useState, .useReducer, .useMemo, .useEffect, .useEmit, .useSelector, .useDispatch, .useContext, .useRef };

    for (plan.hook_funcs) |hf| try funcs.append(temp, .{ .name = hf.name, .intrinsic = hook_tags[hf.hook_slot] });
    for (plan.zx_dep_indices) |dep_idx| try ensureZxDepCompiled(state, cache, sources, @intCast(dep_idx));

    if (plan.mix_entries.len != 0) {
        const MixImport = std.meta.Elem(@FieldType(MixBatch.Declarations, "imports"));
        const MixSpan = std.meta.Elem(@FieldType(MixBatch.Declarations, "names"));
        const entries = try temp.alloc(MixBatch.EntryPtr, plan.mix_entries.len);
        const mix_imports = try temp.alloc(MixImport, plan.mix_entries.len);
        const slots = try temp.alloc(MixBatch.Slot, plan.mix_entries.len);

        for (plan.mix_entries, slots, entries, mix_imports, 0..) |me, *slot, *entry_dst, *imp_dst, row| {
            const imp = scanned.imports[@intCast(me.imp_index)];
            const edge = edges[@intCast(me.edge_index)];

            const function, const types, const constants, const members = switch (edge.target) {
                .source => |src| blk: {
                    const loaded = state.finished.get(src) orelse return state.reject(edge.locate(lst.source), "contract", "imported module cannot be resolved inside createListener");

                    break :blk .{ state.finished.function(src), loaded.exports, loaded.constant_exports, loaded.members };
                },
                .compiled => |target_lib| blk: {
                    const loaded = try state.loadLibrary(target_lib, edge.location, lst.source);

                    break :blk .{ loaded.function, loaded.types, loaded.constants, loaded.members };
                },
                .native => unreachable,
            };

            imp_dst.* = .{
                .kind = @fromBackingInt(@intCast(@backingInt(imp.kind))),
                .exported = imp.exported,
                .wildcard = imp.wildcard,
                .span = .{ .start = imp.span.start, .end = imp.span.end },
                .path = .{ .start = imp.path.start, .end = imp.path.end },
                .first = imp.first,
                .count = imp.count,
            };

            entry_dst.* = slot.populate(row, edge.target == .source, function, types, constants, members);
        }

        const mix_names = try temp.alloc(MixSpan, scanned.names.len);
        const mix_originals = try temp.alloc(MixSpan, scanned.sources.len);

        for (scanned.names, mix_names) |sp, *dst| dst.* = .{ .start = sp.start, .end = sp.end };
        for (scanned.sources, mix_originals) |sp, *dst| dst.* = .{ .start = sp.start, .end = sp.end };

        const outcome = try MixBatch.execute(temp, state, mix_imports.len, entries, .{
            .source = lst.source,
            .imports = mix_imports,
            .names = mix_names,
            .originals = mix_originals,
        }, null);

        if (outcome.message) |message| return state.reject(lst.location, "contract", try state.allocator.dupe(u8, message));

        for (outcome.functions) |row| {
            var b = try zx.columns.bridge(std.meta.Child(@FieldType(frontend.ResolvedImports, "imports")), temp, row);

            b.name = try temp.dupe(u8, row.name);

            try funcs.append(temp, b);
        }
    }

    var out: Zx.Imports = .{
        .functions = funcs.items,
        .published = &.{},
        .state_imports = try mapDefMatches(temp, state.definitions, lst, plan.state_matches, Zx.StateImport, .slice),
        .selector_imports = try mapDefMatches(temp, state.definitions, lst, plan.selector_matches, Zx.SelectorImport, .selector),
        .action_imports = try mapDefMatches(temp, state.definitions, lst, plan.action_matches, Zx.ActionImport, .action),
        .context_imports = try mapDefMatches(temp, state.definitions, lst, plan.context_matches, Zx.ContextImport, .context),
        .ref_imports = try mapDefMatches(temp, state.definitions, lst, plan.ref_matches, Zx.RefImport, .ref),
        .context_callees = try Zx.collectContextCallees(temp, state, funcs.items),
    };

    inline for (@typeInfo(@TypeOf(Zx.HookNameLists.fields)).@"struct".field_names) |key| {
        const fld = @field(Zx.HookNameLists.fields, key);

        @field(out, fld) = @field(plan, fld);
    }

    return out;
}

fn mapDefMatches(temp: std.mem.Allocator, defs: []const @import("../../store.zig").Definition, lst: *const AppState.StateListener, matches: anytype, comptime Out: type, comptime member_role: enum { slice, selector, action, context, ref }) ![]Out {
    const out = try temp.alloc(Out, matches.len);

    for (matches, out) |m, *dst| {
        const def = &defs[@intCast(m.def_idx)];
        const i: usize = @intCast(m.member_idx);
        const loc = matchLoc(lst, m.offset);

        dst.* = switch (member_role) {
            .slice => .{ .local_name = m.local_name, .slice = &def.slices[i], .location = loc },
            .selector => .{ .local_name = m.local_name, .selector = &def.selectors[i], .slice = &def.slices[def.selectors[i].slice_index], .location = loc },
            .action => .{ .local_name = m.local_name, .action = &def.actions[i], .location = loc },
            .context => .{ .local_name = m.local_name, .context = &def.contexts[i], .location = loc },
            .ref => .{ .local_name = m.local_name, .ref = &def.refs[i], .location = loc },
        };
    }

    return out;
}

fn matchLoc(lst: *const AppState.StateListener, offset_opt: ?u64) @import("rx").ast.Location {
    const offset: usize = @intCast(offset_opt orelse return lst.location);
    const loc = zx.source.locate(lst.source, offset);

    return .{ .offset = offset, .line = loc.line, .column = loc.column };
}

fn ensureZxDepCompiled(state: *State, cache: *frontend.project.ParseCache, sources: []const frontend.project.Source, idx: usize) State.Error!void {
    if (idx >= state.graph.sources.zx_count or state.finished.present[idx]) return;

    const deps = state.graph.modules.items(.dependencies)[idx];

    for (deps) |edge| {
        if (edge.target == .source and edge.target.source < state.graph.sources.zx_count) {
            try ensureZxDepCompiled(state, cache, sources, edge.target.source);
        }
    }

    if (!state.finished.present[idx]) {
        try Zx.compile(state, cache, sources, idx, null, state.finished.destination(idx));
    }
}

fn scanTriggers(temp: std.mem.Allocator, lst: *const AppState.StateListener, program: *const AstProgram, bindings: Zx.Imports, state_identities: []const []const u8) State.Error![]const []const u8 {
    var slice_map: std.StringHashMapUnmanaged(usize) = .{};

    for (state_identities, 0..) |id, idx| try slice_map.put(temp, id, idx);

    const StateMeta = std.meta.Elem(@FieldType(@FieldType(op_rule.ValueInput, "ScanTriggers"), "state_imports"));
    const ActMeta = std.meta.Elem(@FieldType(@FieldType(op_rule.ValueInput, "ScanTriggers"), "action_imports"));
    const st_metas = try temp.alloc(StateMeta, bindings.state_imports.len);

    for (bindings.state_imports, st_metas) |imp, *slot| {
        slot.* = .{ .local_name = imp.local_name, .slice_index = slice_map.get(imp.slice.identity).? };
    }

    const act_metas = try temp.alloc(ActMeta, bindings.action_imports.len);

    for (bindings.action_imports, act_metas) |imp, *slot| {
        slot.* = .{
            .local_name = imp.local_name,
            .action_type = imp.action.action_type,
            .has_payload = imp.action.payload_type != null,
            .payload_type = if (imp.action.payload_type) |pt| @backingInt(pt) else null,
        };
    }

    return (try execOp(temp, "ScanTriggers", .{
        .source = lst.source,
        .expressions = program.expressions,
        .blocks = program.blocks,
        .use_dispatch_names = bindings.use_dispatch_names,
        .use_emit_names = bindings.use_emit_names,
        .state_imports = st_metas,
        .action_imports = act_metas,
        .state_identities = state_identities,
    })).ScanTriggers;
}

fn checkCycles(temp: std.mem.Allocator, infos: []const ListenerInfo, trigger_keys: []const []const u8) State.Error!@FieldType(op_rule.ValueOutput, "CheckCycles") {
    const names = try temp.alloc([]const u8, infos.len);
    const out_first = try temp.alloc(u64, infos.len);
    const out_count = try temp.alloc(u64, infos.len);
    var flat_keys: std.ArrayList([]const u8) = .empty;

    for (infos, 0..) |info, k| {
        names[k] = info.lst.name;
        out_first[k] = flat_keys.items.len;
        out_count[k] = info.outbound.len;

        try flat_keys.appendSlice(temp, info.outbound);
    }

    return (try execOp(temp, "CheckCycles", .{
        .trigger_keys = trigger_keys,
        .outbound_first = out_first,
        .outbound_count = out_count,
        .outbound_keys = flat_keys.items,
        .names = names,
    })).CheckCycles;
}

fn compileOneListener(state: *State, cache: *frontend.project.ParseCache, temp: std.mem.Allocator, info: *const ListenerInfo) State.Error!CompiledCallee {
    state.owner = info.owner_row;

    const void_id = frontend.types.scalarId(.void);
    const in_type = if (info.takes_payload) info.payload_type.? else void_id;
    const mod_res = frontend.ModuleResult.fromProgram(temp, info.full_source, info.lst.identity, &info.program);

    const prepared: Zx.Prepared = .{
        .index = info.owner_row,
        .source = info.full_source,
        .parsed = &mod_res,
        .signature = .{
            .path = info.lst.identity,
            .source_row = info.owner_row,
            .signature = .{
                .type_only = false,
                .has_store = false,
                .ports = .{ .input_type = in_type, .output_type = void_id },
                .exports = &.{},
                .constant_exports = &.{},
            },
            .type_imports = info.extra_aliases,
            .constant_imports = info.lst.constants,
            .function_imports = &.{},
            .reexport_functions = &.{},
        },
        .bindings = info.bindings,
        .checked = true,
    };

    var loaded: frontend.project.artifact.source_link.Loaded = undefined;

    try StateHooks.compile(state, cache, info.owner_row, prepared, .{ .value = loaded.destination() });

    var fn_id = loaded.function.?;

    if (state.fn_contexts.get(fn_id)) |reqs| {
        for (reqs) |req| {
            if (req.default_program == null) {
                return state.reject(info.lst.location, "capability", try std.fmt.allocPrint(state.allocator, "Context '{s}' in createListener requires a default value", .{req.identity}));
            }
        }

        var wrapped: frontend.project.artifact.source_link.Loaded = undefined;

        try StateHooks.compileEntryContextWrapperFn(temp, state, info.lst.identity, prepared, fn_id, loaded.surface.input_type, state.functions.stores.items[@intCast(fn_id)], reqs, in_type, .{ .value = wrapped.destination() });

        fn_id = wrapped.function.?;
    }

    return .{
        .fn_id = fn_id,
        .takes_payload = info.takes_payload,
        .stores = state.functions.stores.items[@intCast(fn_id)],
    };
}

pub fn dupeStrings(alloc: std.mem.Allocator, values: []const []const u8) ![][]const u8 {
    const owned = try alloc.alloc([]const u8, values.len);

    for (owned, values) |*dest, value| dest.* = try alloc.dupe(u8, value);

    return owned;
}

fn finalizeGroup(state: *State, temp: std.mem.Allocator, grp: *const DispatchGroup, has_app_store: bool, first_store_path: ?[]const u8, first_store_type: zx.ir.TypeId) State.Error!void {
    const alloc = state.allocator;
    const void_type = frontend.types.scalarId(.void);
    const in_type = grp.payload_type orelse void_type;
    const input_void = grp.payload_type == null;
    const callee_ids = try temp.alloc(u32, grp.callees.len);
    const callee_takes = try temp.alloc(bool, grp.callees.len);
    const first = try temp.alloc(u32, grp.callees.len);
    const counts = try temp.alloc(u32, grp.callees.len);
    var paths: std.ArrayList([]const u8) = .empty;
    var types: std.ArrayList(u32) = .empty;
    var readable: std.ArrayList(bool) = .empty;
    var writable: std.ArrayList(bool) = .empty;

    for (grp.callees, 0..) |c, k| {
        callee_ids[k] = c.fn_id;
        callee_takes[k] = c.takes_payload;
        first[k] = @intCast(paths.items.len);
        counts[k] = @intCast(c.stores.paths.len);

        try paths.appendSlice(temp, c.stores.paths);
        try types.appendSlice(temp, c.stores.types);
        try readable.appendSlice(temp, c.stores.readable);
        try writable.appendSlice(temp, c.stores.writable);
    }

    const result = (try execOp(temp, "FinalizeGroup", .{
        .group_key = grp.key,
        .has_app_store = has_app_store,
        .input_type = @backingInt(in_type),
        .input_void = input_void,
        .callee_fn_ids = callee_ids,
        .callee_takes_payload = callee_takes,
        .callee_store_first = first,
        .callee_store_count = counts,
        .store_paths = paths.items,
        .store_types = types.items,
        .store_readable = readable.items,
        .store_writable = writable.items,
    })).FinalizeGroup;

    const combined_stores = try Zx.Callees.dupeStoreTable(alloc, result.store_paths, result.store_handles, result.store_types, result.store_readable, result.store_writable);
    var disp_loaded: frontend.project.artifact.source_link.Loaded = undefined;

    try EffectHooks.linkSyntheticProgramPub(temp, state, try alloc.dupe(u8, result.disp_name), in_type, void_type, .orchestration, combined_stores, &.{}, &.{}, result.ir, .{ .value = disp_loaded.destination() });

    const dispatch_fn_id = disp_loaded.function.?;
    var defer_fn_id = dispatch_fn_id;
    var defer_stores = combined_stores;

    if (result.needs_defer) {
        const wrapper = try EffectHooks.buildDeferWrapperPub(
            temp,
            alloc,
            state,
            try alloc.dupe(u8, result.def_name),
            in_type,
            input_void,
            dispatch_fn_id,
            combined_stores,
            first_store_path,
            first_store_type,
            "__zx_eff_defer_lst",
        );

        defer_fn_id = wrapper.fn_id;
        defer_stores = wrapper.stores;
    }

    const owned_key = try alloc.dupe(u8, grp.key);

    try state.listener_dispatchers.put(alloc, owned_key, .{
        .dispatch_fn_id = @fromBackingInt(dispatch_fn_id),
        .defer_fn_id = @fromBackingInt(defer_fn_id),
        .payload_type = grp.payload_type,
        .event_name = if (grp.event_name) |name| try alloc.dupe(u8, name) else null,
        .stores = defer_stores,
    });

    try state.listener_keys.append(alloc, owned_key);
}

pub fn execOp(temp: std.mem.Allocator, comptime field: []const u8, value: @FieldType(op_rule.ValueInput, field)) State.Error!op_rule.ValueOutput {
    const req = @unionInit(op_rule.ValueInput, field, value);

    return op_rule.executeCanonical(temp, req) catch |err| return Preparation.mapFacadeError(err);
}
