const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Analysis = @import("../../../analysis/analyze.zig");
const Record = @import("../../module_record.zig");
const CollectFns = @import("collect_fns.zig");

pub fn run(b: anytype, analysis: *const Analysis.Result, record: Record) std.mem.Allocator.Error!bool {
    b.ext_types.clearRetainingCapacity();
    b.fns.clearRetainingCapacity();
    b.nat_list.clearRetainingCapacity();
    b.stack.clearRetainingCapacity();

    const prog, const alloc = .{ &analysis.value.ir, b.scratch.allocator() };

    for (record.exports) |e| if (!try markType(b, alloc, prog.types, record, @backingInt(e.type_id))) return false;
    for (record.type_imports) |e| if (!try markType(b, alloc, prog.types, record, @backingInt(e.type_id))) return false;
    for (record.constant_exports) |c| if (!try markType(b, alloc, prog.types, record, @backingInt(c.type_id))) return false;
    for (record.constant_imports) |c| if (!try markType(b, alloc, prog.types, record, @backingInt(c.type_id))) return false;
    if (!try CollectFns.run(b, alloc, prog, record)) return false;

    while (b.stack.pop()) |tid| {
        const tag: std.meta.Tag(ir.Type) = @enumFromInt(prog.types.kinds[tid]);
        const first, const second = .{ prog.types.first[tid], prog.types.second[tid] };

        switch (tag) {
            .optional, .list => if (!try markType(b, alloc, prog.types, record, first)) return false,
            .task => if (!try markType(b, alloc, prog.types, record, first) or !try markType(b, alloc, prog.types, record, second)) return false,
            .tuple => for (prog.types.children[first..][0..second]) |c| if (!try markType(b, alloc, prog.types, record, c)) return false,
            .object, .tagged_union => for (prog.types.field_types[first..][0..second]) |c| if (!try markType(b, alloc, prog.types, record, c)) return false,
            else => {},
        }
    }

    std.sort.pdq(u32, b.ext_types.items, {}, std.sort.asc(u32));
    std.sort.pdq(u32, b.fns.items, {}, std.sort.asc(u32));
    std.sort.pdq(u32, b.nat_list.items, {}, std.sort.asc(u32));

    return true;
}

pub fn markType(b: anytype, alloc: std.mem.Allocator, types: ir.TypeTable, rec: Record, id: u32) std.mem.Allocator.Error!bool {
    if (id >= types.count()) return false;
    if (b.types.epoch[id] == b.stamp) return true;

    b.types.epoch[id] = b.stamp;

    if (id >= std.enums.values(ir.Scalar).len and (id < rec.type_range.start or id >= rec.type_range.end)) try b.ext_types.append(alloc, id);
    try b.stack.append(alloc, id);

    return true;
}
