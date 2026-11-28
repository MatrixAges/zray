const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../../../node.zig");
const Lower = @import("../../lower.zig");
const list = @import("../../state_value/list.zig");
const emit = @import("../emit.zig");
const Route = enum { None, Anchor, Field, Index };
const Plan = struct { route: Route, managed_parent: bool = false };

pub const Result = enum { Direct, Borrowed, Value, Element };

pub fn raw(self: *const Lower, id: ir.TypeId, is_nested: bool) bool {
    if (!self.state_active) return false;
    if (!is_nested) return self.state_plan.represented(self.program, id) and self.iteration_value == null and self.loop_fields == null and self.program.typeOf(id) == .object;
    if (self.iteration_value != null or self.loop_fields != null) return false;

    const kind = self.program.typeOf(id);

    return kind == .list and self.program.typeOf(kind.list) == .list and @import("../../state_value/elements.zig").inlineStored(self, id);
}

fn route(self: *const Lower, id: ir.ExprId) Plan {
    const expression = self.program.expression(id);
    const flags = self.plan.get(id);

    if (flags.normalize or flags.renew) return .{ .route = .None };
    if (!self.state_plan.represented(self.program, expression.type_id)) return .{ .route = .Anchor };
    if (self.cache.contains(id)) return .{ .route = .None };

    return switch (expression.value) {
        .field => .{ .route = .Field },
        .index => .{ .route = .Index, .managed_parent = self.program.typeOf(expression.type_id) == .object },
        else => .{ .route = .None },
    };
}

pub fn path(self: *Lower, id: ir.ExprId) Lower.Error!?node.ExpressionId {
    const expression = self.program.expression(id);
    const plan = route(self, id);

    return switch (plan.route) {
        .None => null,
        .Anchor => try anchor(self, id),
        .Field => field: {
            const selected = expression.value.field;
            const parent = try path(self, selected.target) orelse return null;
            const fields = self.program.typeOf(self.program.expression(selected.target).type_id).object;

            break :field try self.field(parent, fields.at(selected.index).name);
        },
        .Index => index: {
            const selected = expression.value.index;
            const raw_parent = try path(self, selected.target);
            const parent = raw_parent orelse if (plan.managed_parent) try @import("../../state_value/list.zig").expression(self, selected.target) else return null;

            break :index try @import("../../intrinsics.zig").index(self, parent, try self.expr(selected.index));
        },
    };
}

fn usesValue(self: *const Lower, id: ir.ExprId) bool {
    return switch (self.program.expression(id).value) {
        .scope, .iteration, .list_operation => true,
        .call => |invocation| self.value_functions[@backingInt(invocation.function)],
        else => false,
    };
}

pub fn result(self: *const Lower, id: ir.TypeId, target: ir.TypeId, raw_value: bool, is_field: bool) Result {
    if (!self.state_active or !self.state_plan.represented(self.program, id)) return .Direct;
    if (!is_field) return if (raw_value) .Value else .Element;
    if (!raw_value and self.state_plan.represented(self.program, target)) return .Direct;
    if (self.program.typeOf(id) == .list and !@import("../../state_value/elements.zig").inlineStored(self, id)) return .Borrowed;

    return .Value;
}

pub fn borrowed(self: *const Lower, target: ir.ExprId, name: []const u8) bool {
    const context = self.loop_fields orelse return false;

    if (!context.expression(target)) return false;

    const fields = self.program.typeOf(context.type_id).object;

    for (0..fields.len) |field_index| {
        if (std.mem.eql(u8, fields.at(field_index).name, name)) return context.borrowed[field_index];
    }

    unreachable;
}

pub fn field(self: *Lower, id: ir.TypeId, item: ir.Projection, iteration: bool) Lower.Error!node.ExpressionId {
    return member(self, id, item, false, iteration);
}

pub fn tuple(self: *Lower, id: ir.TypeId, item: ir.Projection, iteration: bool) Lower.Error!node.ExpressionId {
    if (try @import("../../collections.zig").projection(self, item.target, item.index)) |selected| return selected;

    return member(self, id, item, true, iteration);
}

pub fn index(self: *Lower, id: ir.TypeId, target: ir.ExprId, key: ir.ExprId, iteration: bool) Lower.Error!node.ExpressionId {
    if (iteration) {
        const items = try self.field(try self.expr(target), "items");

        return @import("../../intrinsics.zig").index(self, items, try self.expr(key));
    }

    const source_path = try nested(self, target);
    const source = source_path orelse try list.expression(self, target);
    const indexed = try @import("../../intrinsics.zig").index(self, source, try self.expr(key));

    return finish(self, id, typeOf(self, target), indexed, result(self, id, typeOf(self, target), source_path != null, false));
}

pub fn length(self: *Lower, child: ir.ExprId, type_expr: node.ExpressionId, iteration: bool) Lower.Error!node.ExpressionId {
    if (iteration) return emit.length(self, try self.expr(child), type_expr, true);

    const source_path = try nested(self, child);
    const source = source_path orelse try list.expression(self, child);

    return emit.length(self, source, type_expr, false);
}

fn member(self: *Lower, id: ir.TypeId, item: ir.Projection, tuple_member: bool, iteration: bool) Lower.Error!node.ExpressionId {
    const target_type = typeOf(self, item.target);
    const source_path = if (!iteration and raw(self, target_type, false)) try path(self, item.target) else null;
    const source = if (iteration) try self.expr(item.target) else source_path orelse try anchor(self, item.target);

    const name = if (tuple_member)
        try std.fmt.allocPrint(self.allocator, "{d}", .{item.index})

    else
        self.program.typeOf(target_type).object.at(item.index).name;

    const field_value = try self.field(source, name);
    const value = if (borrowed(self, item.target, name)) try emit.dereference(self, field_value) else field_value;

    return finish(self, id, target_type, value, result(self, id, target_type, source_path != null, true));
}

fn finish(self: *Lower, id: ir.TypeId, target_type: ir.TypeId, value: node.ExpressionId, representation: Result) Lower.Error!node.ExpressionId {
    return switch (representation) {
        .Direct => value,
        .Borrowed => list.borrowed(self, id, value),
        .Value => @import("../../state_value/conversion.zig").read(self, id, value),
        .Element => @import("../../state_value/elements.zig").expression(self, target_type, value),
    };
}

fn typeOf(self: *const Lower, id: ir.ExprId) ir.TypeId {
    return @fromBackingInt(self.program.expressions.types[@backingInt(id)]);
}

fn nested(self: *Lower, id: ir.ExprId) Lower.Error!?node.ExpressionId {
    const type_id = typeOf(self, id);

    if (!raw(self, type_id, true)) return null;

    return path(self, id);
}

fn anchor(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId {
    if (usesValue(self, id)) return @import("../../value_call/root.zig").expression(self, id);

    return self.expr(id);
}
