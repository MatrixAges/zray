const std = @import("std");
const zx = @import("zx");
const frontend = @import("frontend");
const State = @import("state.zig");
const Prepare = @import("../prepare.zig");
const Ahead = @import("ahead.zig");
const Compilation = @import("../../module_compile.zig");
const Expression = @import("../../expression.zig");
const Callees = @import("zx.zig").Callees;

fn findExpectedContextType(decl: anytype) ?u32 {
    if (std.mem.indexOfScalar(u8, decl.capability, '.')) |dot| {
        const method = decl.capability[dot + 1 ..];

        if (std.mem.eql(u8, method, "default")) {
            return if (decl.default_member) |dm| dm.context_type else null;
        }

        for (decl.members) |m| {
            if (std.mem.eql(u8, m.name, method)) return m.context_type;
        }

        return null;
    }

    var found: ?u32 = if (decl.default_member) |dm| dm.context_type else null;

    for (decl.members) |m| {
        const ct = m.context_type orelse continue;

        if (found) |prev| {
            if (prev != ct) return null;
        } else {
            found = ct;
        }
    }

    return found;
}

fn isConstantProgram(ir: zx.ir.Program) ?u32 {
    const root = ir.body.root orelse return null;
    const ctrl = ir.body.control.*;
    const blk = @backingInt(root);

    if (blk >= ctrl.block_count.len or ctrl.block_count[blk] != 1) return null;

    const stmt_idx = ctrl.block_first[blk];

    if (ctrl.statement_kinds[stmt_idx] != .Result) return null;

    const res_expr = ctrl.results[ctrl.statement_payloads[stmt_idx]] orelse return null;

    for (ir.expressions.kinds, 0..) |k, idx| {
        if (k == .Reference or k == .StoreGet or k == .Call or k == .Task or k == .Parallel or
            k == .AwaitTask or k == .CancelTask or k == .MutRef or k == .MutProject or
            k == .MutWrite or k == .Capture or k == .SystemOp)
        {
            return null;
        }

        if (k == .Unary) {
            const op = ir.expression(@fromBackingInt(@as(u32, @intCast(idx)))).value.unary.operator;

            if (op == .throw or op == .array_with_capacity) return null;
        }
    }

    return res_expr;
}

fn packConstArg(
    comptime PctxConst: type,
    a: std.mem.Allocator,
    state: *State,
    module: Prepare.Module,
    module_args: Prepare.CallInputs.Module,
    call_idx: u32,
    expected_ctx: u32,
) State.Error!?PctxConst {
    const parsed = Prepare.CallInputs.input(module_args, call_idx) orelse return null;
    const attr = module.calls.items(.dispatch)[call_idx].?.provider_args orelse return null;
    const prev_types = state.types.items.count();

    var compiled = try Expression.compileParsed(a, parsed, attr.*, .{
        .types = state.types.items.view(),
        .borrow_types = true,
        .type_storage = &state.types.items,
        .type_allocator = state.allocator,
        .native_modules = state.native_modules.view(),
        .borrow_native_modules = true,
        .alias_columns = module.value_imports,
        .binding_columns = .{},
        .expected = @fromBackingInt(expected_ctx),
        .scratch_backing = state.scratch.allocator(),
    }, true);

    defer compiled.deinit();

    if (state.types.items.count() > prev_types) state.noteTypesAppended();
    if (compiled.value != .ir) return null;

    const ir = compiled.value.ir;
    const res_expr = isConstantProgram(ir) orelse return null;
    const KindElem = std.meta.Elem(@FieldType(PctxConst, "kinds"));
    const kinds = try a.alloc(KindElem, ir.expressions.kinds.len);

    for (ir.expressions.kinds, kinds) |k, *dst| dst.* = @fromBackingInt(@backingInt(k));

    return .{
        .kinds = kinds,
        .types = try a.dupe(u32, ir.expressions.types),
        .lhs = try a.dupe(u32, ir.expressions.lhs),
        .rhs = try a.dupe(u32, ir.expressions.rhs),
        .extra = try a.dupe(u32, ir.expressions.extra),
        .spans = try a.dupe(u64, ir.expressions.spans),
        .strings = try @import("listeners.zig").dupeStrings(a, ir.expressions.strings),
        .result_expr = res_expr,
    };
}

