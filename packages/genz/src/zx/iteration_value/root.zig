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

pub const LoopGuard = struct {
    const state_scope = @import("../state_value/root.zig").Scope;
    const Repr = @typeInfo(@typeInfo(@TypeOf(@import("../state_value/root.zig").enter)).@"fn".return_type.?).error_union.payload;

    lowering: *Lower,
    c_id: u32,
    s_id: u32,
    body_id: u32,
    body: Statements,
    drained: std.ArrayList(u64) = .empty,
    context: Self = undefined,
    resources: Resources = undefined,
    resources_open: bool = false,
    initial_scope: ?state_scope.Frame(.Iteration) = null,
    representation: Repr = null,
    fields: ?@import("../expressions/evaluate.zig").LoopProjection = null,
    capacities: ?Lower.LoopCapacities = null,
    step_scope: union(enum) { None, Projected: state_scope.Frame(.Projected), Ordinary: state_scope.Frame(.Deferred) } = .None,
    params: @import("../functions/context.zig").LoopParams = .{},
    previous_spans: ?*Statements,
    scoped_bindings: []const u32 = &.{},
    previous_bindings: ?*[]const u32,
    string_appends: ?Lower.StringAppendLoop = null,
    param_kind: enum { Plain, Stack, State, Deep } = .Plain,
    pub fn init(l: *Lower, extra: []const u32) LoopGuard {
        return .{ .lowering = l, .c_id = extra[1], .s_id = extra[2], .body_id = extra[5], .body = l.builder.statementSequence(l.workspace), .previous_spans = l.iteration_spans, .previous_bindings = l.scoped_bindings };
    }
    pub fn deinit(self: *LoopGuard) void {
        const l = self.lowering;

        @import("../expressions/evaluate.zig").restoreLoopUpdate(self);

        if (self.initial_scope) |s| s.restore();

        self.params.release(l, self.c_id, self.s_id);
        if (self.representation) |s| s.restore();

        self.body.deinit();
        l.cache.removeKeys(self.scoped_bindings);

        l.scoped_bindings = self.previous_bindings;

        if (self.resources_open) self.resources.pop();

        self.drained.deinit(l.workspace);

        l.iteration_spans = self.previous_spans;
    }
};
