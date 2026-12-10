const std = @import("std");
const program = @import("program");
const abi = @import("abi");
const allocation_testing = @import("allocation_testing");

fn runOnce(memory: std.mem.Allocator) !void {
    var arena = std.heap.ArenaAllocator.init(memory);

    defer arena.deinit();

    const seed_keys = [_][]const u8{ "", "alpha", "a", "ab", "abc", "utf8_\xc3\xa9" };
    const binary_key = [_]u8{ 0xFF, 0x00, 0x80, 0xFE };

    const raw = try program.execute(&arena, .{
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

    const Slice = abi.zx.Slice(u64);
    const empty: Slice = .{};
    const seed = [_]u64{ 11, 23 };
    const borrowed = Slice.fromSlice(&seed, 0);

    try std.testing.expectEqual(@as(usize, 3 * @sizeOf(usize)), @sizeOf(Slice));
    try std.testing.expectEqual(@as(usize, 0), empty.view().len);
    try std.testing.expectEqual(@as(usize, 0), borrowed.cap);
    try std.testing.expectEqual(@as([*]const u64, &seed), borrowed.view().ptr);

    var backing: [512]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&backing);
    const allocator = fixed.allocator();
    const reserved = try abi.zx.reserveExclusive(u64, allocator, borrowed, seed.len, true, 0);
    const same = try abi.zx.reserveExclusive(u64, allocator, reserved, seed.len, true, 0);
    const grown = try abi.zx.reserveExclusive(u64, allocator, same, 9, true, 0);

    try std.testing.expectEqual(@as(usize, 8), reserved.cap);
    try std.testing.expectEqual(reserved.ptr, same.ptr);
    try std.testing.expectEqual(reserved.ptr, grown.ptr);
    try std.testing.expectEqual(@as(usize, 9), grown.len);
    try std.testing.expectEqual(@as(usize, 12), grown.cap);
    try std.testing.expectEqualSlices(u64, &seed, grown.view()[0..seed.len]);

    _ = try allocator.alloc(u64, 1);
    var initialized = grown;
    initialized.len = seed.len;
    const moved = try abi.zx.reserveExclusive(u64, allocator, initialized, 13, true, 0);

    try std.testing.expectEqual(@as(usize, 18), moved.cap);
    try std.testing.expect(moved.ptr != grown.ptr);
    try std.testing.expectEqualSlices(u64, &seed, moved.view()[0..seed.len]);
}

test "BytesIndex releases all allocations on allocation failure" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, runOnce, .{});
}
