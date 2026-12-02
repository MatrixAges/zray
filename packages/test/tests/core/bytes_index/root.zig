const std = @import("std");
const program = @import("program");
const allocation_testing = @import("allocation_testing");

fn runOnce(memory: std.mem.Allocator) !void {
    var arena = std.heap.ArenaAllocator.init(memory);

    defer arena.deinit();

    const seed_keys = [_][]const u8{ "", "alpha", "a", "ab", "abc", "utf8_\xc3\xa9" };
    const binary_key = [_]u8{ 0xFF, 0x00, 0x80, 0xFE };

    const raw = try program.execute(&arena, &.{
        .seed_keys = &seed_keys,
        .lookup_missing = "never_inserted",
        .binary_key = &binary_key,
        .insert_count = 220,
    });

    const actual = if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;

    try std.testing.expectEqual(@as(u64, 0), actual.pre_sized_count);
    try std.testing.expectEqual(@as(u32, 0), actual.empty_id);
    try std.testing.expect(!actual.dup_inserted);
    try std.testing.expectEqual(@as(u32, 0), actual.dup_id);
    try std.testing.expectEqual(@as(u64, seed_keys.len), actual.seed_count);
    try std.testing.expectEqual(@as(?u32, 1), actual.found_second);
    try std.testing.expectEqual(@as(?u32, null), actual.missing_id);
    try std.testing.expectEqualStrings("alpha", actual.second_text.?);
    try std.testing.expectEqual(@as(?[]const u8, null), actual.out_of_range_text);
    try std.testing.expectEqual(@as(?[]const u8, null), actual.out_of_range_slice);
    try std.testing.expectEqual(@as(u32, @intCast(seed_keys.len)), actual.binary_id);
    try std.testing.expectEqualSlices(u8, &binary_key, actual.binary_roundtrip.?);
    try std.testing.expectEqual(@as(?[]const u8, null), actual.binary_text);
    try std.testing.expectEqual(@as(u64, seed_keys.len + 1 + 220), actual.total_count);
    try std.testing.expect(actual.deterministic_equal);
    try std.testing.expectEqual(@as(u32, @intCast(seed_keys.len + 220)), actual.last_id);
    try std.testing.expectEqualStrings("alpha", actual.last_text.?);
}

test "BytesIndex interns, resizes, detects collisions, handles binary UTF-8, and preserves determinism" {
    try runOnce(std.testing.allocator);
}

test "BytesIndex releases all allocations on allocation failure" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, runOnce, .{});
}
