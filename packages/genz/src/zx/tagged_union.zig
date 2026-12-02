const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../node.zig");
const Lower = @import("lower.zig");

pub fn value(self: *Lower, id: ir.ExprId, layout: bool) Lower.Error!node.ExpressionId {
    const row = self.program.expression(id);
    const uv = row.value.union_value;
    const name = self.program.typeOf(row.type_id).tagged_union.variants.at(uv.variant).name;

    const payload = if (uv.payload) |p| blk: {
        const expr = try self.expr(p);

        break :blk if (self.state_active) try @import("state_value/conversion.zig").convertPointer(self, self.program.expression(p).type_id, expr) else expr;
    } else try self.builder.expression(.unit);

    const fields = try self.allocator.dupe(node.Field, &.{.{ .name = name, .value = payload }});
    const obj = try self.builder.expression(.{ .object = .{ .type_expr = try self.layoutExpr(row.type_id), .fields = fields } });

    return if (layout) obj else self.construct(row.type_id, obj);
}

pub fn matchExpr(self: *Lower, id: ir.ExprId, layout: bool) Lower.Error!node.ExpressionId {
    const row = self.program.expression(id).value.union_match;
    const u = self.program.typeOf(self.program.expression(row.subject).type_id).tagged_union;
    const subj = try self.dereference(try self.expr(row.subject));
    const arms = try self.allocator.alloc(node.SelectionArm, row.arms.len + @intFromBool(row.fallback != null));
    const values = @import("invocation/execute.zig").Value;

    for (0..row.arms.len) |i| {
        const arm = row.arms.at(i);
        const cap = if (arm.symbol) |sym| self.names[@backingInt(sym)] else null;
        const prev_used = if (arm.symbol) |sym| self.used[@backingInt(sym)] else false;

        if (arm.symbol) |sym| self.used[@backingInt(sym)] = false;

        const res = if (layout) try values.expression(self, arm.result) else try self.expr(arm.result);
        const wrapped = if (arm.symbol != null and !self.used[@backingInt(arm.symbol.?)]) try @import("aggregate.zig").discard(self, cap.?, res) else res;

        if (arm.symbol) |sym| self.used[@backingInt(sym)] = prev_used or self.used[@backingInt(sym)];

        arms[i] = .{ .value = try self.builder.expression(.{ .enum_literal = u.variants.at(arm.variant).name }), .capture = cap, .result = wrapped };
    }

    if (row.fallback) |fb| arms[row.arms.len] = .{ .result = if (layout) try values.expression(self, fb) else try self.expr(fb) };

    return self.builder.expression(.{ .selection = .{ .subject = subj, .arms = arms } });
}
