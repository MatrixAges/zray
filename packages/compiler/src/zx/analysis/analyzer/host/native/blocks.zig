const std = @import("std");
const zx = @import("zx");
const Context = @import("context.zig");
const model = @import("model.zig");
const operator = @import("../../../../frontend/syntax/operator.zig");

pub fn fill(context: *Context, pending: Context.Body) std.mem.Allocator.Error!void {
    var head: u64 = 0;

    for (pending.source.statements) |value| {
        const index = try statement(context, value);

        try context.block_items.append(context.allocator, try context.keep(model.BlockItem, .{ .value = index, .previous = head }));

        head = context.block_items.items.len;
    }

    pending.target.* = .{ .span = try context.span(pending.source.span), .head = head, .count = pending.source.statements.len };
}

fn statement(context: *Context, source: zx.ast.Statement) std.mem.Allocator.Error!u64 {
    const index = context.statements.items.len;
    var name: []const u8 = "";

    var node: model.Statement = .{
        .kind = .Result,
        .span = try context.span(source.span),
        .name = &model.empty_span,
        .annotation = 0,
        .first = 0,
        .second = 0,
        .third = 0,
        .head = 0,
        .count = 0,
        .operator = .None,
    };

    switch (source.value) {
        .evaluate => |value| {
            node.kind = .Evaluate;
            node.first = try context.expression(value);
        },
        .state_update => |value| {
            node.kind = .StateUpdate;
            node.first = try context.expression(value.target);
            node.second = try context.expression(value.value);
            node.operator = if (value.operator) |op| operator.fromNative(model.Operator, op) else .None;
        },
        .constant => |value| {
            node.kind = .Constant;
            node.name = try context.span(value.name.span);
            node.annotation = if (value.annotation) |annotation| try context.typeReference(annotation) + 1 else 0;
            node.first = try context.expression(value.value);
            name = value.name.text;
        },
        .destructure => |value| {
            node.kind = .Destructure;
            node.first = try context.expression(value.value);
            node.count = value.names.len;

            if (value.pattern) |pattern| {
                const id = try appendPattern(context, pattern, 0, null);
                const root = context.names.items[@intCast(id)];

                node.second = id + 1;
                node.head = root.head;
                node.count = root.count;
            } else for (value.names) |binding| {
                try context.names.append(context.allocator, try context.keep(model.Name, .{
                    .span = try context.span(binding.span),
                    .previous = node.head,
                    .kind = .Name,
                    .key = &model.empty_span,
                    .head = 0,
                    .count = 0,
                }));

                try context.destructure_names.append(context.allocator, binding.text);
                try context.binding_keys.append(context.allocator, "");

                node.head = context.names.items.len;
            }
        },
        .branch => |value| {
            node.kind = .Branch;
            node.first = try context.expression(value.condition);
            node.second = try context.block(value.yes);
            node.third = if (value.no) |alternative| try context.block(alternative) + 1 else 0;
        },
        .switch_stmt => |value| {
            node.kind = .Switch;
            node.first = try context.expression(value.subject);
            node.count = value.cases.len;

            for (value.cases) |item| {
                try context.cases.append(context.allocator, try context.keep(model.Case, .{
                    .span = try context.span(item.span),
                    .value = if (item.value) |expression| try context.expression(expression) + 1 else 0,
                    .body = try context.block(item.body),
                    .previous = node.head,
                }));

                node.head = context.cases.items.len;
            }
        },
        .store_set => |value| {
            node.kind = .StoreSet;
            node.first = try context.expression(value.target);
            node.second = try context.expression(value.value);
        },
        .result => |value| node.first = if (value) |expression| try context.expression(expression) + 1 else 0,
    }

    try context.statements.append(context.allocator, try context.keep(model.Statement, node));
    try context.statement_names.append(context.allocator, name);

    return index;
}

fn appendPattern(context: *Context, source: *const zx.ast.BindingPattern, previous: u64, key: ?zx.ast.Name) std.mem.Allocator.Error!u64 {
    var head: u64 = 0;
    var count: u64 = 0;
    var name: []const u8 = "";

    const kind: @FieldType(model.Name, "kind") = switch (source.value) {
        .name => |binding| value: {
            name = binding.text;

            break :value .Name;
        },
        .object => |fields| value: {
            for (fields) |field| {
                head = try appendPattern(context, field.pattern, head, field.key) + 1;
                count += 1;
            }

            break :value .Object;
        },
        .sequence => |items| value: {
            for (items) |item| {
                if (item) |child| {
                    head = try appendPattern(context, child, head, null) + 1;
                } else {
                    try context.names.append(context.allocator, try context.keep(model.Name, .{
                        .span = try context.span(source.span),
                        .previous = head,
                        .kind = .Hole,
                        .key = &model.empty_span,
                        .head = 0,
                        .count = 0,
                    }));

                    try context.destructure_names.append(context.allocator, "_");
                    try context.binding_keys.append(context.allocator, "");

                    head = context.names.items.len;
                }

                count += 1;
            }

            break :value .Sequence;
        },
    };

    const index = context.names.items.len;

    try context.names.append(context.allocator, try context.keep(model.Name, .{
        .span = try context.span(source.span),
        .previous = previous,
        .kind = kind,
        .key = if (key) |field| try context.span(field.span) else &model.empty_span,
        .head = head,
        .count = count,
    }));

    try context.destructure_names.append(context.allocator, name);
    try context.binding_keys.append(context.allocator, if (key) |field| field.text else "");

    return index;
}
