const std = @import("std");
const zx = @import("zx");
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
    const entry = zx.facade.Operation(@import("generated_genz_analysis_facade"), "StateQuery", "state_query");
    const Input = std.meta.Child(entry.Input);
    pub const Kind = @FieldType(Input, "value");
    const Property = @FieldType(Input, "property");

    pub fn read(value: Kind, property: Property) bool {
        var storage: [1024]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&storage);

        return entry.executeValue(scratch.allocator(), .{ .value = value, .property = property }) catch unreachable;
    }
};
