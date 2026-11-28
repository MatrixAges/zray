const std = @import("std");
const ir = @import("zx").ir;
pub const Value = ir.TypeValue;

pub fn find(table: ir.TypeTable, value: Value) std.mem.Allocator.Error!?ir.TypeId {
    return @import("seed_lookup.zig").find(table, value);
}
