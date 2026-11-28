const std = @import("std");
const ir = @import("zx").ir;
const Origins = @import("../../modules/nominal_origins.zig");
pub const Error = std.mem.Allocator.Error || error{ConflictingNominalType};

pub fn find(table: ir.TypeTable, bindings: Origins.Table, origin: Origins.Origin, value: ir.TypeValue) Error!?ir.TypeId {
    return @import("seed_nominal.zig").find(table, bindings, origin, value);
}
