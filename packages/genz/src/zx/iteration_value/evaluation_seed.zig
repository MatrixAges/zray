const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const analysis = @import("../iteration_layout.zig");
const Context = @import("root.zig");
const unpack = @import("root.zig").Evaluation.unpack;

pub fn lower(self: *Context, id: ir.ExprId) Lower.Error!?node.ExpressionId {
    const lowering = self.lowering;
    const value = lowering.program.expression(id);

    if (self.argument) |argument| if (argument.id == id) return argument.value;

    if (self.cache.get(id)) |cached| {
        try self.reads.increment(lowering.allocator, id);

        return cached;
    }

    if (lowering.cache.contains(id)) {
        if (!self.represented(value.type_id)) return null;

        return try unpack(self, id, try lowering.regular(id));
    }

    switch (value.value) {
        .reference => |symbol| {
            if (self.symbols.contains(symbol)) {
                lowering.used[@backingInt(symbol)] = true;

                return try lowering.builder.identifier(lowering.names[@backingInt(symbol)]);
            }
        },
        .field => |field| return try lowering.field(try lowering.expr(field.target), lowering.program.typeOf(lowering.program.expression(field.target).type_id).object.at(field.index).name),
        .optional_value => |child| return try lowering.builder.expression(.{ .optional_unwrap = try lowering.expr(child) }),
        .tuple_field => |field| {
            if (try @import("../collections_seed.zig").projection(lowering, field.target, field.index)) |selected| return selected;

            return try lowering.field(try lowering.expr(field.target), try std.fmt.allocPrint(lowering.allocator, "{d}", .{field.index}));
        },
        .scope => |scope| return try @import("scope_seed.zig").lower(self, scope),
        .index => |item| if (self.buffered(lowering.program.expression(item.target).type_id)) return try @import("../intrinsics/seed.zig").index(lowering, try lowering.field(try lowering.expr(item.target), "items"), try lowering.expr(item.index)),
        .length => |child| if (self.buffered(lowering.program.expression(child).type_id)) return try lowering.cast(try lowering.typeExpr(value.type_id), try lowering.field(try lowering.field(try lowering.expr(child), "items"), "len")),
        .list_update => |write| if (self.buffered(lowering.program.expression(write.target).type_id)) return try @import("mutation_seed.zig").update(self, id),
        .list_operation => |operation| if (self.buffered(lowering.program.expression(operation.target).type_id)) return try @import("mutation_seed.zig").operation(self, id),
        .list => |items| if (self.buffered(value.type_id)) return try @import("list_seed.zig").lower(self, value.type_id, items),
        .call => |call| {
            if (analysis.represented(lowering, lowering.program.expression(call.argument).type_id)) return try @import("invocation.zig").lower(self, id, value, lowering.value_functions[@backingInt(call.function)]);
        },
        else => {},
    }

    if (!self.represented(value.type_id)) return null;

    return switch (value.value) {
        .none => try lowering.cast(try @import("types.zig").get(self, value.type_id), try lowering.builder.expression(.null_value)),
        .some => |child| try lowering.cast(try @import("types.zig").get(self, value.type_id), try lowering.expr(child)),
        .binary => try lowering.regular(id),
        .object, .tuple => try @import("aggregate_seed.zig").lower(self, id),
        .list_operation => try @import("../collections_seed.zig").lower(lowering, id, try @import("types.zig").get(self, value.type_id), false),
        .conditional => |conditional| try lowering.builder.expression(.{ .conditional = .{
            .condition = try lowering.expr(conditional.condition),
            .yes = try lowering.expr(conditional.yes),
            .no = try lowering.expr(conditional.no),
        } }),
        .match_expr => |selection| try @import("../expressions/evaluate.zig").lowerMatch(lowering, selection, false),
        else => try unpack(self, id, try lowering.regular(id)),
    };
}
