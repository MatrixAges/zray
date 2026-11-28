const std = @import("std");
const dsl = @import("dsl");
const schema = @import("../../../schema.zig").builders;
const checks = @import("../../../checks.zig");
const tree = @import("../../../schema/tree/adapter.zig");
const Field = @import("Field.zig").Field;
const ObjectBase = schema.element("Object", struct { name: []const u8 }, schema.list(Field, .{ .min = 1 }));
pub const Object = dsl.refineAlloc(ObjectBase, checkObject);

fn checkObject(allocator: std.mem.Allocator, data: ObjectBase.Data, node: anytype, _: anytype, reporter: *dsl.Reporter) dsl.Error!void {
    const view = dsl.ast.view(node);

    try checks.validate(.Common, data.attributes, view, reporter);
    if (comptime @import("rx_options").generated_rules and tree.supports(@TypeOf(view))) return uniqueFields(allocator, view, reporter);
    try checks.uniqueChildren(node, "Field", "name", reporter);
}

fn uniqueFields(allocator: std.mem.Allocator, node: anytype, reporter: *dsl.Reporter) dsl.Error!void {
    const count = node.childCount();

    if (count < 2) return;
    if (count > std.math.maxInt(u32)) return error.OutOfMemory;

    const found = try tree.run(@import("generated_rx_store_unique"), allocator, node) orelse return;

    return checks.fail(tree.at(node, found), "name", "Duplicate RX declaration", reporter);
}
