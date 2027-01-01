const std = @import("std");
const zx = @import("zx");
const frontend = @import("frontend");
const State = @import("state.zig");
const Prepare = @import("../prepare.zig");
const Ahead = @import("ahead.zig");
const Compilation = @import("../../module_compile.zig");
const Expression = @import("../../expression.zig");
const Callees = @import("zx.zig").Callees;

fn compileProviderArg(
    comptime RawArgField: type,
    a: std.mem.Allocator,
    state: *State,
    module: Prepare.Module,
    module_args: Prepare.CallInputs.Module,
    call_idx: u32,
    expected_ctx: u32,
    compiled_slot: *?Expression.Result,
) State.Error!RawArgField {
    const parsed = Prepare.CallInputs.input(module_args, call_idx) orelse return null;
    const attr = module.calls.items(.dispatch)[call_idx].?.provider_args orelse return null;
    const prev_types = state.types.items.count();

    compiled_slot.* = try Expression.compileParsed(a, parsed, attr.*, .{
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

    if (state.types.items.count() > prev_types) state.noteTypesAppended();
    if (compiled_slot.*.?.value != .ir) return null;

    const ir = compiled_slot.*.?.value.ir;
    const RawArgProgram = zx.facade.DerefOptional(RawArgField);
    const RawCtrl = zx.facade.DerefOne(@FieldType(RawArgProgram, "control"));
    const RawExprs = zx.facade.DerefOne(@FieldType(RawArgProgram, "expressions"));
    const raw_ctrl = try a.create(RawCtrl);

    raw_ctrl.* = .{
        .block_first = ir.body.control.block_first,
        .block_count = ir.body.control.block_count,
        .statement_kinds = zx.columns.slice(@FieldType(RawCtrl, "statement_kinds"), ir.body.control.statement_kinds),
        .statement_payloads = ir.body.control.statement_payloads,
        .results = ir.body.control.results,
    };

    const raw_exprs = try a.create(RawExprs);

    raw_exprs.* = zx.columns.view(RawExprs, ir.expressions);

    const raw_arg = try a.create(RawArgProgram);

    raw_arg.* = .{
        .root = if (ir.body.root) |r| @backingInt(r) else null,
        .control = zx.facade.ref(@FieldType(RawArgProgram, "control"), raw_ctrl),
        .expressions = zx.facade.ref(@FieldType(RawArgProgram, "expressions"), raw_exprs),
    };

    return zx.facade.ref(RawArgField, raw_arg);
}

pub fn checkZxEntry(state: *State, allocator: std.mem.Allocator, entry_fn: ?zx.ir.FunctionId) State.Error!void {
    if (entry_fn == null or state.definitions.len == 0) return;

    var ids = [_]zx.ir.FunctionId{entry_fn.?};

    _ = try apply(state, allocator, null, &ids, .{}, &.{}, null, true);
}

pub fn apply(
    state: *State,
    allocator: std.mem.Allocator,
    module: ?Prepare.Module,
    ids: []zx.ir.FunctionId,
    module_args: Prepare.CallInputs.Module,
    sources: []const frontend.project.Source,
    cache: ?*frontend.project.ParseCache,
    is_root: bool,
) State.Error![]const Compilation.PctxProvider {
    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxPlanCapRewrite", "rx_plan_cap_rewrite");
    const expected_rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxExpectedCapContexts", "rx_expected_cap_contexts");
    const Decl = std.meta.Elem(@FieldType(rule.ValueInput, "provider_decls"));
    const RefDecl = std.meta.Elem(@typeInfo(@FieldType(rule.ValueInput, "ref_decls")).optional.child);
    const ScopedRef = std.meta.Elem(@typeInfo(@FieldType(rule.ValueInput, "scoped_refs")).optional.child);
    const Unit = std.meta.Elem(@FieldType(rule.ValueInput, "task_bodies"));
    const Member = std.meta.Elem(@FieldType(Decl, "members"));
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const a = arena.allocator();
    const cap_in = if (module) |m| try Ahead.Preparation.buildCapDecls(state, a, m, Decl, Member) else null;
    const decls: []Decl = if (cap_in) |ci| ci.decls else &.{};
    var ref_decls: std.ArrayList(RefDecl) = .empty;

    if (module) |m| for (0..m.calls.len) |c| {
        const d = m.calls.items(.dispatch)[c] orelse continue;
        const ref_id = d.provider_ref orelse continue;

        try ref_decls.append(a, .{
            .call_idx = @intCast(c),
            .ref_identity = ref_id,
            .ref_name = d.provider_ref_name orelse ref_id,
            .pctx_path = try std.fmt.allocPrint(a, "{s}ref_{d}_{d}", .{ zx.ir.StoreTable.pctx_prefix, state.owner, c }),
            .value_type = @backingInt(d.provider_ref_type.?),
            .provider_tag = switch (d.provider_ref_mode) {
                .value => "ref:value",
                .args => "ref:args",
                .init => "ref:init",
                .none => "",
            },
            .args_text = d.provider_arg_text orelse "",
            .sync = d.provider_ref_sync,
        });
    };

    var scoped_refs: std.ArrayList(ScopedRef) = .empty;

    for (state.definitions) |def| for (def.refs) |rf| if (!rf.has_global_init) {
        try scoped_refs.append(a, .{ .identity = rf.identity, .name = rf.name, .value_type = @backingInt(rf.value_type.?) });
    };

    if (decls.len == 0 and ref_decls.items.len == 0 and (!is_root or scoped_refs.items.len == 0)) return &.{};

    const compiled_args = try a.alloc(?Expression.Result, decls.len);

    @memset(compiled_args, null);
    defer for (compiled_args) |*opt| if (opt.*) |*c| c.deinit();

    if (decls.len != 0) {
        const expected_res = expected_rule.executeCanonical(a, .{ .decls = decls }) catch |err| return Ahead.Preparation.mapFacadeError(@as(anyerror, err));

        for (decls, expected_res.expected, compiled_args) |*decl, expected_opt, *compiled_slot| {
            if (!decl.has_args) continue;

            const expected_ctx = expected_opt orelse continue;

            decl.raw_arg = try compileProviderArg(@FieldType(Decl, "raw_arg"), a, state, module.?, module_args, decl.call_idx, expected_ctx, compiled_slot);
        }
    }

    const known = if (decls.len != 0) try Ahead.Preparation.collectKnownCapabilities(state, a, sources, cache) else null;

    if (known) |k| if (k.conflict) |message| return state.reject(module.?.calls.items(.node)[decls[0].call_idx].location, "capability", message);

    const edges = try Ahead.Preparation.collectCallEdges(state, a);
    const views = if (module) |m| try Ahead.Preparation.packPlanViews(a, m.plan, Unit) else null;
    const fn_view = state.functions.view();
    const Funcs = @FieldType(rule.ValueInput, "functions");
    var funcs: Funcs = undefined;
    var ext_funcs: @FieldType(Funcs, "external") = undefined;

    zx.ir.FunctionTable.bind(Funcs, &funcs, &ext_funcs, &fn_view);

    const res = rule.executeCanonical(a, .{
        .owner = @as(u32, @intCast(state.owner)),
        .root = if (module) |m| .{ .first = m.plan.root.first, .count = m.plan.root.count } else .{ .first = 0, .count = 1 },
        .kinds = if (module) |m| m.plan.kinds else &.{.Call},
        .items = if (module) |m| m.plan.items else &.{0},
        .task_bodies = if (views) |v| v.tasks else &.{},
        .group_bodies = if (views) |v| v.groups else &.{},
        .selection_case_starts = if (views) |v| v.sel_starts else &.{},
        .selection_case_counts = if (views) |v| v.sel_counts else &.{},
        .case_bodies = if (views) |v| v.cases else &.{},
        .call_fn_ids = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(ids)),
        .call_rewritable = if (cap_in) |ci| ci.rewritable else &.{true},
        .call_provider_scopes = if (cap_in) |ci| ci.scopes else &.{0},
        .provider_decls = decls,
        .ref_decls = ref_decls.items,
        .scoped_refs = scoped_refs.items,
        .is_root = is_root,
        .known_capabilities = if (known) |k| k.caps else &.{},
        .extra_known_capabilities = null,
        .known_capability_methods = if (known) |k| k.methods else &.{},
        .extra_known_capability_methods = null,
        .native_cap_sources = if (known) |k| k.native_sources else &.{},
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
        .effect_fn_ids = state.effect_fn_ids.items,
    }) catch |err| return Ahead.Preparation.mapFacadeError(@as(anyerror, err));

    if (!res.ok) return state.reject(if (module) |m| m.calls.items(.node)[res.error_call_idx].location else .{ .offset = 0, .line = 1, .column = 1 }, try state.allocator.dupe(u8, res.error_code), res.error_message);

    const mod = module orelse return &.{};
    const alloc = state.allocator;
    const dupeStrings = @import("listeners.zig").dupeStrings;
    const added = res.added_types;

    if (added.kinds.len != 0) {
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

    for (res.entries) |entry| {
        if (entry.clone) |cl| {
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
                exprs.strings = try dupeStrings(alloc, inl.strings);
            } else if (cl.expr_types) |types| {
                exprs.types = try alloc.dupe(u32, types);
            }

            std.debug.assert(cl.new_fn_id == state.functions.count());

            try state.appendClone(cl.orig_fn_id, cl.new_fn_id, "__cap", exprs, stores);

            if (cl.inlined) |inl| {
                const ctrl = if (@typeInfo(@TypeOf(inl.control)) == .pointer) inl.control.* else inl.control;

                state.functions.control.items[cl.new_fn_id] = try zx.ir.ControlTable.dupe(ctrl, alloc);
            }

            if (cl.symbol_types) |types| state.functions.symbols.items[cl.new_fn_id].types = try alloc.dupe(u32, types);
        } else if (entry.synth) |sy| {
            const s = sy.stores;
            const stores = try Callees.dupeStoreTable(alloc, s.paths, s.handles, s.types, s.readable, s.writable);
            const linked_id = try Callees.linkIr(a, state, sy.file_name, @fromBackingInt(sy.input_type), @fromBackingInt(sy.output_type), if (sy.orchestration) .orchestration else .transaction, stores, sy);

            std.debug.assert(linked_id == sy.new_fn_id);

            if (sy.context_meta) |cm| {
                const reqs = try alloc.alloc(State.ContextReq, cm.paths.len);

                for (cm.paths, cm.types, reqs) |path, tid, *dst| {
                    dst.* = .{
                        .identity = try alloc.dupe(u8, path),
                        .value_type = @fromBackingInt(tid),
                        .default_program = null,
                    };
                }

                try state.fn_contexts.put(state.backing, linked_id, reqs);

                try state.fn_context_meta.put(state.backing, linked_id, .{
                    .orig_input = @fromBackingInt(cm.orig_input_type),
                    .wrap_kind = if (cm.direct_wrap) .direct_wrap else .tuple_wrap,
                });
            }
        }
    }

    for (res.rewrites) |rw| ids[rw.call_idx] = @fromBackingInt(rw.new_fn_id);

    for (res.binding_events) |ev| {
        const prov_str = if (ev.provider_override) |po|
            po

        else blk: {
            const src = mod.calls.items(.dispatch)[ev.call_idx].?.provider_with_source.?;

            break :blk state.graph.modules.items(.path)[src];
        };

        try state.provider_bindings.append(alloc, .{
            .capability = try alloc.dupe(u8, ev.capability),
            .provider = try alloc.dupe(u8, prov_str),
            .scope_depth = ev.scope_depth,
            .args = try alloc.dupe(u8, ev.args_text),
        });
    }

    const out_pctx = try alloc.alloc(Compilation.PctxProvider, res.pctx_providers.len);

    for (res.pctx_providers, out_pctx) |pp, *dst| {
        if (mod.calls.items(.dispatch)[pp.call_idx].?.provider_ref == null) {
            ids[pp.call_idx] = @fromBackingInt(try Callees.providerIdentityFn(state, @fromBackingInt(pp.value_type)));
        }

        dst.* = .{
            .call_idx = pp.call_idx,
            .identity = try alloc.dupe(u8, pp.identity),
            .value_type = @fromBackingInt(pp.value_type),
        };
    }

    return out_pctx;
}
