const std = @import("std");
const ir = @import("zx").ir;

pub fn mapType(r: anytype, id: u32) u32 { return r.local_to_global_type[id]; }
pub fn mapFn(r: anytype, id: u32) u32 { return r.local_to_global_func[id]; }

pub fn appendType(r: anytype, alloc: std.mem.Allocator, dst: *ir.TypeStorage, src: ir.TypeTable, gid: usize) std.mem.Allocator.Error!u32 {
    var cbuf: [16]ir.TypeId = undefined;
    var fbuf: [16]u32 = undefined;
    const val = src.at(gid);

    const mapped: ir.TypeValue = switch (val) {
        .scalar => |s| .{ .scalar = s },
        .optional => |c| .{ .optional = @fromBackingInt(mapType(r, @backingInt(c))) },
        .list => |c| .{ .list = @fromBackingInt(mapType(r, @backingInt(c))) },
        .task => |t| .{ .task = .{ .result = @fromBackingInt(mapType(r, @backingInt(t.result))), .errors = @fromBackingInt(mapType(r, @backingInt(t.errors))) } },
        .tuple => |t| blk: {
            const buf = if (t.len <= cbuf.len) cbuf[0..t.len] else try alloc.alloc(ir.TypeId, t.len);

            for (t.values[0..t.len], buf) |c, *o| o.* = @fromBackingInt(mapType(r, c));

            break :blk .{ .tuple = buf };
        },
        .object => |o| .{ .object = .{ .names = o.names, .types = try mapSlice(r, alloc, o.types, &fbuf), .len = o.len } },
        .tagged_union => |u| .{ .tagged_union = .{ .name = u.name, .variants = .{ .names = u.variants.names, .types = try mapSlice(r, alloc, u.variants.types, &fbuf), .len = u.variants.len } } },
        .error_set => |e| .{ .error_set = e },
        .enumeration => |e| .{ .enumeration = .{ .name = e.name, .members = e.members } },
        .native_reference => |n| .{ .native_reference = n },
    };

    const out_id: u32 = @intCast(dst.count());

    try dst.append(alloc, mapped);

    return out_id;
}

fn mapSlice(r: anytype, alloc: std.mem.Allocator, src: []const u32, stack: *[16]u32) std.mem.Allocator.Error![]const u32 {
    const buf = if (src.len <= stack.len) stack[0..src.len] else try alloc.alloc(u32, src.len);

    for (src, buf) |v, *o| o.* = mapType(r, v);

    return buf;
}

pub fn remapSymbols(r: anytype, alloc: std.mem.Allocator, src: ir.SymbolTable) std.mem.Allocator.Error!ir.SymbolTable {
    var out = src;
    const types = try alloc.alloc(u32, src.types.len);

    for (src.types, types) |t, *d| d.* = mapType(r, t);

    out.types = types;

    return out;
}
