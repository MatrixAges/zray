const std = @import("std");
const zx = @import("zx");
const frontend = @import("frontend");
const State = @import("state.zig");
const Prepare = @import("../prepare.zig");
const Ahead = @import("ahead.zig");

pub fn apply(state: *State, allocator: std.mem.Allocator, module: Prepare.Module, ids: []zx.ir.FunctionId, sources: []const frontend.project.Source, cache: ?*frontend.project.ParseCache) State.Error!void {
    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxPlanCapRewrite", "rx_plan_cap_rewrite");
    const Decl = std.meta.Elem(@FieldType(rule.ValueInput, "provider_decls"));
    const Unit = std.meta.Elem(@FieldType(rule.ValueInput, "task_bodies"));
    const Member = std.meta.Elem(@FieldType(Decl, "members"));
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const a = arena.allocator();
    const cap_in = try Ahead.Preparation.buildCapDecls(state, a, module, Decl, Member);

    if (cap_in.decls.len == 0) return;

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
        const stores = try @import("zx.zig").Callees.dupeStoreTable(alloc, s.paths, s.handles, s.types, s.readable, s.writable);
        var exprs = state.functions.expressions.items[cl.orig_fn_id];

        exprs.lhs = try alloc.dupe(u32, cl.lhs);
        exprs.rhs = try alloc.dupe(u32, cl.rhs);
        exprs.extra = try alloc.dupe(u32, cl.extra);

        if (cl.expr_types) |types| exprs.types = try alloc.dupe(u32, types);
        try state.appendClone(cl.orig_fn_id, cl.new_fn_id, "__cap", exprs, stores);
        if (cl.symbol_types) |types| state.functions.symbols.items[cl.new_fn_id].types = try alloc.dupe(u32, types);
    }

    for (res.rewrites) |rw| ids[rw.call_idx] = @fromBackingInt(rw.new_fn_id);

    for (res.binding_events) |ev| {
        const src = module.calls.items(.dispatch)[ev.call_idx].?.provider_with_source.?;

        try state.provider_bindings.append(alloc, .{
            .capability = try alloc.dupe(u8, ev.capability),
            .provider = try alloc.dupe(u8, state.graph.modules.items(.path)[src]),
            .scope_depth = ev.scope_depth,
        });
    }
}
