const std = @import("std");
const program = @import("program");
const allocation_testing = @import("allocation_testing");

fn runOnce(memory: std.mem.Allocator) !void {
    var arena = std.heap.ArenaAllocator.init(memory);

    defer arena.deinit();

    const input_rows = [_]u64{ 10, 20 };
    const row0_cells = [_]u64{ 1, 2 };
    const row1_cells = [_]u64{ 3, 4 };
    const mat0 = [_]u64{ 100, 200 };
    const mat1 = [_]u64{ 300, 400 };
    const matrix = [_][]const u64{ &mat0, &mat1 };

    const raw = try program.execute(&arena, &.{
        .limit = 3,
        .delta = 4,
        .rows = &input_rows,
        .nested = &.{ .rows = &.{
            &.{ .tag = 7, .cells = &row0_cells },
            &.{ .tag = 8, .cells = &row1_cells },
        } },
        .matrix = &matrix,
    });

    const actual = if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;

    try std.testing.expectEqual(@TypeOf(actual.phase).Done, actual.phase);
    try std.testing.expectEqual(@as(u64, 0), actual.slot);
    try std.testing.expectEqual(@as(u64, 12), actual.total);
    try std.testing.expectEqualSlices(u64, &.{ 20, 25 }, actual.rows);
    try std.testing.expectEqual(@as(u64, 17), actual.nested.rows[0].tag);
    try std.testing.expectEqualSlices(u64, &.{ 1, 100 }, actual.nested.rows[0].cells);
    try std.testing.expectEqual(@as(u64, 13), actual.nested.rows[1].tag);
    try std.testing.expectEqualSlices(u64, &.{ 3, 101 }, actual.nested.rows[1].cells);
    try std.testing.expectEqualSlices(u64, &.{ 120, 200 }, actual.matrix[0]);
    try std.testing.expectEqualSlices(u64, &.{ 310, 400 }, actual.matrix[1]);
    try std.testing.expectEqual(@as(u64, 8), actual.post_sum);
}

test "loop.next lowers deep static paths and nested indexed writes accurately" {
    try runOnce(std.testing.allocator);
}

test "deep state updates release all allocations on allocation failure" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, runOnce, .{});
}
