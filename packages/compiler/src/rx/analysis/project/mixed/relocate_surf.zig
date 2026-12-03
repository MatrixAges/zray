const std = @import("std");
const ir = @import("zx").ir;
const R = @import("relocate_ir.zig");

pub fn remapSurface(r: anytype, alloc: std.mem.Allocator, prev: anytype) std.mem.Allocator.Error!@TypeOf(prev) {
    var s = prev;

    s.input_type = @fromBackingInt(R.mapType(r, @backingInt(prev.input_type)));
    s.output_type = @fromBackingInt(R.mapType(r, @backingInt(prev.output_type)));

    const ex = try alloc.dupe(ir.Export, prev.exports);

    for (ex) |*e| e.type_id = @fromBackingInt(R.mapType(r, @backingInt(e.type_id)));

    const ce = try alloc.dupe(ir.Constant, prev.constant_exports);

    for (ce) |*c| c.type_id = @fromBackingInt(R.mapType(r, @backingInt(c.type_id)));

    const si = try alloc.dupe(@TypeOf(prev.store_initializers[0]), prev.store_initializers);

    for (si) |*x| x.function = @fromBackingInt(R.mapFn(r, @backingInt(x.function)));

    const mb = try alloc.dupe(@TypeOf(prev.members[0]), prev.members);

    for (mb) |*m| {
        if (m.id) |fid| m.id = @fromBackingInt(R.mapFn(r, @backingInt(fid)));
        if (m.input_type) |t| m.input_type = @fromBackingInt(R.mapType(r, @backingInt(t)));
        if (m.output_type) |t| m.output_type = @fromBackingInt(R.mapType(r, @backingInt(t)));
    }

    s.exports, s.constant_exports, s.store_initializers, s.members = .{ ex, ce, si, mb };

    return s;
}
