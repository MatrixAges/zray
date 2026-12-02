const std = @import("std");
const zx = @import("zx");
const Lower = @import("../lower.zig");
const publication = @import("../construction/publication.zig");
const operand = @import("operand.zig");

pub fn run(comptime entry: type, self: *Lower, id: zx.ir.ExprId, allocator: std.mem.Allocator, input: *std.meta.Child(entry.Input)) Lower.Error!std.meta.Child(entry.Output) {
    var initial = try @import("exchange.zig").run(entry, self, allocator, input, null);

    while (initial.conditional) |state| {
        if (state.expression) |expression| {
            var result = initial.*;
            result.expression = expression;

            return result;
        }

        input.conditional = &.{ .pending = state.pending.?, .value = @backingInt(try operand.lower(self, state.operand.?)) };
        initial = entry.executeIn(allocator, input) catch |err| return publication.failure(err);
    }

    var captured: std.meta.Child(@typeInfo(@FieldType(@TypeOf(input.*), "captured")).optional.child) = undefined;

    if (initial.capture) |plan| {
        const value = try operand.captured(self, @fromBackingInt(plan.child), plan.boundary, .{});
        captured = .{ .plan = plan, .value = @backingInt(value) };
        input.captured = &captured;
    } else if (initial.child) |child| {
        const value = try self.exprWithCache(id, .{ .checked = child.probe.checked, .value = child.probe.value });

        if (!child.dereference) {
            var result = initial.*;
            result.expression = @backingInt(value);

            return result;
        }

        input.dereference = @backingInt(value);
    } else {
        return initial.*;
    }

    return (entry.executeIn(allocator, input) catch |err| return publication.failure(err)).*;
}
