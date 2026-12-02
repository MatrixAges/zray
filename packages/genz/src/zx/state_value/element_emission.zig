const std = @import("std");
const ir = @import("zx").ir;
const Lower = @import("../lower.zig");

pub fn borrowSource(comptime Source: type, self: *const Lower, types: *std.meta.Child(@FieldType(Source, "types"))) Source {
    types.* = ir.TypeTable.borrow(@TypeOf(types.*), self.program.types);

    return .{
        .types = types,
        .active = self.state_active,
        .selected = self.state_plan.selected,
        .element_storage = self.state_plan.element_storage,
    };
}
