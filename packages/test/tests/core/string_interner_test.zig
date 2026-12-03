const std = @import("std");
const zx = @import("zx");
const allocation_testing = @import("allocation_testing");
const StringInterner = zx.bytes.StringInterner;

fn runOnce(allocator: std.mem.Allocator) !void {
    var interner: StringInterner = .{};

    defer interner.deinit(allocator);

    var mirror: StringInterner = .{};

    defer mirror.deinit(allocator);

    const seeds = [_][]const u8{ "", "alpha", "a", "ab", "abc", "utf8_\xc3\xa9", &.{ 0xFF, 0x00, 0x80, 0xFE } };
    var ids: [seeds.len]zx.bytes.StringId = undefined;

    for (seeds, 0..) |seed, index| {
        ids[index] = try interner.intern(allocator, seed);

        try std.testing.expectEqual(@as(zx.bytes.StringId, @intCast(index)), ids[index]);
        try std.testing.expectEqual(ids[index], try mirror.intern(allocator, seed));
        try std.testing.expectEqual(ids[index], interner.find(seed).?);
    }

    try std.testing.expectEqual(@as(usize, seeds.len), interner.count());
    try std.testing.expectEqual(@as(?zx.bytes.StringId, null), interner.find("missing"));

    for (seeds, ids) |seed, expected| {
        try std.testing.expectEqual(expected, try interner.intern(allocator, seed));
        try std.testing.expectEqualSlices(u8, seed, interner.slice(expected));
    }

    var buf: [32]u8 = undefined;
    var index: usize = 0;

    while (index < 240) : (index += 1) {
        const key = std.fmt.bufPrint(&buf, "key_{d}", .{index}) catch unreachable;
        const id = try interner.intern(allocator, key);

        try std.testing.expectEqual(@as(zx.bytes.StringId, @intCast(seeds.len + index)), id);
        try std.testing.expectEqual(id, try mirror.intern(allocator, key));
    }

    try std.testing.expectEqual(@as(usize, seeds.len + 240), interner.count());

    for (seeds, ids) |seed, expected| {
        try std.testing.expectEqualSlices(u8, seed, interner.slice(expected));
    }

    try std.testing.expectEqualStrings("key_0", interner.slice(seeds.len));
    try std.testing.expectEqualStrings("key_239", interner.slice(seeds.len + 239));
}

test "StringInterner deduplicates, stays deterministic across growth, and handles binary slices" {
    try runOnce(std.testing.allocator);
}

test "StringInterner preserves invariants across all allocation failures" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, runOnce, .{});
}
