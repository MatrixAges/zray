const ir = @import("zx").ir;
const Lower = @import("../../lower.zig");
const evaluate = @import("../evaluate.zig");
const borrow = evaluate.borrow;
const Mode = evaluate.Api.Representation;
const Error = Lower.Error;
const aggregate = @import("../../aggregate.zig");
const collections = @import("../../collections.zig");
const scope = @import("../../scope.zig");
const iteration = @import("../../iteration.zig");
const mode_types = @import("../../iteration_value/types.zig");
const value_call = @import("../../value_call/root.zig");

pub fn lowerExpression(frame: *anyopaque, id: u32, checked: bool, cached: ?u32) Error!u32 {
    return @backingInt(try borrow(frame).exprWithCache(@fromBackingInt(id), .{ .checked = checked, .value = cached }));
}

pub fn lowerExplicitExpression(frame: *anyopaque, id: u32, checked: bool, cached: ?u32, value: bool) Error!u32 {
    const self = borrow(frame);
    const expression: ir.ExprId = @fromBackingInt(id);

    if (value) return @backingInt(try value_call.expression(self, expression));

    return @backingInt(try self.regularWithCache(expression, .{ .checked = checked, .value = cached }));
}

pub fn retainLoweringText(frame: *anyopaque, text: []const u8) Error![]const u8 {
    return borrow(frame).allocator.dupe(u8, text);
}

pub fn finishGeneratedAst(frame: *anyopaque, serial: ?u64, uses_allocator: bool) void {
    const self = borrow(frame);

    if (serial) |value| self.serial = @intCast(value);

    self.uses_allocator = self.uses_allocator or uses_allocator;
}

pub fn lowerCapture(frame: *anyopaque, id: u32, value: bool) Error!u32 {
    const self = borrow(frame);
    const row = self.program.expression(@fromBackingInt(id));
    const capture = @import("../../capture.zig");

    return @backingInt(if (value) try capture.lowerValue(self, row.type_id, row.value.capture) else try capture.lower(self, row.type_id, row.value.capture));
}

pub fn lowerMatch(frame: *anyopaque, id: u32, value: bool) Error!u32 {
    const self = borrow(frame);
    const selected = self.program.expression(@fromBackingInt(id)).value.match_expr;
    const selection = @import("../../match.zig");

    return @backingInt(if (value) try selection.lowerValue(self, selected) else try selection.lower(self, selected));
}

pub fn lowerAggregate(frame: *anyopaque, id: u32, mode: Mode) Error!u32 {
    const self = borrow(frame);
    const expression: ir.ExprId = @fromBackingInt(id);
    const row = self.program.expression(expression);

    if (mode == .Iteration) return @backingInt(if (row.value == .list)
        try @import("../../iteration_value/list.zig").lower(self.iteration_value.?, row.type_id, row.value.list)
    else
        try @import("../../iteration_value/list.zig").Aggregate.lower(self.iteration_value.?, expression));

    return @backingInt(switch (row.value) {
        .object => |value| if (mode == .Value) try aggregate.objectValue(self, expression) else try aggregate.object(self, expression, value),
        .list, .tuple, .template => |items| try @import("../../aggregate/sequence.zig").lower(self, expression, row, items, mode == .Value),
        else => unreachable,
    });
}

pub fn lowerCollection(frame: *anyopaque, id: u32, mode: evaluate.Api.CollectionAccess) Error!u32 {
    const self = borrow(frame);
    const expression: ir.ExprId = @fromBackingInt(id);

    if (mode == .Removed) return @backingInt(try collections.lowerRemoved(self, expression));
    if (mode == .Update) return @backingInt(try @import("../../list_update.zig").lower(self, expression));

    const type_id: ir.TypeId = @fromBackingInt(self.program.expressions.types[id]);

    return @backingInt(switch (mode) {
        .Regular => try collections.lower(self, expression),
        .Value => try collections.lowerValue(self, expression, try self.layoutExpr(type_id)),
        .Removed, .Update => unreachable,
        .Iteration => try collections.lowerValue(self, expression, try mode_types.get(self.iteration_value.?, type_id)),
    });
}

pub fn lowerTransform(frame: *anyopaque, id: u32) Error!u32 {
    const self = borrow(frame);
    const expression: ir.ExprId = @fromBackingInt(id);

    return @backingInt(try @import("../../transform.zig").lower(self, expression, self.program.expression(expression).value.transform));
}

pub fn lowerScope(frame: *anyopaque, id: u32, mode: Mode) Error!u32 {
    const self = borrow(frame);
    const value = self.program.expression(@fromBackingInt(id)).value.scope;

    return @backingInt(switch (mode) {
        .Regular => try scope.lower(self, value),
        .Value => try scope.lowerValue(self, value),
        .Iteration => try @import("../../iteration_value/scope.zig").lower(self.iteration_value.?, value),
    });
}

pub fn lowerIteration(frame: *anyopaque, id: u32, result: evaluate.Api.IterationResult) Error!u32 {
    const self = borrow(frame);
    const expression: ir.ExprId = @fromBackingInt(id);
    const loop = self.program.expression(expression).value.iteration;

    return @backingInt(switch (result) {
        .Regular => try iteration.lower(self, expression, loop),
        .Value => try iteration.lowerValue(self, expression, loop),
        .Discard => try iteration.discard(self, expression),
    });
}

pub fn lowerCall(frame: *anyopaque, id: u32, mode: Mode, value: bool) Error!u32 {
    const self = borrow(frame);
    const expression: ir.ExprId = @fromBackingInt(id);
    const row = self.program.expression(expression);

    return @backingInt(switch (mode) {
        .Regular => try @import("../../regular_call/root.zig").lower(self, row.value.call),
        .Value => try value_call.invocation(self, row.value.call),
        .Iteration => try @import("../../iteration_value/invocation.zig").lower(self.iteration_value.?, expression, row, value),
    });
}

pub fn invalidLowering() u32 {
    unreachable;
}
