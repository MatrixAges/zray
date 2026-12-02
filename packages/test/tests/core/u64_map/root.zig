const std = @import("std");
const program = @import("program");
const allocation_testing = @import("allocation_testing");

fn runOnce(memory: std.mem.Allocator) !void {
    var arena = std.heap.ArenaAllocator.init(memory);

    defer arena.deinit();

    const raw = try program.execute(&arena, &.{
        .insert_count = 240,
        .churn_count = 160,
    });

    const actual = if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;

    try std.testing.expectEqual(@as(u64, 128), actual.pre_sized_capacity);
    try std.testing.expectEqual(@as(?u32, 10), actual.zero_val);
    try std.testing.expectEqual(@as(?u32, 20), actual.max_val);
    try std.testing.expect(!actual.upsert_inserted);
    try std.testing.expectEqual(@as(?u32, 10), actual.upsert_prev);
    try std.testing.expectEqual(@as(?u32, 99), actual.zero_after_upsert);
    try std.testing.expect(actual.removed_hit);
    try std.testing.expectEqual(@as(?u32, 99), actual.removed_prev);
    try std.testing.expect(!actual.missing_removed);
    try std.testing.expectEqual(@as(?u32, null), actual.zero_after_remove);
    try std.testing.expectEqual(@as(?u32, 20), actual.max_after_zero_remove);
    try std.testing.expectEqual(@as(u64, 241), actual.final_count);
    try std.testing.expect(actual.final_capacity >= 512);
    try std.testing.expect(actual.rehash_cleared_tombstones);
    try std.testing.expect(actual.all_churn_valid);
    try std.testing.expect(actual.deterministic_equal);
}

test "U64Map handles sentinels, collisions, upserts, tombstone reuse/rehash, and resizing" {
    try runOnce(std.testing.allocator);
}

test "U64Map releases all allocations on allocation failure" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, runOnce, .{});
}
