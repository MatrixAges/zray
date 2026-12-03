const std = @import("std");
const ir = @import("zx").ir;
const H = @import("cutoff_hash.zig");

pub fn hashSlice(h: *std.crypto.hash.Blake3, s: []const u8) void {
    hashU64(h, s.len);
    h.update(s);
}

pub fn hashU64(h: *std.crypto.hash.Blake3, v: u64) void {
    var buf: [8]u8 = undefined;

    std.mem.writeInt(u64, &buf, v, .little);
    h.update(&buf);
}

pub fn hashFnSig(h: *std.crypto.hash.Blake3, state: anytype, fid: u32) void {
    const fns = state.functions.view();

    if (fid >= fns.count()) { hashU64(h, fid); return; }

    const f = fns.at(fid);
    const types = state.types.items.view();

    hashSlice(h, f.file_name);
    H.hashType(h, types, @backingInt(f.input_type), 0);
    H.hashType(h, types, @backingInt(f.output_type), 0);
    hashU64(h, @intFromEnum(f.output_ownership));
    hashU64(h, @intFromEnum(f.store_mode));

    if (f.external) |ext| { hashSlice(h, ext.export_name orelse ""); hashU64(h, @backingInt(ext.module)); }
}
