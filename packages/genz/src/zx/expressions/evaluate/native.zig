const ir = @import("zx").ir;
const Lower = @import("../../lower.zig");
const evaluate = @import("../evaluate.zig");
const borrow = evaluate.borrow;
const Error = Lower.Error;
const aggregate = @import("../../aggregate.zig");
const collections = @import("../../collections/workflow.zig");
const scope = @import("../../scope.zig");
const iteration = @import("../../iteration.zig");
const mode_types = @import("../../iteration_value/types.zig");
const value_call = @import("../../value_call/root.zig");

pub fn lowerExpression(frame: *anyopaque, id: u32, checked: bool, cached: ?u32, access: ?evaluate.Api.ExpressionAccess, capture: ?*const evaluate.Api.OperandCapture) Error!u32 {
    const self = borrow(frame);
    const expression: ir.ExprId = @fromBackingInt(id);
    const probe: @import("../../expression_map.zig").Probe = .{ .checked = checked, .value = cached };

    if (access) |mode| return @backingInt(switch (mode) {
        .Regular => try self.regularWithCache(expression, probe),
        .Value => try value_call.expression(self, expression),
    });

    const previous = self.capture;

    if (capture) |boundary| {
        self.capture = .{
            .name = boundary.name,
            .label = boundary.label,
            .failure = @fromBackingInt(boundary.failure),
        };
    }

    defer if (capture != null) {
        self.capture = previous;
    };

    return @backingInt(try self.exprWithCache(expression, probe));
}

pub fn retainLoweringText(frame: *anyopaque, text: []const u8) Error![]const u8 {
    return borrow(frame).allocator.dupe(u8, text);
}

pub fn finishGeneratedAst(frame: *anyopaque, serial: ?u64, uses_allocator: bool) void {
    const self = borrow(frame);

    if (serial) |value| self.serial = @intCast(value);

    self.uses_allocator = self.uses_allocator or uses_allocator;
}

pub fn lowerTerm(frame: *anyopaque, id: u32, operation: evaluate.Api.LowerTerm) Error!u32 {
    const self = borrow(frame);

    if (operation == .FunctionReference) return @backingInt(try self.functionReference(@fromBackingInt(id)));

    const expression: ir.ExprId = @fromBackingInt(id);
    const row = self.program.expression(expression);

    return @backingInt(switch (operation) {
        .FunctionReference => unreachable,
        .Match => try @import("../../match.zig").lower(self, row.value.match_expr),
        .ValueMatch => try @import("../../match.zig").lowerValue(self, row.value.match_expr),
        .Object => try aggregate.object(self, expression, row.value.object),
        .ValueObject => try aggregate.objectValue(self, expression),
        .ValueSequence => try @import("../../aggregate/sequence.zig").lower(self, expression, row, row.value.tuple, true),
        .BufferedList => try @import("../../iteration_value/list.zig").lower(self.iteration_value.?, row.type_id, row.value.list),
        .BufferedAggregate => try @import("../../iteration_value/list.zig").Aggregate.lower(self.iteration_value.?, expression),
        .Collection => try collections.run(self, expression, null, false),
        .CollectionLayout => try collections.run(self, expression, try self.layoutExpr(row.type_id), false),
        .BufferedCollection => try collections.run(self, expression, try mode_types.get(self.iteration_value.?, row.type_id), false),
        .RemovedCollection => try collections.run(self, expression, null, true),
        .Update => try @import("../../list_update.zig").lower(self, expression),
        .Transform => try @import("../../transform.zig").lower(self, expression, row.value.transform),
        .Scope => try scope.lower(self, row.value.scope),
        .ValueScope => try scope.lowerValue(self, row.value.scope),
        .BufferedScope => try @import("../../scope/execute.zig").iteration(self.iteration_value.?, row.value.scope),
        .Iteration => try iteration.lower(self, expression, row.value.iteration),
        .ValueIteration => try iteration.lowerValue(self, expression, row.value.iteration),
        .DiscardIteration => try iteration.discard(self, expression),
        .Call => try @import("../../regular_call/root.zig").lower(self, row.value.call),
        .ValueCall => try value_call.invocation(self, row.value.call),
        .BufferedCall, .BufferedValueCall => try @import("../../iteration_value/invocation.zig").lower(self.iteration_value.?, expression, row, operation == .BufferedValueCall),
    });
}

pub fn invalidLowering() u32 {
    unreachable;
}
