const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");

pub fn bind(self: *Lower, body: *std.ArrayList(node.Statement), expression: node.ExpressionId) Lower.Error!node.ExpressionId {
    const name = try self.fresh("operand");

    try body.append(self.allocator, .{ .constant = .{ .name = name, .value = expression } });

    return self.builder.identifier(name);
}

pub fn finish(self: *Lower, body: node.Block, result: node.ExpressionId) Lower.Error!node.ExpressionId {
    const label = try self.fresh("block");
    _ = try self.builder.statements(&.{.{ .break_value = .{ .label = label, .value = result } }});

    return self.builder.expression(.{ .block = .{
        .label = label,
        .statements = .{ .start = body.start, .len = body.len + 1 },
    } });
}

pub fn sequence(self: *Lower, value: ir.ExpressionRow, items: []const ir.ExprId, layout: bool) Lower.Error!node.ExpressionId {
    const selected = value.value == .tuple and self.state_active and self.state_plan.selected[@backingInt(value.type_id)];

    if (value.value == .list) {
        if (try @import("../static_list/seed.zig").lower(self, value, items)) |literal| {
            return @import("../state_value/list.zig").wrap(self, value.type_id, literal, false);
        }
    }

    var body: std.ArrayList(node.Statement) = .empty;
    const expressions = try self.allocator.alloc(node.ExpressionId, items.len);

    for (items, 0..) |item, index| {
        const bound = try bind(self, &body, try self.expr(item));

        expressions[index] = switch (value.value) {
            .list => try @import("../state_value/element_emission.zig").Elements.write(self, &body, value.type_id, bound),
            .tuple => if (self.state_active and !selected)
                try @import("../state_value/conversion.zig").convert(self, &body, self.program.expression(item).type_id, bound, .pointer)
            else
                bound,
            .template => bound,
            else => unreachable,
        };
    }

    const result = switch (value.value) {
        .tuple => tuple: {
            const tuple = try self.builder.expression(.{ .tuple = expressions });

            break :tuple if (layout) try @import("../state_value/conversion.zig").Origin.tuple(self, value.type_id, tuple) else try self.construct(value.type_id, tuple);
        },
        .list => try @import("../state_value/list.zig").wrap(self, value.type_id, try seedList(self, value.type_id, expressions), false),
        .template => try @import("../templates/seed.zig").lower(self, items, expressions),
        else => unreachable,
    };

    return @import("../aggregate.zig").finish(self, &body, result);
}

fn seedList(self: *Lower, type_id: ir.TypeId, values: []const node.ExpressionId) Lower.Error!node.ExpressionId {
    const element = try @import("../state_value/element_emission.zig").Elements.typeExpr(self, type_id);
    const array = try self.builder.expression(.{ .array = .{ .element_type = element, .values = values } });
    const address = try self.builder.expression(.{ .address_of = array });

    return if (values.len == 0) address else self.call(try self.field(try self.builder.identifier("allocator"), "dupe"), &.{ element, address }, true);
}
