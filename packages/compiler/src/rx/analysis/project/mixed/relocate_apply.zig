const std = @import("std");
const State = @import("state.zig");
const history = @import("../history.zig");
const R = @import("relocate_ir.zig");
const Extra = @import("relocate_ir_extra.zig");
const Surf = @import("relocate_surf.zig");

pub fn applyModule(r: anytype, state: *State, pos: usize) std.mem.Allocator.Error!void {
    const prev = r.previous.?;
    const idx = state.graph.order[pos];
    const bw0, const bw1 = .{ prev.boundaries[pos].words, prev.boundaries[pos + 1].words };
    const slot = history.Checkpoint.function_slot;
    const t0, const t1 = .{ bw0[0], bw1[0] };
    const o0, const o1 = .{ bw0[history.Checkpoint.type_count], bw1[history.Checkpoint.type_count] };
    const f0, const f1 = .{ bw0[slot], bw1[slot] };
    const alloc = state.allocator;

    for (t0..t1) |gid| r.local_to_global_type[gid] = try R.appendType(r, alloc, &state.types.items, prev.types, gid);

    for (o0..o1) |oid| {
        var item = prev.origins.at(oid);
        item.type_id = @fromBackingInt(R.mapType(r, @backingInt(item.type_id)));

        try state.types.origins.items.append(alloc, item);
    }

    const before_f = state.functions.count();

    for (f0..f1) |fid| r.local_to_global_func[fid] = @intCast(before_f + (fid - f0));

    for (f0..f1) |fid| {
        var f = prev.functions.at(fid);

        f.input_type = @fromBackingInt(R.mapType(r, @backingInt(f.input_type)));
        f.output_type = @fromBackingInt(R.mapType(r, @backingInt(f.output_type)));
        f.symbols = try R.remapSymbols(r, alloc, f.symbols);
        f.expressions = try Extra.remapExprs(r, alloc, f.expressions);
        f.contracts = try Extra.remapContracts(r, alloc, f.contracts);
        f.stores = try Extra.remapStores(r, alloc, f.stores);

        try state.functions.append(alloc, f);
    }

    if (state.verified == before_f) state.verified = state.functions.count();

    state.finished.surfaces[idx] = try Surf.remapSurface(r, alloc, prev.finished.surfaces[idx]);
    state.finished.functions[idx] = if (prev.finished.functions[idx]) |fid| R.mapFn(r, fid) else null;
    state.finished.present[idx] = true;
    r.interface_digests[idx] = prev.interface_digests[idx];
    r.interface_changed[idx] = false;
    r.record.?.reused += 1;
}
