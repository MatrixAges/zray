const history = @import("../history.zig");
const Check = @import("relocate_check.zig");

pub fn okSurface(r: anytype, prev: *const history.Retained, idx: usize, t0: usize, t1: usize, f0: usize, f1: usize) bool {
    const s = prev.finished.surfaces[idx];

    if (!Check.okType(r, @backingInt(s.input_type), t0, t1) or !Check.okType(r, @backingInt(s.output_type), t0, t1)) return false;
    for (s.exports) |e| if (!Check.okType(r, @backingInt(e.type_id), t0, t1)) return false;
    for (s.constant_exports) |c| if (!Check.okType(r, @backingInt(c.type_id), t0, t1)) return false;
    for (s.store_initializers) |si| if (!Check.okFn(r, @backingInt(si.function), f0, f1)) return false;

    for (s.members) |m| {
        if (m.id) |fid| if (!Check.okFn(r, @backingInt(fid), f0, f1)) return false;
        if (m.input_type) |t| if (!Check.okType(r, @backingInt(t), t0, t1)) return false;
        if (m.output_type) |t| if (!Check.okType(r, @backingInt(t), t0, t1)) return false;
    }

    if (prev.finished.functions[idx]) |fid| if (!Check.okFn(r, fid, f0, f1)) return false;

    return true;
}