fn cloneInlinedControl(alloc: std.mem.Allocator, src: anytype, dst: *zx.ir.ControlTable) std.mem.Allocator.Error!void {
    dst.branch_conditions = try alloc.dupe(u32, src.branch_conditions);
    dst.case_values = try alloc.dupe(?u32, src.case_values);
    dst.constant_values = try alloc.dupe(u32, src.constant_values);
    dst.destructure_values = try alloc.dupe(u32, src.destructure_values);
    dst.evaluations = try alloc.dupe(u32, src.evaluations);
    dst.mut_bind_values = try alloc.dupe(u32, src.mut_bind_values);
    dst.parallel_values = try alloc.dupe(u32, src.parallel_values);
    dst.results = try alloc.dupe(?u32, src.results);
    dst.selection_subjects = try alloc.dupe(u32, src.selection_subjects);
    dst.setter_values = try alloc.dupe(u32, src.setter_values);
    dst.setter_slots = try alloc.dupe(u32, src.setter_slots);
}

fn ensureBridgeForFn(
    state: *State,
    a: std.mem.Allocator,
    cache: *std.AutoHashMapUnmanaged(u32, u32),
    fn_id: u32,
    register_context: bool,
) State.Error!u32 {
    if (cache.get(fn_id)) |cached| return cached;

    const stores = state.functions.stores.items[fn_id];
    var pctx_indices: std.ArrayList(u32) = .empty;
    var pctx_types: std.ArrayList(u32) = .empty;
    var pctx_paths: std.ArrayList([]const u8) = .empty;
    var non_pctx_indices: std.ArrayList(u32) = .empty;

    for (stores.paths, stores.types, 0..) |path, tid, idx| {
        if (std.mem.startsWith(u8, path, "$pctx.")) {
            try pctx_indices.append(a, @intCast(idx));
            try pctx_types.append(a, tid);
            try pctx_paths.append(a, path);
        } else {
            try non_pctx_indices.append(a, @intCast(idx));
        }
    }

    if (pctx_indices.items.len == 0) return fn_id;

    const alloc = state.allocator;
    const orig_input_type: zx.ir.TypeId = @fromBackingInt(state.functions.input_types.items[fn_id]);
    const orig_output_type: zx.ir.TypeId = @fromBackingInt(state.functions.output_types.items[fn_id]);
    const void_id = @backingInt(frontend.types.scalarId(.void));
    const orig_input_void = @backingInt(orig_input_type) == void_id;
    const orig_output_void = @backingInt(orig_output_type) == void_id;
    const direct_wrap = orig_input_void and pctx_types.items.len == 1;

    const bridge_input_type: zx.ir.TypeId = if (direct_wrap)
        @fromBackingInt(pctx_types.items[0])
    else blk: {
        const prefix_len: usize = if (orig_input_void) 0 else 1;
        const elems = try a.alloc(zx.ir.TypeId, prefix_len + pctx_types.items.len);

        if (!orig_input_void) elems[0] = orig_input_type;
        for (pctx_types.items, 0..) |tid, i| elems[prefix_len + i] = @fromBackingInt(tid);

        var reporter: zx.Reporter = .{};
        var types_builder: frontend.types = .{ .allocator = alloc, .reporter = &reporter, .declarations = &.{}, .items = state.types.items };
        const prev_count = state.types.items.count();

        const tuple_id = types_builder.tuple(elems) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InternalOverflow => return error.InternalOverflow,
            else => return error.InvalidSourceGraph,
        };

        state.types.items = types_builder.items;

        if (state.types.items.count() > prev_count) state.noteTypesAppended();

        break :blk tuple_id;
    };

    const bridge_stores: zx.ir.StoreTable = if (non_pctx_indices.items.len == 0)
        .{}

    else blk: {
        const n = non_pctx_indices.items.len;
        const paths = try a.alloc([]const u8, n);
        const handles = try a.alloc([]const u8, n);
        const types = try a.alloc(u32, n);
        const readable = try a.alloc(bool, n);
        const writable = try a.alloc(bool, n);

        for (non_pctx_indices.items, 0..) |src_idx, dst_idx| {
            paths[dst_idx] = stores.paths[src_idx];
            handles[dst_idx] = stores.handles[src_idx];
            types[dst_idx] = stores.types[src_idx];
            readable[dst_idx] = stores.readable[src_idx];
            writable[dst_idx] = stores.writable[src_idx];
        }

        break :blk try Callees.dupeStoreTable(alloc, paths, handles, types, readable, writable);
    };

    const bridge_rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxBuildPctxBridge", "rx_build_pctx_bridge");

    const bridge_ir = bridge_rule.executeCanonical(a, .{
        .pack_mode = false,
        .fn_id = fn_id,
        .orig_input_type = @backingInt(orig_input_type),
        .orig_output_type = @backingInt(orig_output_type),
        .orig_input_void = orig_input_void,
        .orig_output_void = orig_output_void,
        .bridge_input_type = @backingInt(bridge_input_type),
        .pctx_slot_indices = pctx_indices.items,
        .pctx_types = pctx_types.items,
        .non_pctx_slots = non_pctx_indices.items,
    }) catch |err| return Ahead.Preparation.mapFacadeError(@as(anyerror, err));

    const bridge_name = try std.fmt.allocPrint(a, "{s}::__zx_pctx_bind_{d}", .{ state.functions.files.items[fn_id], state.functions.count() });
    const store_mode: zx.ir.StoreMode = if (bridge_stores.count() != 0) .orchestration else .transaction;
    const bridge_id = try Callees.linkIr(a, state, bridge_name, bridge_input_type, orig_output_type, store_mode, bridge_stores, bridge_ir);

    if (register_context) {
        const reqs = try alloc.alloc(State.ContextReq, pctx_paths.items.len);

        for (pctx_paths.items, pctx_types.items, reqs) |path, tid, *dst| {
            dst.* = .{ .identity = try alloc.dupe(u8, path), .value_type = @fromBackingInt(tid), .default_program = null };
        }

        try state.fn_contexts.put(state.backing, bridge_id, reqs);

        try state.fn_context_meta.put(state.backing, bridge_id, .{
            .orig_input = orig_input_type,
            .wrap_kind = if (direct_wrap) .direct_wrap else .tuple_wrap,
        });
    }

    try cache.put(a, fn_id, bridge_id);

    return bridge_id;
}

