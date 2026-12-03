const std = @import("std");
const ir = @import("zx").ir;
const Fn = @import("cutoff_fn.zig");

pub fn hashType(h: *std.crypto.hash.Blake3, types: ir.TypeTable, tid: u32, depth: usize) void {
    if (tid >= types.count() or depth >= 64) {
        h.update(&.{0xff});
        Fn.hashU64(h, tid);

        return;
    }

    const val = types.at(tid);

    h.update(&.{@intFromEnum(val)});

    switch (val) {
        .scalar => |s| Fn.hashU64(h, @intFromEnum(s)),
        .optional, .list => |c| hashType(h, types, @backingInt(c), depth + 1),
        .task => |t| { hashType(h, types, @backingInt(t.result), depth + 1); hashType(h, types, @backingInt(t.errors), depth + 1); },
        .tuple => |t| { Fn.hashU64(h, t.len); for (t.values[0..t.len]) |c| hashType(h, types, c, depth + 1); },
        .error_set => |es| for (es) |e| Fn.hashSlice(h, e),
        .enumeration => |e| { Fn.hashSlice(h, e.name); for (e.members) |m| Fn.hashSlice(h, m); },
        .native_reference => |n| Fn.hashSlice(h, n),
        .object => |o| for (o.names, o.types) |n, ct| { Fn.hashSlice(h, n); hashType(h, types, ct, depth + 1); },
        .tagged_union => |u| { Fn.hashSlice(h, u.name); for (u.variants.names, u.variants.types) |n, ct| { Fn.hashSlice(h, n); hashType(h, types, ct, depth + 1); } },
    }
}

pub fn hashConstant(h: *std.crypto.hash.Blake3, c: ir.ConstantValue) void {
    h.update(&.{@intFromEnum(c)});

    switch (c) {
        .integer, .negative_integer => |v| Fn.hashU64(h, v),
        .float => |v| Fn.hashU64(h, @bitCast(v)),
        .string => |s| Fn.hashSlice(h, s),
        .boolean => |b| h.update(&.{@intFromBool(b)}),
        .enumeration => |e| Fn.hashU64(h, e),
    }
}
