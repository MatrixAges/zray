const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Record = @import("../../module_record.zig");
const Tables = @import("emit_tables.zig");
const RemapIr = @import("remap_ir.zig");

pub fn appendType(b: anytype, alloc: std.mem.Allocator, dst: *ir.TypeStorage, src: ir.TypeTable, gid: u32) std.mem.Allocator.Error!void {
    const val = src.at(gid);
    var child_buf: [16]ir.TypeId = undefined;
    var field_buf: [16]u32 = undefined;

    const mapped: ir.TypeValue = switch (val) {
        .scalar => |s| .{ .scalar = s },
        .optional => |c| .{ .optional = @fromBackingInt(b.types.map[@backingInt(c)]) },
        .list => |c| .{ .list = @fromBackingInt(b.types.map[@backingInt(c)]) },
        .task => |t| .{ .task = .{ .result = @fromBackingInt(b.types.map[@backingInt(t.result)]), .errors = @fromBackingInt(b.types.map[@backingInt(t.errors)]) } },
        .tuple => |t| .{ .tuple = try Tables.mapIds(b, alloc, t.values[0..t.len], &child_buf) },
        .object => |o| .{ .object = .{ .names = o.names, .types = try Tables.mapU32s(b, alloc, o.types, &field_buf), .len = o.len } },
        .tagged_union => |u| .{ .tagged_union = .{ .name = u.name, .variants = .{ .names = u.variants.names, .types = try Tables.mapU32s(b, alloc, u.variants.types, &field_buf), .len = u.variants.len } } },
        .error_set => |e| .{ .error_set = e },
        .enumeration => |e| .{ .enumeration = .{ .name = e.name, .members = e.members } },
        .native_reference => |n| .{ .native_reference = n },
    };

    try dst.append(alloc, mapped);
}

pub fn emitFunctions(b: anytype, alloc: std.mem.Allocator, src: ir.FunctionTable, rec: Record) std.mem.Allocator.Error!ir.FunctionTable {
    for (b.fns.items, 0..) |gid, idx| b.funcs.map[gid] = @intCast(idx);

    const body_gid: ?u32 = if (rec.body == .function) @backingInt(rec.body.function) else if (rec.own_function) |id| @backingInt(id) else null;
    var out: ir.FunctionStorage = .{};

    for (b.fns.items) |gid| {
        var item = src.at(gid);

        item.input_type = @fromBackingInt(b.types.map[@backingInt(item.input_type)]);
        item.output_type = @fromBackingInt(b.types.map[@backingInt(item.output_type)]);

        if (item.external) |*ext| ext.module = @fromBackingInt(b.natives.map[@backingInt(ext.module)]);

        if (body_gid != null and body_gid.? == gid) {
            item.symbols = try RemapIr.remapSymbols(b, alloc, item.symbols);
            item.expressions = try RemapIr.remapExprs(b, alloc, item.expressions);
            item.contracts = try RemapIr.remapContracts(b, alloc, item.contracts);
            item.stores = try RemapIr.remapStores(b, alloc, item.stores);
        } else {
            item.symbols, item.expressions, item.contracts, item.body, item.stores = .{ .{}, .{}, .{}, .{}, .{} };
        }

        try out.append(alloc, item);
    }

    return out.finish(alloc);
}
