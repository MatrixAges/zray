const std = @import("std");
const ir = @import("zx").ir;
const State = @import("state.zig");
const history = @import("../history.zig");
const Surf = @import("relocate_check_surf.zig");

pub const no_map: u32 = std.math.maxInt(u32);

pub fn okType(r: anytype, id: u32, t0: usize, t1: usize) bool { return id < t1 and (id >= t0 or (id < r.local_to_global_type.len and r.local_to_global_type[id] != no_map)); }

pub fn okFn(r: anytype, id: u32, f0: usize, f1: usize) bool { return id < f1 and (id >= f0 or (id < r.local_to_global_func.len and r.local_to_global_func[id] != no_map)); }

pub fn okBody(r: anytype, syms: ir.SymbolTable, exprs: ir.ExpressionTable, ctrs: ir.ContractTable, stores: []const u32, t0: usize, t1: usize, f0: usize, f1: usize) bool {
    for (syms.types) |t| if (!okType(r, t, t0, t1)) return false;
    for (exprs.types) |t| if (!okType(r, t, t0, t1)) return false;
    for (0..exprs.count()) |i| if (exprs.callee(i)) |c| if (!okFn(r, @backingInt(c), f0, f1)) return false;
    for (stores) |t| if (!okType(r, t, t0, t1)) return false;
    for (ctrs.symbols, ctrs.expressions) |cs, ce| if (!okBody(r, cs.*, ce.*, .{}, &.{}, t0, t1, f0, f1)) return false;

    return true;
}

pub fn allMapped(r: anytype, state: *const State, prev: *const history.Retained, idx: usize, t0: usize, t1: usize, o0: usize, o1: usize, f0: usize, f1: usize) bool {
    for (t0..t1) |tid| {
        switch (prev.types.at(tid)) {
            .optional => |c| if (!okType(r, @backingInt(c), t0, tid)) return false,
            .list => |c| if (!okType(r, @backingInt(c), t0, tid)) return false,
            .task => |t| if (!okType(r, @backingInt(t.result), t0, tid) or !okType(r, @backingInt(t.errors), t0, tid)) return false,
            .tuple => |t| for (t.values[0..t.len]) |c| if (!okType(r, c, t0, tid)) return false,
            .object => |o| for (o.types) |c| if (!okType(r, c, t0, tid)) return false,
            .tagged_union => |u| for (u.variants.types) |c| if (!okType(r, c, t0, tid)) return false,
            else => {},
        }
    }

    for (o0..o1) |oid| if (!okType(r, prev.origins.ids[oid], t0, t1)) return false;

    for (f0..f1) |fid| {
        const f = prev.functions;

        if (f.native_modules[fid]) |nid| if (nid >= state.native_modules.count()) return false;
        if (!okType(r, f.input_types[fid], t0, t1) or !okType(r, f.output_types[fid], t0, t1)) return false;
        if (!okBody(r, f.symbols[fid].*, f.expressions[fid].*, f.contracts[fid].*, f.stores[fid].types, t0, t1, f0, f1)) return false;
    }

    return Surf.okSurface(r, prev, idx, t0, t1, f0, f1);
}
