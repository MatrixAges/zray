const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const evaluation = @import("../expressions/evaluate.zig");
const publication = @import("../construction/publication.zig");
const StateConversion = @import("execution_abi").layouts.@"zig:ast_rows".StateConversion;
const Error = Lower.Error;
const Object = @FieldType(@FieldType(ir.ExpressionRow, "value"), "object");
const entry = @import("generated_lower_object_elements");

pub fn lower(self: *Lower, temporary: std.mem.Allocator, id: ir.ExprId, source: Object, layout_only: bool) Error!node.ExpressionId {
    const type_id = self.program.expression(id).type_id;
    const field_indices = source.fields.indices[0..source.fields.len];

    const input: std.meta.Child(entry.Input) = .{
        .frame = @ptrCast(self),
        .writer = @ptrCast(self),
        .expression_types = self.program.expressions.types,
        .id = @backingInt(id),
        .type_id = @backingInt(type_id),
        .layout_only = layout_only,
        .state_active = self.state_active,
        .selected = self.state_plan.selected[@backingInt(type_id)],
        .loop_states = if (self.loop_fields) |context| context.states else null,
        .borrowed = if (self.loop_fields) |context| context.borrowed else null,
        .projection_seed = if (self.loop_fields) |context| @backingInt(context.seed) else null,
        .projection_layout = if (self.loop_fields) |context| @backingInt(context.layout) else null,
        .evaluation = @ptrCast(source.evaluation),
        .field_indices = field_indices,
        .fields = source.fields.values[0..source.fields.len],
        .field_names = self.program.typeOf(type_id).object.names,
        .cache_reads = self.cache_reads,
    };

    return @fromBackingInt(entry.executeIn(temporary, &input) catch |err| return publication.failure(err));
}

pub fn observeOperand(frame_handle: *anyopaque, item: u32, reference: u32, iteration: bool) Error!u64 {
    const self = evaluation.borrow(frame_handle);
    const expression: ir.ExprId = @fromBackingInt(item);
    const value: node.ExpressionId = @fromBackingInt(reference);

    if (iteration) {
        const context = self.iteration_value.?;

        return context.cache.observe(self.allocator, expression, value, null, &context.reads);
    }

    return self.cache.observe(self.allocator, expression, value, self.cache_reads, null);
}

pub fn prepareObjectFields(allocator: std.mem.Allocator, frame: *anyopaque, id: u32) Error!?*const StateConversion {
    const lowering = evaluation.borrow(frame);
    var sequence = lowering.builder.statementSequence(allocator);

    errdefer sequence.deinit();

    const plan = (try @import("../object_update/matching.zig").match(lowering, allocator, @fromBackingInt(id), true)) orelse return null;
    const updated = try @import("../object_update/emit.zig").expression(lowering, allocator, plan, &sequence);
    const result = try allocator.create(StateConversion);

    result.* = .{ .root = @backingInt(updated), .parts = sequence.parts.items, .last = sequence.last };

    return result;
}
