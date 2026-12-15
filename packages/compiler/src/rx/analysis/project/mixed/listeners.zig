const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const State = @import("state.zig");
const Zx = @import("zx.zig");
const AppState = @import("../../app_state.zig");
const StateHooks = @import("state_hooks.zig");
const EffectHooks = @import("effect_hooks.zig");
const RefInitImports = @import("../../store/ref_init_imports.zig");
const op_rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxListenerOp", "rx_listener_op");
const scan_rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxScanAppStateImports", "rx_scan_app_state_imports");
const mix_rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxMixedImportBindings", "rx_mixed_import_bindings");
const AstProgram = @FieldType(@FieldType(op_rule.ValueOutput, "BuildAst"), "program");

const ListenerInfo = struct {
    def_idx: usize,
    owner_row: usize,
    lst: *const AppState.StateListener,
    trigger_key: []const u8,
    event_name: ?[]const u8,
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
    indices: std.ArrayList(usize) = .empty,
    callees: []?CompiledCallee = &.{},
    remaining: usize = 0,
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
    var pos: usize = 0;

    for (state.definitions, 0..) |def, def_idx| {
        const owner_row = state.graph.sources.rx_end + def_idx;

        for (def.listeners) |*lst| {
            const target = try resolveTarget(state, temp, def_idx, owner_row, lst);
            const built = try parseAndBuildListenerAst(state, temp, lst, target.payload_type);
            const bindings = try collectListenerImports(state, cache, sources, temp, def_idx, owner_row, lst, &built.scanned);
            const outbound = try scanTriggers(temp, lst, &built.program, bindings, built.state_identities);

            infos[pos] = .{
                .def_idx = def_idx,
                .owner_row = owner_row,
                .lst = lst,
                .trigger_key = target.trigger_key,
                .event_name = target.event_name,
                .payload_type = target.payload_type,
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

    var groups: std.ArrayList(DispatchGroup) = .empty;
    var key_map: std.StringHashMapUnmanaged(usize) = .{};

    for (infos, 0..) |*info, idx| {
        if (key_map.get(info.trigger_key)) |g_idx| {
            const grp = &groups.items[g_idx];

            if (!compatiblePayloads(grp.payload_type, info.payload_type)) {
                return state.reject(info.lst.location, "contract", "conflicting payload types on listeners for the same target");
            }

            if (grp.payload_type == null and info.payload_type != null) grp.payload_type = info.payload_type;
            try grp.indices.append(temp, idx);

            grp.remaining += 1;
        } else {
            const g_idx = groups.items.len;

            try groups.append(temp, .{ .key = info.trigger_key, .event_name = info.event_name, .payload_type = info.payload_type, .remaining = 1 });
            try groups.items[g_idx].indices.append(temp, idx);
            try key_map.put(temp, info.trigger_key, g_idx);
        }
    }

    for (groups.items) |*grp| {
        grp.callees = try temp.alloc(?CompiledCallee, grp.indices.items.len);

        @memset(grp.callees, null);

        for (grp.indices.items) |idx| {
            if (grp.payload_type != null and infos[idx].payload_type == null) {
                infos[idx].payload_type = grp.payload_type;
            }
        }
    }

    const cycle_res = try checkCycles(temp, infos);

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
        const info = &infos[idx];
        const compiled = try compileOneListener(state, cache, temp, info);
        const grp = &groups.items[key_map.get(info.trigger_key).?];

        const slot_in_grp = for (grp.indices.items, 0..) |member_idx, k| {
            if (member_idx == idx) break k;
        } else unreachable;

        grp.callees[slot_in_grp] = compiled;
        grp.remaining -= 1;

        if (grp.remaining == 0) {
            try finalizeGroup(state, temp, grp, has_app_store, first_store_path, first_store_type);
        }
    }
}

const ResolvedTarget = struct {
    trigger_key: []const u8,
    event_name: ?[]const u8,
    payload_type: ?zx.ir.TypeId,
};

fn resolveTarget(state: *State, temp: std.mem.Allocator, def_idx: usize, owner_row: usize, lst: *const AppState.StateListener) State.Error!ResolvedTarget {
    const void_id = @backingInt(frontend.types.scalarId(.void));
    const explicit_pt: ?zx.ir.TypeId = if (lst.payload_type) |pt| (if (@backingInt(pt) == void_id) null else pt) else null;

    if (lst.target_kind == .event_name) {
        return .{
            .trigger_key = try state.allocator.dupe(u8, try std.fmt.allocPrint(temp, "event::{s}", .{lst.target_root})),
            .event_name = try state.allocator.dupe(u8, lst.target_root),
            .payload_type = explicit_pt,
        };
    }

    const target_def = try resolveTargetDef(state, temp, def_idx, owner_row, lst);

    if (lst.target_kind == .slice_action) {
        const slice = findSliceInDef(target_def, lst) orelse return state.reject(lst.location, "name", "createListener slice target could not be resolved");
        const member = lst.target_member orelse return state.reject(lst.location, "contract", "createListener slice action requires a reducer name");

        const red = for (slice.reducers) |*r| {
            if (!r.is_extra and std.mem.eql(u8, r.name, member)) break r;
        } else return state.reject(lst.location, "name", "unknown reducer on createListener target slice");

        const pt = try unifyTargetPayload(state, lst.location, explicit_pt, red.payload_type, lst.param_name != null);

        return .{
            .trigger_key = try state.allocator.dupe(u8, try std.fmt.allocPrint(temp, "action::{s}::{s}", .{ slice.identity, red.name })),
            .event_name = null,
            .payload_type = pt,
        };
    }

    const export_name = lst.target_import_export orelse lst.target_root;

    const act = for (target_def.actions) |*a| {
        if (std.mem.eql(u8, a.name, export_name) or (lst.target_import_source == null and std.mem.eql(u8, a.name, lst.target_root))) break a;
    } else return state.reject(lst.location, "name", "createListener action target must be a createAction or slice.actions.<reducer>");

    const pt = try unifyTargetPayload(state, lst.location, explicit_pt, act.payload_type, lst.param_name != null);

    return .{
        .trigger_key = try state.allocator.dupe(u8, try std.fmt.allocPrint(temp, "event::{s}", .{act.action_type})),
        .event_name = null,
        .payload_type = pt,
    };
}

fn unifyTargetPayload(state: *State, loc: rx.ast.Location, explicit_pt: ?zx.ir.TypeId, target_pt: ?zx.ir.TypeId, has_param: bool) State.Error!?zx.ir.TypeId {
    if (explicit_pt) |ept| {
        if (target_pt) |tpt| {
            if (@backingInt(ept) != @backingInt(tpt)) {
                return state.reject(loc, "contract", "createListener explicit payload type does not match target action payload type");
            }
        } else {
            return state.reject(loc, "contract", "createListener explicit payload type supplied for payloadless action");
        }

        return ept;
    }

    if (has_param and target_pt == null) {
        return state.reject(loc, "contract", "createListener callback declares a parameter for an action with no payload");
    }

    return target_pt;
}

fn compatiblePayloads(a: ?zx.ir.TypeId, b: ?zx.ir.TypeId) bool {
    if (a == null or b == null) return true;

    return @backingInt(a.?) == @backingInt(b.?);
}

fn resolveTargetDef(state: *State, temp: std.mem.Allocator, def_idx: usize, owner_row: usize, lst: *const AppState.StateListener) State.Error!*const @import("../../store.zig").Definition {
    const imp_src = lst.target_import_source orelse return &state.definitions[def_idx];
    const edges = state.graph.modules.items(.dependencies)[owner_row];
    const scanned = scan_rule.executeCanonical(temp, lst.source) catch |err| return mapOpErr(err);

    for (scanned.imports) |imp| {
        const raw_path = lst.source[@intCast(imp.path.start)..@intCast(imp.path.end)];
        const trimmed = if (raw_path.len >= 2) raw_path[1 .. raw_path.len - 1] else raw_path;

        if (!std.mem.eql(u8, trimmed, imp_src)) continue;

        const edge = for (edges) |e| {
            if (e.location.offset == imp.span.start) break e;
        } else continue;

        if (edge.target == .source and edge.target.source >= state.graph.sources.rx_end) {
            const target_idx = edge.target.source - state.graph.sources.rx_end;

            if (target_idx < state.definitions.len) return &state.definitions[target_idx];
        }
    }

    return state.reject(lst.location, "name", "could not resolve imported state target for createListener");
}

fn findSliceInDef(def: *const @import("../../store.zig").Definition, lst: *const AppState.StateListener) ?*const AppState.Slice {
    if (lst.target_import_is_default) {
        return if (def.default_slice and def.slices.len > 0) &def.slices[0] else null;
    }

    const wanted = lst.target_import_export orelse lst.target_root;

    for (def.slices) |*sl| {
        if (sl.export_name) |en| if (std.mem.eql(u8, en, wanted)) return sl;
        if (lst.target_import_source == null and std.mem.eql(u8, sl.name, wanted)) return sl;
    }

    return null;
}

const BuiltAstResult = struct {
    full_source: []const u8,
    scanned: scan_rule.ValueOutput,
    program: AstProgram,
    extra_aliases: []const zx.ir.Export,
    state_identities: []const []const u8,
};

fn parseAndBuildListenerAst(state: *State, temp: std.mem.Allocator, lst: *const AppState.StateListener, payload_type: ?zx.ir.TypeId) State.Error!BuiltAstResult {
    const scanned = scan_rule.executeCanonical(temp, lst.source) catch |err| return mapOpErr(err);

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
        .scanned = scanned,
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
    const natives = try RefInitImports.collect(temp, .{ .path = lst.owner_path, .source = lst.source }, edges, state.native_modules.view(), state.functions.view());
    var funcs: std.ArrayList(frontend.project.FunctionImport) = .empty;

    try funcs.appendSlice(temp, natives.imports);

    var state_imports: std.ArrayList(Zx.StateImport) = .empty;
    var selector_imports: std.ArrayList(Zx.SelectorImport) = .empty;
    var action_imports: std.ArrayList(Zx.ActionImport) = .empty;
    var context_imports: std.ArrayList(Zx.ContextImport) = .empty;
    var ref_imports: std.ArrayList(Zx.RefImport) = .empty;
    var context_callees: std.ArrayList(Zx.ContextCalleeImport) = .empty;
    var use_state_names: std.ArrayList([]const u8) = .empty;
    var use_reducer_names: std.ArrayList([]const u8) = .empty;
    var use_memo_names: std.ArrayList([]const u8) = .empty;
    var use_effect_names: std.ArrayList([]const u8) = .empty;
    var use_emit_names: std.ArrayList([]const u8) = .empty;
    var use_selector_names: std.ArrayList([]const u8) = .empty;
    var use_dispatch_names: std.ArrayList([]const u8) = .empty;
    var use_context_names: std.ArrayList([]const u8) = .empty;
    var use_ref_names: std.ArrayList([]const u8) = .empty;
    const MixInput = mix_rule.ValueInput;
    const EntryPtr = std.meta.Elem(@FieldType(MixInput, "entries"));
    const Entry = zx.facade.DerefOne(EntryPtr);
    const Declarations = zx.facade.DerefOne(@FieldType(MixInput, "declarations"));
    const MixImport = std.meta.Elem(@FieldType(Declarations, "imports"));
    const MixSpan = std.meta.Elem(@FieldType(Declarations, "names"));

    const Slot = struct {
        exports: zx.memory.NamedRows,
        constants: zx.memory.TextColumn,
        member_columns: std.meta.Child(@FieldType(frontend.ResolvedImports, "imports")).Columns,
        members: zx.facade.DerefOne(@FieldType(Entry, "members")),
        entry: Entry,
    };

    var entries: std.ArrayList(EntryPtr) = .empty;
    var mix_imports: std.ArrayList(MixImport) = .empty;
    const slots = try temp.alloc(Slot, scanned.imports.len);

    for (scanned.imports, slots, 0..) |imp, *slot, imp_i| {
        if (imp.kind == .TypeOnly) continue;

        const edge = for (edges) |e| {
            if (e.location.offset == imp.span.start) break e;
        } else continue;

        if (edge.target == .native) {
            if (std.mem.eql(u8, edge.target.native, "std:state")) {
                for (0..@intCast(imp.count)) |k| {
                    const first: usize = @intCast(imp.first);
                    const orig_sp = scanned.sources[first + k];
                    const name_sp = scanned.names[first + k];
                    const orig_n = lst.source[@intCast(orig_sp.start)..@intCast(orig_sp.end)];
                    const local_n = try temp.dupe(u8, lst.source[@intCast(name_sp.start)..@intCast(name_sp.end)]);

                    try recordStdStateHook(temp, orig_n, local_n, &funcs, &use_state_names, &use_reducer_names, &use_memo_names, &use_effect_names, &use_emit_names, &use_selector_names, &use_dispatch_names, &use_context_names, &use_ref_names);
                }
            }

            continue;
        }

        if (edge.target == .source and edge.target.source >= state.graph.sources.rx_end) {
            const target_def_idx = edge.target.source - state.graph.sources.rx_end;

            if (target_def_idx >= state.definitions.len) {
                return state.reject(edge.locate(lst.source), "capability", "cannot import .store.rx directly; use .state.zx");
            }

            try Zx.bindDefImportPub(
                state,
                temp,
                lst.source,
                edge.locate(lst.source),
                imp,
                scanned.names,
                scanned.sources,
                &state.definitions[target_def_idx],
                &state_imports,
                &selector_imports,
                &action_imports,
                &context_imports,
                &ref_imports,
            );

            continue;
        }

        if (edge.target == .source and edge.target.source < state.graph.sources.zx_count) {
            try ensureZxDepCompiled(state, cache, sources, edge.target.source);
        }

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

        const row = mix_imports.items.len;

        try mix_imports.append(temp, .{
            .kind = @fromBackingInt(@intCast(@backingInt(imp.kind))),
            .exported = imp.exported,
            .wildcard = imp.wildcard,
            .span = .{ .start = imp.span.start, .end = imp.span.end },
            .path = .{ .start = imp.path.start, .end = imp.path.end },
            .first = imp.first,
            .count = imp.count,
        });

        const BindType = std.meta.Child(@FieldType(frontend.ResolvedImports, "imports"));

        slot.exports = zx.ir.Export.borrowNames(types);
        slot.constants = zx.memory.borrowTextColumn("name", constants);
        slot.member_columns = BindType.borrowColumns(members);
        slot.members = slot.member_columns.bind(@TypeOf(slot.members));

        slot.entry = .{
            .row = row,
            .target = if (edge.target == .source) .Source else .Compiled,
            .function_id = if (function) |id| @backingInt(id) else null,
            .exports = zx.columns.pointer(@FieldType(Entry, "exports"), @as(*const zx.memory.NamedRows, &slot.exports)),
            .constants = zx.columns.pointer(@FieldType(Entry, "constants"), @as(*const zx.memory.TextColumn, &slot.constants)),
            .members = slot.members,
        };

        try entries.append(temp, slots[imp_i].entry);
    }

    if (entries.items.len != 0) {
        const mix_names = try temp.alloc(MixSpan, scanned.names.len);
        const mix_originals = try temp.alloc(MixSpan, scanned.sources.len);

        for (scanned.names, mix_names) |sp, *dst| dst.* = .{ .start = sp.start, .end = sp.end };
        for (scanned.sources, mix_originals) |sp, *dst| dst.* = .{ .start = sp.start, .end = sp.end };

        const decls_val: Declarations = .{
            .source = lst.source,
            .imports = mix_imports.items,
            .names = mix_names,
            .originals = mix_originals,
        };

        const outcome = mix_rule.executeCanonical(temp, .{
            .edge_count = mix_imports.items.len,
            .entries = entries.items,
            .declarations = decls_val,
            .type_kinds = state.types.items.kinds.items,
            .inputs = state.functions.input_types.items,
            .outputs = state.functions.output_types.items,
        }) catch |err| return mapMixErr(err);

        if (outcome.message) |message| return state.reject(lst.location, "contract", try state.allocator.dupe(u8, message));

        for (outcome.functions) |row| {
            var b = try zx.columns.bridge(std.meta.Child(@FieldType(frontend.ResolvedImports, "imports")), temp, row);

            b.name = try temp.dupe(u8, row.name);

            try funcs.append(temp, b);
        }
    }

    try bindSameFileMembers(state, temp, def_idx, lst.location, &state_imports, &selector_imports, &action_imports, &context_imports, &ref_imports);

    const void_type_id = @backingInt(frontend.types.scalarId(.void));

    for (funcs.items) |imp| {
        if (imp.intrinsic != null) continue;

        if (imp.id) |fid| {
            const key = @backingInt(fid);

            if (state.fn_contexts.get(key)) |ctxs| {
                const orig_in = if (state.fn_context_meta.get(key)) |meta| meta.orig_input else imp.input_type;
                const orig_input_void = if (orig_in) |oid| @backingInt(oid) == void_type_id else true;

                try context_callees.append(temp, .{ .local_name = imp.name, .orig_input_void = orig_input_void, .contexts = ctxs });
            }
        }
    }

    return .{
        .functions = funcs.items,
        .published = &.{},
        .state_imports = state_imports.items,
        .selector_imports = selector_imports.items,
        .action_imports = action_imports.items,
        .context_imports = context_imports.items,
        .ref_imports = ref_imports.items,
        .context_callees = context_callees.items,
        .use_state_names = use_state_names.items,
        .use_reducer_names = use_reducer_names.items,
        .use_memo_names = use_memo_names.items,
        .use_effect_names = use_effect_names.items,
        .use_emit_names = use_emit_names.items,
        .use_selector_names = use_selector_names.items,
        .use_dispatch_names = use_dispatch_names.items,
        .use_context_names = use_context_names.items,
        .use_ref_names = use_ref_names.items,
    };
}

fn bindSameFileMembers(
    state: *State,
    temp: std.mem.Allocator,
    def_idx: usize,
    loc: rx.ast.Location,
    state_imports: *std.ArrayList(Zx.StateImport),
    selector_imports: *std.ArrayList(Zx.SelectorImport),
    action_imports: *std.ArrayList(Zx.ActionImport),
    context_imports: *std.ArrayList(Zx.ContextImport),
    ref_imports: *std.ArrayList(Zx.RefImport),
) !void {
    const def = &state.definitions[def_idx];

    for (def.slices) |*sl| if (!hasNamed(state_imports.items, sl.name)) try state_imports.append(temp, .{ .local_name = sl.name, .slice = sl, .location = loc });
    for (def.selectors) |*sel| if (!hasNamed(selector_imports.items, sel.name)) try selector_imports.append(temp, .{ .local_name = sel.name, .selector = sel, .slice = &def.slices[sel.slice_index], .location = loc });
    for (def.actions) |*act| if (!hasNamed(action_imports.items, act.name)) try action_imports.append(temp, .{ .local_name = act.name, .action = act, .location = loc });
    for (def.contexts) |*ctx| if (!hasNamed(context_imports.items, ctx.name)) try context_imports.append(temp, .{ .local_name = ctx.name, .context = ctx, .location = loc });
    for (def.refs) |*rf| if (!hasNamed(ref_imports.items, rf.name)) try ref_imports.append(temp, .{ .local_name = rf.name, .ref = rf, .location = loc });
}

fn hasNamed(items: anytype, name: []const u8) bool {
    for (items) |it| if (std.mem.eql(u8, it.local_name, name)) return true;

    return false;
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

fn recordStdStateHook(
    temp: std.mem.Allocator,
    orig_n: []const u8,
    local_n: []const u8,
    funcs: *std.ArrayList(frontend.project.FunctionImport),
    use_state_names: *std.ArrayList([]const u8),
    use_reducer_names: *std.ArrayList([]const u8),
    use_memo_names: *std.ArrayList([]const u8),
    use_effect_names: *std.ArrayList([]const u8),
    use_emit_names: *std.ArrayList([]const u8),
    use_selector_names: *std.ArrayList([]const u8),
    use_dispatch_names: *std.ArrayList([]const u8),
    use_context_names: *std.ArrayList([]const u8),
    use_ref_names: *std.ArrayList([]const u8),
) !void {
    const Intr = @typeInfo(@FieldType(frontend.project.FunctionImport, "intrinsic")).optional.child;
    const intr = std.meta.stringToEnum(Intr, orig_n) orelse return;

    switch (intr) {
        .useState => try use_state_names.append(temp, local_n),
        .useReducer => try use_reducer_names.append(temp, local_n),
        .useMemo => try use_memo_names.append(temp, local_n),
        .useEffect => try use_effect_names.append(temp, local_n),
        .useEmit => try use_emit_names.append(temp, local_n),
        .useSelector => try use_selector_names.append(temp, local_n),
        .useDispatch => try use_dispatch_names.append(temp, local_n),
        .useContext => try use_context_names.append(temp, local_n),
        .useRef => try use_ref_names.append(temp, local_n),
        else => return,
    }

    try funcs.append(temp, .{ .name = local_n, .intrinsic = intr });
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

fn checkCycles(temp: std.mem.Allocator, infos: []const ListenerInfo) State.Error!@FieldType(op_rule.ValueOutput, "CheckCycles") {
    const tkeys = try temp.alloc([]const u8, infos.len);
    const names = try temp.alloc([]const u8, infos.len);
    const out_first = try temp.alloc(u64, infos.len);
    const out_count = try temp.alloc(u64, infos.len);
    var flat_keys: std.ArrayList([]const u8) = .empty;

    for (infos, 0..) |info, k| {
        tkeys[k] = info.trigger_key;
        names[k] = info.lst.name;
        out_first[k] = flat_keys.items.len;
        out_count[k] = info.outbound.len;

        try flat_keys.appendSlice(temp, info.outbound);
    }

    return (try execOp(temp, "CheckCycles", .{
        .trigger_keys = tkeys,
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

fn finalizeGroup(state: *State, temp: std.mem.Allocator, grp: *const DispatchGroup, has_app_store: bool, first_store_path: ?[]const u8, first_store_type: zx.ir.TypeId) State.Error!void {
    const alloc = state.allocator;
    const void_type = frontend.types.scalarId(.void);
    const in_type = grp.payload_type orelse void_type;
    const input_void = grp.payload_type == null;
    var paths: std.ArrayList([]const u8) = .empty;
    var types: std.ArrayList(u32) = .empty;
    var readable: std.ArrayList(bool) = .empty;
    var writable: std.ArrayList(bool) = .empty;

    for (grp.callees) |maybe_c| {
        const c = maybe_c.?;

        for (c.stores.paths, c.stores.types, c.stores.readable, c.stores.writable) |p, t, r, w| {
            if (for (paths.items, 0..) |ep, k| {
                if (std.mem.eql(u8, ep, p)) break k;
            } else null) |k| {
                readable.items[k] = readable.items[k] or r;
                writable.items[k] = writable.items[k] or w;
            } else {
                try paths.append(alloc, try alloc.dupe(u8, p));
                try types.append(alloc, t);
                try readable.append(alloc, r);
                try writable.append(alloc, w);
            }
        }
    }

    const handles = try alloc.alloc([]const u8, paths.items.len);

    for (handles, 0..) |*h, k| h.* = try std.fmt.allocPrint(alloc, "__zx_listener_{d}", .{k});

    const combined_stores: zx.ir.StoreTable = .{
        .paths = try paths.toOwnedSlice(alloc),
        .handles = handles,
        .types = try types.toOwnedSlice(alloc),
        .readable = try readable.toOwnedSlice(alloc),
        .writable = try writable.toOwnedSlice(alloc),
    };

    const callee_ids = try temp.alloc(u32, grp.callees.len);
    const callee_takes = try temp.alloc(bool, grp.callees.len);
    const slot_first = try temp.alloc(u32, grp.callees.len);
    const slot_count = try temp.alloc(u32, grp.callees.len);
    var flat_slots: std.ArrayList(u32) = .empty;

    for (grp.callees, 0..) |maybe_c, k| {
        const c = maybe_c.?;

        callee_ids[k] = c.fn_id;
        callee_takes[k] = c.takes_payload;
        slot_first[k] = @intCast(flat_slots.items.len);
        slot_count[k] = @intCast(c.stores.paths.len);

        for (c.stores.paths) |cp| {
            const slot_idx = for (combined_stores.paths, 0..) |ap, ai| {
                if (std.mem.eql(u8, ap, cp)) break ai;
            } else unreachable;

            try flat_slots.append(temp, @intCast(slot_idx));
        }
    }

    const ir_res = (try execOp(temp, "BuildDispatchIr", .{
        .input_type = @backingInt(in_type),
        .input_void = input_void,
        .callee_fn_ids = callee_ids,
        .callee_takes_payload = callee_takes,
        .slot_first = slot_first,
        .slot_count = slot_count,
        .slot_indices = flat_slots.items,
    })).BuildDispatchIr;

    const disp_name = try std.fmt.allocPrint(alloc, "__zx_lst_disp::{s}", .{grp.key});
    var disp_loaded: frontend.project.artifact.source_link.Loaded = undefined;

    try EffectHooks.linkSyntheticProgramPub(temp, state, disp_name, in_type, void_type, .orchestration, combined_stores, &.{}, &.{}, ir_res, .{ .value = disp_loaded.destination() });

    const dispatch_fn_id = disp_loaded.function.?;
    var defer_fn_id = dispatch_fn_id;
    var defer_stores = combined_stores;

    if (has_app_store or combined_stores.count() > 0) {
        defer_stores = if (combined_stores.count() > 0) blk: {
            const d_handles = try alloc.dupe([]const u8, combined_stores.handles);

            d_handles[0] = "__zx_eff_defer_lst";

            break :blk .{ .paths = combined_stores.paths, .handles = d_handles, .types = combined_stores.types, .readable = combined_stores.readable, .writable = combined_stores.writable };
        } else .{
            .paths = try alloc.dupe([]const u8, &.{first_store_path.?}),
            .handles = try alloc.dupe([]const u8, &.{"__zx_eff_defer_lst"}),
            .types = try alloc.dupe(u32, &.{@backingInt(first_store_type)}),
            .readable = try alloc.dupe(bool, &.{false}),
            .writable = try alloc.dupe(bool, &.{false}),
        };

        const d_slots = try temp.alloc(u32, combined_stores.count());

        for (d_slots, 0..) |*s, k| s.* = @intCast(k);

        const d_res = EffectHooks.executeWrapperRulePub(temp, .{
            .is_defer = true,
            .input_type = @backingInt(in_type),
            .input_void = input_void,
            .orig_output_type = @backingInt(void_type),
            .orig_output_void = true,
            .has_env = false,
            .env_type = @backingInt(void_type),
            .inner_fn_id = dispatch_fn_id,
            .inner_output_type = @backingInt(void_type),
            .inner_slots = &.{},
            .target_fn_id = dispatch_fn_id,
            .defer_slots = d_slots,
            .out_field_idx = 0,
            .env_field_idx = 0,
        }) catch |err| return EffectHooks.mapWrapperErrPub(err);

        const def_name = try std.fmt.allocPrint(alloc, "__zx_lst_defer::{s}", .{grp.key});
        var d_loaded: frontend.project.artifact.source_link.Loaded = undefined;

        try EffectHooks.linkSyntheticProgramPub(temp, state, def_name, in_type, void_type, .orchestration, defer_stores, &.{}, &.{}, d_res, .{ .value = d_loaded.destination() });

        defer_fn_id = d_loaded.function.?;
    }

    const owned_key = try alloc.dupe(u8, grp.key);

    try state.listener_dispatchers.put(alloc, owned_key, .{
        .dispatch_fn_id = @fromBackingInt(dispatch_fn_id),
        .defer_fn_id = @fromBackingInt(defer_fn_id),
        .payload_type = grp.payload_type,
        .event_name = grp.event_name,
        .stores = defer_stores,
    });

    try state.listener_keys.append(alloc, owned_key);
}

fn execOp(temp: std.mem.Allocator, comptime field: []const u8, value: @FieldType(op_rule.ValueInput, field)) State.Error!op_rule.ValueOutput {
    const req = @unionInit(op_rule.ValueInput, field, value);

    return op_rule.executeCanonical(temp, req) catch |err| return mapOpErr(err);
}

fn mapOpErr(err: anyerror) State.Error {
    return switch (@as(anyerror, err)) {
        error.OutOfMemory => error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => error.InternalOverflow,
        else => unreachable,
    };
}

fn mapMixErr(err: anyerror) State.Error {
    return switch (@as(anyerror, err)) {
        error.OutOfMemory => error.OutOfMemory,
        error.Overflow => error.InternalOverflow,
        else => unreachable,
    };
}
