const std = @import("std");
const ir = @import("zx").ir;
const Self = @This();

element_storage: []const bool = &.{},
selected: []const bool,
borrowed: []const bool,
unboxed: []const bool = &.{},
keys: []const [32]u8,
queries: []const Queries.Kind = &.{},

pub fn represented(self: Self, id: ir.TypeId) bool {
    return Queries.read(self.queries[@backingInt(id)], .Represented);
}

pub fn inlineRows(self: Self, id: ir.TypeId) bool {
    return Queries.read(self.queries[@backingInt(id)], .InlineRows);
}

pub const Queries = struct {
    pub const Kind = @FieldType(std.meta.Child(@import("generated_state_query").Input), "value");
    const Property = @FieldType(std.meta.Child(@import("generated_state_query").Input), "property");

    pub fn read(value: Kind, property: Property) bool {
        return @import("generated_state_query").executeValue(.failing, .{ .value = value, .property = property }) catch unreachable;
    }
};
