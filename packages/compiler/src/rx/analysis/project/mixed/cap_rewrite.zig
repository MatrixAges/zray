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
        .provider_decls = cap_in.decls,
        .known_capabilities = known.caps,
        .extra_known_capabilities = null,
        .native_cap_sources = known.native_sources,
        .fn_stores = zx.columns.slice(@FieldType(rule.ValueInput, "fn_stores"), state.functions.view().stores),
        .fn_expressions = zx.columns.slice(@FieldType(rule.ValueInput, "fn_expressions"), state.functions.view().expressions),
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

    for (res.clones) |cl| {
        const alloc = state.allocator;
        const s = cl.stores;
        const stores = try @import("zx.zig").Callees.dupeStoreTable(alloc, s.paths, s.handles, s.types, s.readable, s.writable);
        var exprs = state.functions.expressions.items[cl.orig_fn_id];

        exprs.lhs = try alloc.dupe(u32, cl.lhs);
        exprs.rhs = try alloc.dupe(u32, cl.rhs);
        exprs.extra = try alloc.dupe(u32, cl.extra);

        try state.appendClone(cl.orig_fn_id, cl.new_fn_id, "__cap", exprs, stores);
    }

    for (res.rewrites) |rw| ids[rw.call_idx] = @fromBackingInt(rw.new_fn_id);
}
