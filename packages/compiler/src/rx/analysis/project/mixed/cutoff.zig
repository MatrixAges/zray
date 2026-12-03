const std = @import("std");
const State = @import("state.zig");
const history = @import("../history.zig");
const H = @import("cutoff_hash.zig");
const Fn = @import("cutoff_fn.zig");

pub fn interfaceDigest(state: *const State, index: usize) [32]u8 {
    var h = std.crypto.hash.Blake3.init(.{});
    const present = state.finished.present[index];

    h.update(&.{@intFromBool(present)});

    if (present) {
        const types, const surf = .{ state.types.items.view(), state.finished.surfaces[index] };

        H.hashType(&h, types, @backingInt(surf.input_type), 0);
        H.hashType(&h, types, @backingInt(surf.output_type), 0);
        Fn.hashU64(&h, surf.exports.len);

        for (surf.exports) |e| { Fn.hashSlice(&h, e.name); H.hashType(&h, types, @backingInt(e.type_id), 0); }

        Fn.hashU64(&h, surf.constant_exports.len);

        for (surf.constant_exports) |c| { Fn.hashSlice(&h, c.name); H.hashType(&h, types, @backingInt(c.type_id), 0); H.hashConstant(&h, c.value); }

        Fn.hashU64(&h, surf.store_initializers.len);

        for (surf.store_initializers) |s| { Fn.hashSlice(&h, s.identity); Fn.hashU64(&h, s.schema_version); Fn.hashFnSig(&h, state, @backingInt(s.function)); }
        Fn.hashU64(&h, surf.members.len);

        for (surf.members) |m| {
            Fn.hashSlice(&h, m.namespace orelse "");
            Fn.hashSlice(&h, m.name);
            Fn.hashU64(&h, if (m.intrinsic) |op| @backingInt(op) else std.math.maxInt(u64));
            if (m.input_type) |t| H.hashType(&h, types, @backingInt(t), 0);
            if (m.output_type) |t| H.hashType(&h, types, @backingInt(t), 0);
        }

        if (state.finished.functions[index]) |fid| { h.update(&.{1}); Fn.hashFnSig(&h, state, fid); } else h.update(&.{0});
    }

    var out: [32]u8 = undefined;

    h.final(&out);

    return out;
}

pub fn recordReplay(r: anytype, state: *const State, prev: *const history.Retained, first: usize, end_pos: usize) void {
    if (!r.cutoff_enabled or end_pos <= first) return;

    const t0, const t1 = .{ r.boundaries[first].words[0], r.boundaries[end_pos].words[0] };

    for (t0..t1) |t| r.local_to_global_type[t] = @intCast(t);

    const f0, const f1 = .{ r.boundaries[first].words[history.Checkpoint.function_slot], r.boundaries[end_pos].words[history.Checkpoint.function_slot] };

    for (f0..f1) |f| r.local_to_global_func[f] = @intCast(f);

    for (state.graph.order[first..end_pos]) |idx| {
        r.interface_digests[idx] = prev.interface_digests[idx];
        r.interface_changed[idx] = false;
    }
}
