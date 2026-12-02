const std = @import("std");
const program = @import("program");
const allocation_testing = @import("allocation_testing");

fn runOnce(memory: std.mem.Allocator) !void {
    var arena = std.heap.ArenaAllocator.init(memory);

    defer arena.deinit();

    const rows = [_]u64{ 1, 2 };

    const raw = try program.execute(&arena, &.{
        .limit = 4,
        .rows = &rows,
    });

    const actual = if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;

    try std.testing.expectEqual(@as(u64, 11), actual.pre_acc);
    try std.testing.expectEqual(@as(u64, 77), actual.direct.tag);
    try std.testing.expectEqual(@TypeOf(actual.direct.phase).Done, actual.direct.phase);
    try std.testing.expectEqual(@as(u64, 4), actual.direct.step);
    try std.testing.expectEqual(@as(u64, 19), actual.direct.acc);
    try std.testing.expectEqualSlices(u64, &.{ 5, 8 }, actual.direct.rows);
    try std.testing.expectEqual(@as(u64, 77), actual.aliased.tag);
    try std.testing.expectEqual(@TypeOf(actual.aliased.phase).Done, actual.aliased.phase);
    try std.testing.expectEqual(@as(u64, 4), actual.aliased.step);
    try std.testing.expectEqual(@as(u64, 19), actual.aliased.acc);
    try std.testing.expectEqualSlices(u64, &.{ 5, 8 }, actual.aliased.rows);
    try std.testing.expectEqual(@as(u64, 77), actual.literal.tag);
    try std.testing.expectEqual(@TypeOf(actual.literal.phase).Done, actual.literal.phase);
    try std.testing.expectEqual(@as(u64, 4), actual.literal.step);
    try std.testing.expectEqual(@as(u64, 66), actual.literal.acc);
    try std.testing.expectEqualSlices(u64, &.{ 21, 22 }, actual.literal.rows);
}

test "loop.next cross-call state threading produces exact state across direct, aliased, and literal step calls" {
    try runOnce(std.testing.allocator);
}

test "state threading releases all allocations on allocation failure" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, runOnce, .{});
}
