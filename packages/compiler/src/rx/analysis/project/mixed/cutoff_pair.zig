const std = @import("std");
const ir = @import("zx").ir;
const State = @import("state.zig");
const Cutoff = @import("cutoff.zig");

pub fn onAnalyzed(r: anytype, state: *const State, index: usize) void {
    const digest = Cutoff.interfaceDigest(state, index);
    r.interface_digests[index] = digest;

    const prev = if (r.cutoff_enabled) r.previous else null;

    if (prev == null or !std.mem.eql(u8, &prev.?.interface_digests[index], &digest)) {
        r.interface_changed[index] = true;

        return;
    }

    r.interface_changed[index] = false;

    if (!state.finished.present[index] or !prev.?.finished.present[index]) return;

    const old_s, const new_s = .{ prev.?.finished.surfaces[index], state.finished.surfaces[index] };
    const ot, const nt = .{ prev.?.types, state.types.items.view() };

    pairType(r, ot, nt, @backingInt(old_s.input_type), @backingInt(new_s.input_type));
    pairType(r, ot, nt, @backingInt(old_s.output_type), @backingInt(new_s.output_type));

    for (old_s.exports, new_s.exports) |o, n| pairType(r, ot, nt, @backingInt(o.type_id), @backingInt(n.type_id));
    for (old_s.constant_exports, new_s.constant_exports) |o, n| pairType(r, ot, nt, @backingInt(o.type_id), @backingInt(n.type_id));
    for (old_s.store_initializers, new_s.store_initializers) |o, n| pairFn(r, @backingInt(o.function), @backingInt(n.function));

    for (old_s.members, new_s.members) |o, n| {
        if (o.id != null and n.id != null) pairFn(r, @backingInt(o.id.?), @backingInt(n.id.?));
        if (o.input_type != null and n.input_type != null) pairType(r, ot, nt, @backingInt(o.input_type.?), @backingInt(n.input_type.?));
        if (o.output_type != null and n.output_type != null) pairType(r, ot, nt, @backingInt(o.output_type.?), @backingInt(n.output_type.?));
    }

    if (prev.?.finished.functions[index]) |of| if (state.finished.functions[index]) |nf| pairFn(r, of, nf);
}

fn pairFn(r: anytype, old_id: u32, new_id: u32) void { if (old_id < r.local_to_global_func.len) r.local_to_global_func[old_id] = new_id; }

fn pairType(r: anytype, ot: ir.TypeTable, nt: ir.TypeTable, old_id: u32, new_id: u32) void {
    if (old_id >= r.local_to_global_type.len or old_id >= ot.count() or new_id >= nt.count() or r.local_to_global_type[old_id] == new_id) return;

    r.local_to_global_type[old_id] = new_id;

    const ov, const nv = .{ ot.at(old_id), nt.at(new_id) };

    if (std.meta.activeTag(ov) != std.meta.activeTag(nv)) return;

    switch (ov) {
        .optional => |oc| pairType(r, ot, nt, @backingInt(oc), @backingInt(nv.optional)),
        .list => |oc| pairType(r, ot, nt, @backingInt(oc), @backingInt(nv.list)),
        .task => |t| { pairType(r, ot, nt, @backingInt(t.result), @backingInt(nv.task.result)); pairType(r, ot, nt, @backingInt(t.errors), @backingInt(nv.task.errors)); },
        .tuple => |t| for (t.values[0..t.len], nv.tuple.values[0..nv.tuple.len]) |oc, nc| pairType(r, ot, nt, oc, nc),
        .object => |o| for (o.types, nv.object.types) |oc, nc| pairType(r, ot, nt, oc, nc),
        .tagged_union => |u| for (u.variants.types, nv.tagged_union.variants.types) |oc, nc| pairType(r, ot, nt, oc, nc),
        else => {},
    }
}
