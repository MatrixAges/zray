const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Record = @import("../../module_record.zig");
const Origins = @import("../../nominal_origins.zig");

pub fn mapIds(b: anytype, alloc: std.mem.Allocator, src: []const u32, stack: *[16]ir.TypeId) std.mem.Allocator.Error![]const ir.TypeId {
    const buf = if (src.len <= stack.len) stack[0..src.len] else try alloc.alloc(ir.TypeId, src.len);

    for (src, buf) |v, *out| out.* = @fromBackingInt(b.types.map[v]);

    return buf;
}

pub fn mapU32s(b: anytype, alloc: std.mem.Allocator, src: []const u32, stack: *[16]u32) std.mem.Allocator.Error![]const u32 {
    const buf = if (src.len <= stack.len) stack[0..src.len] else try alloc.alloc(u32, src.len);

    for (src, buf) |v, *out| out.* = b.types.map[v];

    return buf;
}

pub fn emitOrigins(b: anytype, alloc: std.mem.Allocator, src: Origins.Table, rec: Record, scalars: usize) std.mem.Allocator.Error!Origins.Table {
    var out: Origins.Storage = .{};

    for (0..scalars) |gid| try appendOriginSpan(b, alloc, src, &out, gid);
    for (b.ext_types.items) |gid| try appendOriginSpan(b, alloc, src, &out, gid);
    for (rec.type_range.start..rec.type_range.end) |gid| try appendOriginSpan(b, alloc, src, &out, gid);

    return out.view();
}

fn appendOriginSpan(b: anytype, alloc: std.mem.Allocator, src: Origins.Table, out: *Origins.Storage, gid: usize) std.mem.Allocator.Error!void {
    var row = b.origin_head[gid];

    while (row != std.math.maxInt(u32)) : (row = b.origin_next[row]) {
        var item = src.at(row);

        item.type_id = @fromBackingInt(b.types.map[gid]);

        try out.append(alloc, item);
    }
}

pub fn emitNatives(b: anytype, alloc: std.mem.Allocator, src: ir.NativeModuleTable) std.mem.Allocator.Error!ir.NativeModuleTable {
    var out: ir.NativeModuleStorage = .{};

    for (b.nat_list.items, 0..) |gid, idx| {
        b.natives.map[gid] = @intCast(idx);

        var item = src.at(gid);
        const tids = try alloc.alloc(u32, item.types.type_ids.len);

        for (item.types.type_ids, tids) |t, *dst| dst.* = b.types.map[t];

        item.types.type_ids = tids;

        try out.append(alloc, item);
    }

    return out.finish(alloc);
}
