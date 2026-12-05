const std = @import("std");
const zx = @import("zx");
const Lower = @import("../lower.zig");
const task = @import("../tasks/worker.zig").TaskStart;
const consumer = @import("../iteration_consumer.zig").Execution;

pub fn resolve(self: *Lower, allocator: std.mem.Allocator, request: anytype, comptime Receipt: type) Lower.Error!Receipt {
    var receipt = std.mem.zeroes(Receipt);

    if (request.borrow) |pending| {
        const Result = std.meta.Child(@typeInfo(@FieldType(Receipt, "borrowed")).optional.child);
        receipt.borrowed = try @import("../invocation/execute.zig").BorrowedArgument.resolve(self, allocator, pending, Result);
    } else if (request.task) |pending| {
        const Started = std.meta.Child(@typeInfo(@FieldType(Receipt, "task")).optional.child);
        const started = try task.emit(self, allocator, zx.columns.pointer(task.LaunchSource, pending));
        const result = try allocator.create(Started);
        result.* = zx.columns.view(Started, started);
        receipt.task = result;
    } else if (request.consumer) |pending| {
        receipt.consumer = try consumer.consume(self, allocator, zx.columns.pointer(consumer.Source, pending));
    } else if (@hasField(@TypeOf(request.*), "observe") and request.observe != null) {
        const obs = request.observe.?;

        receipt.prior = try self.cache.observe(self.allocator, @fromBackingInt(obs.key), @fromBackingInt(obs.reference), self.cache_reads);
    } else {
        const expr = request.expression.?;

        if (@hasField(@TypeOf(expr.*), "capture_symbol") and expr.capture_symbol != null) {
            const sym = expr.capture_symbol.?;
            const prev_used = self.used[sym];
            self.used[sym] = false;
            receipt.expression = @backingInt(try @import("operand.zig").lower(self, expr));
            receipt.capture_unused = !self.used[sym];
            self.used[sym] = prev_used or self.used[sym];
        } else {
            receipt.expression = @backingInt(try @import("operand.zig").lower(self, expr));
        }
    }

    return receipt;
}
