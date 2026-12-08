const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const Self = @This();
pub const Statements = @import("../../node/blocks.zig").Sequence;

pub const Resources = struct {
    context: *Self,
    previous: ?*const Resources,
    pub fn push(entry: *Resources, context: *Self) void {
        const lower = context.lowering;

        entry.* = .{ .context = context, .previous = lower.iteration_resources };
        lower.iteration_resources = entry;
    }
    pub fn pop(entry: *const Resources) void {
        const context = entry.context;
        const lowering = context.lowering;

        if (context.reads.len != 0) lowering.workspace.free(context.reads);

        lowering.iteration_resources = entry.previous;
    }
};

lowering: *Lower,
declarations: *Statements,

inline_lists: bool = false,
types: @import("../expression_map.zig").Map(ir.TypeId) = .empty,
symbols: @import("../members.zig") = .empty,
cache: @import("../expression_map.zig").Map(ir.ExprId) = .empty,
reads: []u64 = &.{},
argument: ?struct { id: ir.ExprId, value: node.ExpressionId } = null,
argument_binding: ?@import("../expression_map.zig").Map(ir.ExprId).Binding = null,
pub fn callWithArgument(context: *Self, id: ir.ExprId, prepared: anytype) Lower.Error!node.ExpressionId {
    const self = context.lowering;
    const operand: ir.ExprId = @fromBackingInt(prepared.operand);
    const arg_val: node.ExpressionId = @fromBackingInt(prepared.value);
    const binding = try self.cache.bind(self.allocator, operand, arg_val);
    const previous = context.argument;
    context.argument = .{ .id = operand, .value = arg_val };

    defer {
        binding.restore();

        context.argument = previous;
    }

    return if (prepared.iteration.value_call) try @import("../expressions/evaluate.zig").callValue(self, id) else try self.regular(id);
}
