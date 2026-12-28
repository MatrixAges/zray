const std = @import("std");
const zx = @import("zx");
const State = @import("state.zig");
const Prepare = @import("../prepare.zig");
const Ahead = @import("ahead.zig");

pub fn apply(state: *State, allocator: std.mem.Allocator, module: Prepare.Module, ids: []zx.ir.FunctionId, is_root: bool) State.Error!void {
    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxPlanRootRewrite", "rx_plan_root_rewrite");
    const Decl, const Prov, const Unit = .{ std.meta.Elem(@FieldType(rule.ValueInput, "all_roots")), std.meta.Elem(@FieldType(rule.ValueInput, "provider_decls")), std.meta.Elem(@FieldType(rule.ValueInput, "task_bodies")) };
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const a = arena.allocator();
    const edges, const views, const fs, const pk = .{ try Ahead.Preparation.collectCallEdges(state, a), try Ahead.Preparation.packPlanViews(a, module.plan, Unit), try Ahead.Preparation.collectStoreSlots(state, a), try Ahead.Preparation.packRootInputs(state, a, module, Decl, Prov) };

    const res = rule.executeCanonical(a, .{
        .root = .{ .first = module.plan.root.first, .count = module.plan.root.count },
        .is_root = is_root,
        .kinds = module.plan.kinds,
        .items = module.plan.items,
        .task_bodies = views.tasks,
        .group_bodies = views.groups,
        .selection_case_starts = views.sel_starts,
        .selection_case_counts = views.sel_counts,
        .case_bodies = views.cases,
        .call_fn_ids = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(ids)),
        .call_provider_flags = pk.flags,
        .call_provider_scopes = pk.scopes,
        .call_getter_starts = pk.g_starts,
        .call_getter_counts = pk.g_counts,
        .call_getter_paths = pk.g_paths,
        .provider_decls = pk.provs,
        .all_roots = pk.roots,
        .fn_externals = state.functions.externals.items,
        .fn_callee_starts = edges.starts,
        .fn_callee_counts = edges.counts,
        .fn_callee_ids = edges.ids,
        .fn_store_starts = fs.starts,
        .fn_store_counts = fs.counts,
        .fn_store_paths = fs.paths,
        .fn_store_handles = fs.handles,
    }) catch |err| return switch (@as(anyerror, err)) {
        error.OutOfMemory => error.OutOfMemory,
        error.IntegerOverflow, error.Overflow, error.TableFull => error.InternalOverflow,
        else => unreachable,
    };

    if (!res.ok) return state.reject(module.calls.items(.node)[res.error_call_idx].location, try state.allocator.dupe(u8, res.error_code), res.error_message);
    for (res.needed_inits) |ni| try state.ensureRootInitializer(ni.base_identity, ni.scoped_identity);
    for (res.clones) |cl| try state.cloneFunctionWithRemap(cl.orig_fn_id, cl.new_fn_id, cl.remap_old, cl.remap_new, cl.store_old, cl.store_new);
    for (res.rewrites) |rw| ids[rw.call_idx] = @fromBackingInt(rw.new_fn_id);
    for (res.getter_rewrites) |gr| try state.rewriteCallGetter(&module.calls.items(.getters)[gr.call_idx], gr.getter_idx, gr.new_path);
}
