const std = @import("std");
const program = @import("program");
const host = @import("host");
const check = @import("capture_check");

test "try! evaluates directly to the scalar payload type" {
    try check.output(2, 12, 1);
}

test "try! propagates NativeFailure from a fallible native call" {
    try check.failure(0, error.NativeFailure, 1);
}

test "try! propagates MissingValue from a fallible native call" {
    try check.failure(1, error.MissingValue, 1);
}

test "direct scalar try! introduces no result wrapper allocation" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
    var arena = std.heap.ArenaAllocator.init(failing.allocator());

    defer arena.deinit();
    host.reset();

    try std.testing.expectEqual(@as(u64, 12), try program.execute(&arena, 2));
    try std.testing.expectEqual(@as(usize, 1), host.calls);
    try std.testing.expect(!failing.has_induced_failure);
    try std.testing.expectEqual(@as(usize, 0), failing.allocated_bytes);
}
