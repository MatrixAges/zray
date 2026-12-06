const std = @import("std");
const program = @import("program");
const options = @import("options");
const WorkerFailure = @import("worker_failure.zig");
const Tracking = @import("tracking.zig");

fn check(allocator: std.mem.Allocator, missing: []const u64, expected: ?anyerror) !void {
    var input_values: [8192]u64 = undefined;

    for (&input_values, 0..) |*value, index| value.* = index;

    const input: program.Input = .{ .values = &input_values, .missing = missing };
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    if (expected) |err| {
        try std.testing.expectError(err, program.execute(&arena, input));
    } else {
        const output = try program.execute(&arena, input);

        try std.testing.expectEqual(input_values.len, output.len);
        for (output, 0..) |value, index| try std.testing.expectEqual(index + 1, value);
    }

    for (input_values, 0..) |value, index| try std.testing.expectEqual(index, value);
}

test "RX parallel Task discarded branch error propagates after allocating sibling runs" {
    var tracking = Tracking{ .child = std.testing.allocator };

    try check(tracking.allocator(), &.{}, error.IndexOutOfBounds);
    try std.testing.expectEqual(@as(usize, 1), tracking.workers());
}

test "RX parallel Task discarded successful branch does not change returned sibling" {
    try check(std.testing.allocator, &.{23}, null);
}

test "RX parallel Task selects simultaneous errors in declaration order" {
    var failing = WorkerFailure{ .child = std.testing.allocator, .parent = std.Thread.getCurrentId() };
    var tracking = Tracking{ .child = failing.allocator() };

    try check(tracking.allocator(), &.{}, if (options.allocation_first) error.OutOfMemory else error.IndexOutOfBounds);
    try std.testing.expect(failing.failed.load(.monotonic));
    try std.testing.expectEqual(@as(usize, 1), tracking.workers());
}

test "RX parallel Task allocation error propagates past successful discarded sibling" {
    var failing = WorkerFailure{ .child = std.testing.allocator, .parent = std.Thread.getCurrentId() };

    try check(failing.allocator(), &.{23}, error.OutOfMemory);
    try std.testing.expect(failing.failed.load(.monotonic));
}

test "RX parallel Task later request succeeds after failed request arena is released" {
    try check(std.testing.allocator, &.{}, error.IndexOutOfBounds);
    try check(std.testing.allocator, &.{7}, null);
}
