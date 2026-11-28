const zx = @import("zx");
const Context = @import("root.zig").Context;

pub fn fill(context: anytype) !void {
    const tree = context.tables.expressions;

    for (tree.nodes, context.expressions) |node, *value| {
        value.* = .{ .span = Context.span(node.span), .depth = @intCast(node.depth), .condition_list = node.condition_list, .condition_terms = @intCast(node.condition_terms), .value = switch (node.kind) {
            .Number => .{ .number = context.text(node.name) },
            .String => .{ .string = context.text(node.name) },
            .Boolean => .{ .boolean = node.flag },
            .Null => .null_value,
            .Identifier => .{ .identifier = context.name(node.name) },
            .Field => .{ .field = .{ .target = context.expression(node.first), .name = context.name(node.name) } },
            .Index => .{ .index = .{ .target = context.expression(node.first), .index = context.expression(node.second) } },
            .List => .{ .list = try arguments(context, node) },
            .Call => .{ .call = .{ .callee = context.expression(node.first), .arguments = try arguments(context, node), .type_argument = if (node.type_argument == 0) null else context.typeValue(node.type_argument - 1) } },
            .Lambda => .{ .lambda = .{ .parameters = try parameters(context, node), .body = context.expression(node.first) } },
            .Capture => .{ .capture = context.expression(node.first) },
            .Async => .{ .task = context.expression(node.first) },
            .Await => .{ .await_task = context.expression(node.first) },
            .Cancel => .{ .cancel_task = context.expression(node.first) },
            .StateBlock => .{ .state_block = context.block(node.first) },
            .Template => .{ .template = try parts(context, node) },
            .Unary => .{ .unary = .{ .operator = if (node.flag) .negate else .not, .operand = context.expression(node.first) } },
            .Binary => .{ .binary = .{ .operator = Context.operator(node.operator), .left = context.expression(node.first), .right = context.expression(node.second) } },
            .Pipeline => .{ .pipeline = .{ .input = context.expression(node.first), .stage = context.expression(node.second) } },
            .Conditional => .{ .conditional = .{ .condition = context.expression(node.first), .yes = context.expression(node.second), .no = context.expression(node.third) } },
            .Match => .{ .match_expr = .{ .subject = if (node.first == 0) null else context.expression(node.first - 1), .arms = try arms(context, node), .fallback = context.expression(node.second) } },
            .Object => .{ .object = try fields(context, node) },
        } };
    }
}

fn arguments(context: anytype, node: anytype) ![]*const zx.ast.Expression {
    const values = try context.allocator.alloc(*const zx.ast.Expression, @intCast(node.count));
    var head = node.head;
    var remaining = values.len;

    while (remaining != 0) {
        remaining -= 1;
        const edge = context.tables.expressions.items[@intCast(head - 1)];
        values[remaining] = context.expression(edge.value);
        head = edge.previous;
    }

    return values;
}

fn parameters(context: anytype, node: anytype) ![]zx.ast.Name {
    const values = try context.allocator.alloc(zx.ast.Name, @intCast(node.count));
    var head = node.head;
    var remaining = values.len;

    while (remaining != 0) {
        remaining -= 1;
        const edge = context.tables.expressions.parameters[@intCast(head - 1)];
        values[remaining] = context.name(edge.name);
        head = edge.previous;
    }

    return values;
}

fn parts(context: anytype, node: anytype) ![]zx.ast.TemplatePart {
    const values = try context.allocator.alloc(zx.ast.TemplatePart, @intCast(node.count));
    var head = node.head;
    var remaining = values.len;

    while (remaining != 0) {
        remaining -= 1;
        const edge = context.tables.expressions.parts[@intCast(head - 1)];
        values[remaining] = if (edge.expression) .{ .expression = context.expression(edge.value) } else .{ .text = context.text(edge.span) };
        head = edge.previous;
    }

    return values;
}

fn arms(context: anytype, node: anytype) ![]zx.ast.MatchArm {
    const values = try context.allocator.alloc(zx.ast.MatchArm, @intCast(node.count));
    var head = node.head;
    var remaining = values.len;

    while (remaining != 0) {
        remaining -= 1;
        const edge = context.tables.expressions.arms[@intCast(head - 1)];
        values[remaining] = .{ .condition = context.expression(edge.condition), .result = context.expression(edge.result) };
        head = edge.previous;
    }

    return values;
}

fn fields(context: anytype, node: anytype) ![]zx.ast.Field {
    const values = try context.allocator.alloc(zx.ast.Field, @intCast(node.count));
    var head = node.head;
    var remaining = values.len;

    while (remaining != 0) {
        remaining -= 1;
        const edge = context.tables.expressions.fields[@intCast(head - 1)];
        values[remaining] = .{ .name = if (edge.spread) .{ .text = "", .span = Context.span(edge.name) } else context.name(edge.name), .value = context.expression(edge.value), .spread = edge.spread };
        head = edge.previous;
    }

    return values;
}
