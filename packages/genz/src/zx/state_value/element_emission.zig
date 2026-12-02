const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../../node.zig");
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

pub const Elements = struct {
    const seed = @import("elements_seed.zig");
    pub const inlineStored = seed.inlineStored;
    pub const typeExpr = seed.typeExpr;
    pub const read = seed.read;
    pub const write = seed.write;
    pub const convert = seed.convert;

    pub fn expression(self: *Lower, list: ir.TypeId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
        var body: std.ArrayList(node.Statement) = .empty;
        const element = try Elements.read(self, &body, list, value);

        return @import("../aggregate.zig").finish(self, &body, element);
    }
};