fn fixupEffectDeferClones(
    state: *State,
    a: std.mem.Allocator,
    clones: anytype,
    ids: []zx.ir.FunctionId,
) State.Error!void {
    const void_type = frontend.types.scalarId(.void);
    const void_id = @backingInt(void_type);
    const bridge_rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxBuildPctxBridge", "rx_build_pctx_bridge");
    var eff_bridge_cache: std.AutoHashMapUnmanaged(u32, u32) = .empty;
    var defer_remap: std.AutoHashMapUnmanaged(u32, u32) = .empty;

    for (clones) |cl| {
        const st = state.functions.stores.items[cl.new_fn_id];

        if (st.handles.len == 0 or !std.mem.startsWith(u8, st.handles[0], "__zx_eff_defer")) continue;

        const exprs = state.functions.expressions.items[cl.new_fn_id];

        const eff_fn_id: u32 = for (exprs.kinds, exprs.lhs) |k, l| {
            if (k == .Call) break exprs.extra[l];
        } else continue;

        const eff_stores = state.functions.stores.items[eff_fn_id];

        const has_pctx = for (eff_stores.paths) |p| {
            if (std.mem.startsWith(u8, p, "$pctx.")) break true;
        } else false;

        const stores_mismatch = eff_stores.paths.len > st.paths.len or blk: {
            for (eff_stores.paths, 0..) |p, idx| {
                if (!std.mem.eql(u8, st.paths[idx], p)) break :blk true;
            }

            break :blk false;
        };

        if (!has_pctx and !stores_mismatch) continue;

        const eff_target: u32 = if (has_pctx)
            try ensureBridgeForFn(state, a, &eff_bridge_cache, eff_fn_id, false)
        else
            eff_fn_id;

        const et_stores = state.functions.stores.items[eff_target];
        const eff_in_raw = state.functions.input_types.items[eff_target];
        const eff_in_type: zx.ir.TypeId = @fromBackingInt(eff_in_raw);
        var fallback_path: ?[]const u8 = null;
        var fallback_type = void_type;

        if (et_stores.count() == 0) {
            for (st.paths, st.types) |p, t| {
                if (!std.mem.startsWith(u8, p, "$pctx.")) {
                    fallback_path = p;
                    fallback_type = @fromBackingInt(t);

                    break;
                }
            }

            if (fallback_path == null) continue;
        }

        const clean_name = try std.fmt.allocPrint(state.allocator, "{s}::__zx_eff_defer_clean_{d}", .{
            state.functions.files.items[cl.new_fn_id],
            state.functions.count(),
        });

        const clean_defer = try @import("effect_hooks.zig").buildDeferWrapperPub(
            a,
            state.allocator,
            state,
            clean_name,
            eff_in_type,
            eff_in_raw == void_id,
            eff_target,
            et_stores,
            fallback_path,
            fallback_type,
            st.handles[0],
        );

        var pctx_slots: std.ArrayList(u32) = .empty;
        var pctx_types: std.ArrayList(u32) = .empty;

        for (eff_stores.paths, eff_stores.types) |p, t| {
            if (!std.mem.startsWith(u8, p, "$pctx.")) continue;

            const slot_in_st: u32 = for (st.paths, 0..) |sp, idx| {
                if (std.mem.eql(u8, sp, p)) break @intCast(idx);
            } else return error.InvalidSourceGraph;

            try pctx_slots.append(a, slot_in_st);
            try pctx_types.append(a, t);
        }

        var non_pctx_slots: std.ArrayList(u32) = .empty;

        for (clean_defer.stores.paths) |p| {
            const slot_in_st: u32 = for (st.paths, 0..) |sp, idx| {
                if (std.mem.eql(u8, sp, p)) break @intCast(idx);
            } else return error.InvalidSourceGraph;

            try non_pctx_slots.append(a, slot_in_st);
        }

        const orig_in_raw = state.functions.input_types.items[cl.new_fn_id];
        const orig_in_type: zx.ir.TypeId = @fromBackingInt(orig_in_raw);

        const pack_ir = bridge_rule.executeCanonical(a, .{
            .pack_mode = true,
            .fn_id = clean_defer.fn_id,
            .orig_input_type = orig_in_raw,
            .orig_output_type = void_id,
            .orig_input_void = orig_in_raw == void_id,
            .orig_output_void = true,
            .bridge_input_type = eff_in_raw,
            .pctx_slot_indices = pctx_slots.items,
            .pctx_types = pctx_types.items,
            .non_pctx_slots = non_pctx_slots.items,
        }) catch |err| return Ahead.Preparation.mapFacadeError(@as(anyerror, err));

        const sync_handles = try a.dupe([]const u8, st.handles);

        sync_handles[0] = "$__zx_pctx_defer";
        const sync_stores = try Callees.dupeStoreTable(state.allocator, st.paths, sync_handles, st.types, st.readable, st.writable);
        const sync_name = try std.fmt.allocPrint(a, "{s}::__zx_pctx_defer_{d}", .{ state.functions.files.items[cl.new_fn_id], state.functions.count() });
        const sync_id = try Callees.linkIr(a, state, sync_name, orig_in_type, void_type, .orchestration, sync_stores, pack_ir);
        const dead_handles = try state.allocator.dupe([]const u8, st.handles);
        dead_handles[0] = try state.allocator.dupe(u8, "$__zx_cap_0");
        state.functions.stores.items[cl.new_fn_id].handles = dead_handles;

        try defer_remap.put(a, cl.new_fn_id, sync_id);
    }

    if (defer_remap.count() == 0) return;

    for (clones) |cl| {
        const fn_id = cl.new_fn_id;
        var exprs = state.functions.expressions.items[fn_id];
        var changed = false;

        for (exprs.kinds, exprs.lhs) |k, l| {
            if (k == .Call and defer_remap.contains(exprs.extra[l])) {
                changed = true;

                break;
            }
        }

        if (!changed) continue;

        const extra = try state.allocator.dupe(u32, exprs.extra);

        for (exprs.kinds, exprs.lhs) |k, l| {
            if (k == .Call) {
                if (defer_remap.get(extra[l])) |mapped| extra[l] = mapped;
            }
        }

        exprs.extra = extra;

        const new_id: u32 = @intCast(state.functions.count());

        try state.appendClone(fn_id, new_id, "__pctx_eff", exprs, state.functions.stores.items[fn_id]);
        try defer_remap.put(a, fn_id, new_id);
    }

    for (ids) |*slot| {
        if (defer_remap.get(@backingInt(slot.*))) |mapped| {
            slot.* = @fromBackingInt(mapped);
        }
    }
}

