const std = @import("std");
const State = @import("state.zig");
const history = @import("../history.zig");
const Check = @import("relocate_check.zig");

pub fn canReuseGreen(r: anytype, state: *const State, pos: usize) bool {
    const prev = r.previous orelse return false;
    const prefix = r.prefix orelse return false;
    const graph = &state.graph;
    const index = graph.order[pos];

    if (index == graph.entry or graph.modules.items(.compiled_dependency)[index] or index >= graph.sources.rx_end) return false;

    const edges = prefix.dependencies;

    for (edges.targets[edges.starts[index]..edges.ends[index]]) |dep| if (r.interface_changed[dep]) return false;

    if (!prev.finished.present[index] or !prev.digests.present[index] or !r.digests.present[index]) return false;
    if (!std.mem.eql(u8, prev.digests.data[index * 32 ..][0..32], r.digests.data[index * 32 ..][0..32])) return false;

    if (index >= graph.sources.zx_count) {
        const ps = prev.derived.dependencies.sources;

        if (index < ps.zx_count or index >= ps.rx_end or prefix.history.signatures != null) return false;
    }

    const bw0, const bw1 = .{ prev.boundaries[pos].words, prev.boundaries[pos + 1].words };
    const slot = history.Checkpoint.function_slot;

    if (bw0[slot + 1] != state.native_modules.count() or bw1[slot + 1] != bw0[slot + 1]) return false;
    if (bw0[slot + 2] != state.initializers.items.len or bw1[slot + 2] != bw0[slot + 2]) return false;
    if (bw0[slot + 3] != state.libraries.count() or bw1[slot + 3] != bw0[slot + 3]) return false;

    const t0, const t1 = .{ bw0[0], bw1[0] };
    const o0, const o1 = .{ bw0[history.Checkpoint.type_count], bw1[history.Checkpoint.type_count] };
    const f0, const f1 = .{ bw0[slot], bw1[slot] };

    if (t1 > r.local_to_global_type.len or f1 > r.local_to_global_func.len) return false;

    return Check.allMapped(r, state, prev, index, t0, t1, o0, o1, f0, f1);
}
