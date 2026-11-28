const zx = @import("zx");
const Context = @import("context.zig");

pub fn fill(context: anytype) !void {
    const tree = context.tables.types;
    const order = context.tables.type_order;

    for (tree.nodes, context.types, order.heads) |node, *value, first| {
        value.* = switch (node.kind) {
            .Named => .{ .named = context.name(node.name) },
            .Optional => .{ .optional = context.typeValue(node.child) },
            .List => .{ .list = context.typeValue(node.child) },
            .Application => .{ .application = .{ .name = context.name(node.name), .argument = context.typeValue(node.child) } },
            .Intersection => .{ .intersection = .{ .left = context.typeValue(node.child), .right = context.typeValue(node.head), .span = .{ .start = @intCast(node.name.start), .end = @intCast(node.name.end) } } },
            .Selection => blk: {
                const keys = try context.allocator.alloc(zx.ast.Name, @intCast(node.count));
                var head = first;

                for (keys) |*key| {
                    const index: usize = @intCast(head - 1);
                    const edge = tree.items[index];
                    key.* = context.name(tree.nodes[@intCast(edge.value)].name);
                    head = order.items[index];
                }

                break :blk .{ .selection = .{ .name = context.name(node.name), .base = context.typeValue(node.child), .keys = keys } };
            },
            .Group => unreachable,
            .Object => blk: {
                const fields = try context.allocator.alloc(zx.ast.TypeField, @intCast(node.count));
                var head = first;

                for (fields) |*field| {
                    const index: usize = @intCast(head - 1);
                    const edge = tree.fields[index];
                    field.* = .{ .name = context.name(edge.name), .value = context.typeValue(edge.value) };
                    head = order.fields[index];
                }

                break :blk .{ .object = fields };
            },
            .Tuple => blk: {
                const items = try context.allocator.alloc(*const zx.ast.Type, @intCast(node.count));
                var head = first;

                for (items) |*item| {
                    const index: usize = @intCast(head - 1);
                    const edge = tree.items[index];
                    item.* = context.typeValue(edge.value);
                    head = order.items[index];
                }

                break :blk .{ .tuple = items };
            },
        };
    }
}