pub fn apply(
    state: *State,
    allocator: std.mem.Allocator,
    module: Prepare.Module,
    ids: []zx.ir.FunctionId,
    module_args: Prepare.CallInputs.Module,
    sources: []const frontend.project.Source,
    cache: ?*frontend.project.ParseCache,
) State.Error![]const Compilation.PctxProvider {
    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxPlanCapRewrite", "rx_plan_cap_rewrite");
    const Decl = std.meta.Elem(@FieldType(rule.ValueInput, "provider_decls"));
    const Unit = std.meta.Elem(@FieldType(rule.ValueInput, "task_bodies"));
    const Member = std.meta.Elem(@FieldType(Decl, "members"));
    const PctxConst = zx.facade.DerefOptional(@FieldType(Decl, "const_arg"));
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const a = arena.allocator();
    const cap_in = try Ahead.Preparation.buildCapDecls(state, a, module, Decl, Member);

    if (cap_in.decls.len == 0) return &.{};

    for (cap_in.decls) |*decl| {
        if (!decl.has_args) continue;

        if (findExpectedContextType(decl.*)) |expected_ctx| {
            decl.const_arg = try packConstArg(PctxConst, a, state, module, module_args, decl.call_idx, expected_ctx);
        }

        if (decl.const_arg == null) {
            decl.pctx_path = try std.fmt.allocPrint(a, "$pctx.{d}_{d}", .{ state.owner, decl.call_idx });
        }
    }

    const known = try Ahead.Preparation.collectKnownCapabilities(state, a, sources, cache);

    if (known.conflict) |message| {
        const location = module.calls.items(.node)[cap_in.decls[0].call_idx].location;

        return state.reject(location, "capability", message);
    }

    const edges = try Ahead.Preparation.collectCallEdges(state, a);
    const views = try Ahead.Preparation.packPlanViews(a, module.plan, Unit);
    const fn_view = state.functions.view();
    const Funcs = @FieldType(rule.ValueInput, "functions");
    var funcs: Funcs = undefined;
    var ext_funcs: @FieldType(Funcs, "external") = undefined;

    zx.ir.FunctionTable.bind(Funcs, &funcs, &ext_funcs, &fn_view);

    const res = rule.executeCanonical(a, .{
        .root = .{ .first = module.plan.root.first, .count = module.plan.root.count },
        .kinds = module.plan.kinds,
        .items = module.plan.items,
        .task_bodies = views.tasks,
        .group_bodies = views.groups,
        .selection_case_starts = views.sel_starts,
        .selection_case_counts = views.sel_counts,
        .case_bodies = views.cases,
        .call_fn_ids = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(ids)),
        .call_rewritable = cap_in.rewritable,
        .call_provider_scopes = cap_in.scopes,
        .provider_decls = cap_in.decls,
        .known_capabilities = known.caps,
        .extra_known_capabilities = null,
        .known_capability_methods = known.methods,
        .extra_known_capability_methods = null,
        .native_cap_sources = known.native_sources,
        .types = zx.ir.TypeTable.borrow(@FieldType(rule.ValueInput, "types"), state.types.items.view()),
        .functions = funcs,
        .fn_symbols = zx.columns.slice(@FieldType(rule.ValueInput, "fn_symbols"), fn_view.symbols),
        .fn_stores = zx.columns.slice(@FieldType(rule.ValueInput, "fn_stores"), fn_view.stores),
        .fn_expressions = zx.columns.slice(@FieldType(rule.ValueInput, "fn_expressions"), fn_view.expressions),
        .fn_controls = zx.columns.slice(@FieldType(rule.ValueInput, "fn_controls"), fn_view.control),
        .fn_inputs = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(state.functions.input_types.items)),
        .fn_outputs = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(state.functions.output_types.items)),
        .fn_files = state.functions.files.items,
        .fn_externals = state.functions.externals.items,
        .ext_exports = state.functions.external.exports.items,
        .fn_callee_starts = edges.starts,
        .fn_callee_counts = edges.counts,
        .fn_callee_ids = edges.ids,
    }) catch |err| return switch (@as(anyerror, err)) {
        error.OutOfMemory => error.OutOfMemory,
        error.IntegerOverflow, error.Overflow, error.TableFull => error.InternalOverflow,
        else => unreachable,
    };

    if (!res.ok) return state.reject(module.calls.items(.node)[res.error_call_idx].location, try state.allocator.dupe(u8, res.error_code), res.error_message);

    const alloc = state.allocator;
    const added = res.added_types;

    if (added.kinds.len != 0) {
        const dupeStrings = @import("listeners.zig").dupeStrings;

        try state.types.items.appendDelta(alloc, .{
            .kinds = added.kinds,
            .first = added.first,
            .second = added.second,
            .labels = try dupeStrings(alloc, added.labels),
            .children = added.children,
            .field_types = added.field_types,
            .field_names = try dupeStrings(alloc, added.field_names),
            .names = try dupeStrings(alloc, added.names),
        });

        state.noteTypesAppended();
    }

    for (res.clones) |cl| {
        const s = cl.stores;
        const stores = try Callees.dupeStoreTable(alloc, s.paths, s.handles, s.types, s.readable, s.writable);
        var exprs = state.functions.expressions.items[cl.orig_fn_id];

        exprs.lhs = try alloc.dupe(u32, cl.lhs);
        exprs.rhs = try alloc.dupe(u32, cl.rhs);
        exprs.extra = try alloc.dupe(u32, cl.extra);

        if (cl.inlined) |inl| {
            const KindElem = std.meta.Elem(@TypeOf(exprs.kinds));
            const kinds = try alloc.alloc(KindElem, inl.kinds.len);

            for (inl.kinds, kinds) |k, *dst| dst.* = @fromBackingInt(@backingInt(k));

            exprs.kinds = kinds;
            exprs.types = try alloc.dupe(u32, inl.types);
            exprs.spans = try alloc.dupe(u64, inl.spans);
            exprs.strings = try @import("listeners.zig").dupeStrings(alloc, inl.strings);
        } else if (cl.expr_types) |types| {
            exprs.types = try alloc.dupe(u32, types);
        }

        try state.appendClone(cl.orig_fn_id, cl.new_fn_id, "__cap", exprs, stores);

        if (cl.inlined) |inl| {
            try cloneInlinedControl(alloc, inl.control, &state.functions.control.items[cl.new_fn_id]);
        }

        if (cl.symbol_types) |types| state.functions.symbols.items[cl.new_fn_id].types = try alloc.dupe(u32, types);
    }

    for (res.rewrites) |rw| ids[rw.call_idx] = @fromBackingInt(rw.new_fn_id);
    try fixupEffectDeferClones(state, a, res.clones, ids);

    for (res.binding_events) |ev| {
        const src = module.calls.items(.dispatch)[ev.call_idx].?.provider_with_source.?;

        try state.provider_bindings.append(alloc, .{
            .capability = try alloc.dupe(u8, ev.capability),
            .provider = try alloc.dupe(u8, state.graph.modules.items(.path)[src]),
            .scope_depth = ev.scope_depth,
            .args = try alloc.dupe(u8, ev.args_text),
        });
    }

    var bridge_cache: std.AutoHashMapUnmanaged(u32, u32) = .empty;

    for (0..module.calls.len) |c| {
        if (!cap_in.rewritable[c]) continue;

        const fn_id = @backingInt(ids[c]);
        const new_id = try ensureBridgeForFn(state, a, &bridge_cache, fn_id, true);

        ids[c] = @fromBackingInt(new_id);
    }

    const out_pctx = try alloc.alloc(Compilation.PctxProvider, res.pctx_providers.len);

    for (res.pctx_providers, out_pctx) |pp, *dst| {
        ids[pp.call_idx] = @fromBackingInt(try Callees.providerIdentityFn(state, @fromBackingInt(pp.value_type)));

        dst.* = .{
            .call_idx = pp.call_idx,
            .identity = try alloc.dupe(u8, pp.identity),
            .value_type = @fromBackingInt(pp.value_type),
        };
    }

    return out_pctx;
}
