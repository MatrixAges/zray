const std = @import("std");
const ir = @import("zx").ir;
const Origins = @import("../../modules/nominal_origins.zig");
const preflight = @import("seed_preflight.zig");

pub fn find(table: ir.TypeTable, bindings: Origins.Table, origin: Origins.Origin, value: ir.TypeValue) error{ConflictingNominalType}!?ir.TypeId {
    for (0..bindings.count()) |index| {
        const item = bindings.at(index);

        if (!std.mem.eql(u8, item.name, value.nominalName().?) or !Origins.same(item.origin, origin)) continue;

        const existing = table.at(@backingInt(item.type_id));

        if (std.meta.activeTag(existing) != std.meta.activeTag(value)) return error.ConflictingNominalType;
        if (value == .enumeration and !preflight.sameNames(existing.enumeration.members, value.enumeration.members)) return error.ConflictingNominalType;
        if (value == .tagged_union and !preflight.sameFields(existing.tagged_union.variants, value.tagged_union.variants)) return error.ConflictingNominalType;

        return item.type_id;
    }

    return null;
}
