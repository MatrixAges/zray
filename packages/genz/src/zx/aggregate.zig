const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../node.zig");
const Lower = @import("lower.zig");
const object_fields = @import("aggregate/object.zig");
const operands = Operands;

pub fn object(self: *Lower, id: ir.ExprId, value: @FieldType(@FieldType(ir.ExpressionRow, "value"), "object")) Lower.Error!node.ExpressionId {
    return objectMode(self, id, value, false);
}

pub fn objectValue(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId {
    return objectMode(self, id, self.program.expression(id).value.object, true);
}

fn objectMode(self: *Lower, id: ir.ExprId, value: @FieldType(@FieldType(ir.ExpressionRow, "value"), "object"), layout: bool) Lower.Error!node.ExpressionId {
    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: @TypeOf(self.cache).SnapshotBuffer = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const temporary = memory.allocator();
    const saved = try self.cache.snapshot(temporary, value.evaluation);

    defer self.cache.restore(self.allocator, value.evaluation, saved);

    if (operands.generated) return @import("aggregate/object_execution.zig").lower(self, temporary, id, value, layout);

    var body: std.ArrayList(node.Statement) = .empty;
    const length = value.evaluation.len;
    const counts = try temporary.alloc(u64, length);
    const references = try temporary.alloc(node.ExpressionId, length);

    for (value.evaluation, counts, references) |item, *count, *reference| {
        const name = try self.fresh("operand");
        const expression = try self.expr(item);

        try body.append(self.allocator, .{ .constant = .{ .name = name, .value = expression } });

        reference.* = try self.builder.identifier(name);
        count.* = self.cache_reads[@backingInt(item)];

        try self.cache.put(self.allocator, item, reference.*);
    }

    const observation: operands.Observation = .{
        .evaluation = value.evaluation,
        .prior = counts,
        .references = references,
    };

    const update = @import("object_update/seed.zig");
    const updated = if (update.matchEvaluated(self, id)) |change| try update.lower(self, change, &body) else null;
    const type_id = self.program.expression(id).type_id;

    const plan = try @import("aggregate/layout.zig").plan(self, temporary, .{
        .id = id,
        .type_id = type_id,
        .layout_only = layout,
        .updated = updated != null,
        .indices = value.fields.indices[0..value.fields.len],
    });

    if (updated) |result| {
        try operands.retire(self, temporary, &body, observation);

        return finish(self, &body, if (plan.construct) try self.construct(type_id, result) else result);
    }

    const field_names = self.program.typeOf(type_id).object.names;
    const fields = try object_fields.allocate(self, temporary, value.fields.len);

    for (0..value.fields.len) |index| {
        const field = value.fields.at(index);
        const expression = try self.expr(field.value);

        const represented = switch (plan.field(index, field.index)) {
            .Direct => expression,
            .Borrowed => try @import("aggregate/borrowed.zig").field(self, expression, plan.projection.?.seed, field_names[field.index]),
            .Pointer => try @import("state_value/conversion.zig").convert(self, &body, self.program.expression(field.value).type_id, try bind(self, &body, expression), .pointer),
        };

        fields[index] = object_fields.operand(field_names, field.index, represented);
    }

    try operands.retire(self, temporary, &body, observation);

    const object_type = if (plan.projection) |projection| projection.layout else try self.layoutExpr(type_id);

    const result = try object_fields.lower(self, temporary, .{
        .type_expr = object_type,
        .names = field_names,
        .indices = value.fields.indices,
        .fields = fields,
    });

    return finish(self, &body, if (plan.construct) try self.construct(type_id, result) else result);
}

pub fn bind(self: *Lower, body: anytype, expression: node.ExpressionId) Lower.Error!node.ExpressionId {
    if (!@import("genz_options").generated_analysis) return @import("aggregate/binding_seed.zig").bind(self, body, expression);

    return @import("aggregate/binding.zig").bind(self, body, expression);
}

pub fn finish(self: *Lower, body: anytype, result: node.ExpressionId) Lower.Error!node.ExpressionId {
    const span = try self.builder.finishStatements(body);

    return finishStored(self, span, result, null);
}

pub fn finishGuarded(self: *Lower, body: anytype, condition: node.ExpressionId, value: node.ExpressionId, fallback: node.ExpressionId) Lower.Error!node.ExpressionId {
    const span = try self.builder.finishStatements(body);

    return finishStored(self, span, value, .{ .condition = condition, .fallback = fallback });
}

pub const Guard = @import("aggregate/binding.zig").Guard;

/// The block ends at the current statement tail.
pub fn finishStored(self: *Lower, body: node.Block, value: node.ExpressionId, guard: ?Guard) Lower.Error!node.ExpressionId {
    std.debug.assert(@as(usize, body.start) + body.len == self.builder.nodes.statements.tags.items.len);

    if (!@import("genz_options").generated_analysis) {
        const result = if (guard) |check| try self.builder.expression(.{ .conditional = .{
            .condition = check.condition,
            .yes = value,
            .no = check.fallback,
        } }) else value;

        return @import("aggregate/binding_seed.zig").finish(self, body, result);
    }

    return @import("aggregate/binding.zig").finish(self, body, value, guard);
}

pub const Operands = struct {
    pub const generated = @import("genz_options").generated_analysis;

    pub const Observation = struct {
        evaluation: []const ir.ExprId,
        prior: []const u64,
        references: []const node.ExpressionId,
    };
    pub fn retire(self: *Lower, scratch: std.mem.Allocator, body: anytype, observation: Observation) Lower.Error!void {
        _ = scratch;

        for (observation.evaluation, observation.prior, observation.references) |item, prior, reference| {
            if (self.cache_reads[@backingInt(item)] == prior) try body.append(self.allocator, .{ .discard = reference });
        }
    }
};
