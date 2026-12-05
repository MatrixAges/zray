const std = @import("std");
const allocation_testing = @import("allocation_testing");
const params = @import("standard").url_search_params;
const Entries = @typeInfo(@TypeOf(params.stringify)).@"fn".param_types[1].?;
const Operation = enum { sort, remove_key, remove_value, remove_absent };

fn check(allocator: std.mem.Allocator, operation: Operation) !void {
    const input: Entries = &.{ &.{ .key = "b", .value = "0" }, &.{ .key = "a", .value = "1" }, &.{ .key = "b", .value = "2" }, &.{ .key = "a", .value = "3" } };

    const output = if (operation == .sort)
        try params.sort(allocator, input)
    else
        try params.remove(allocator, &.{ .entries = input, .key = if (operation == .remove_absent) "missing" else "a", .value = if (operation == .remove_value) "1" else null });

    defer allocator.free(output);

    const expected: []const usize = switch (operation) {
        .sort => &.{ 1, 3, 0, 2 },
        .remove_key => &.{ 0, 2 },
        .remove_value => &.{ 0, 2, 3 },
        .remove_absent => &.{ 0, 1, 2, 3 },
    };

    try std.testing.expectEqual(expected.len, output.len);
    try std.testing.expect(output.ptr != input.ptr);
    for (output, expected) |entry, index| try std.testing.expectEqual(input[index], entry);
    try std.testing.expectEqualStrings("b", input[0].key);
    try std.testing.expectEqualStrings("a", input[1].key);
}

test "URL stable sort releases temporary UTF16 keys and shares entries" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, check, .{Operation.sort});
}

test "URL remove by key owns only filtered list across allocation failures" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, check, .{Operation.remove_key});
}

test "URL remove by value preserves nonmatching duplicate pointers" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, check, .{Operation.remove_value});
}

test "URL remove absent key preserves every entry across allocation failures" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, check, .{Operation.remove_absent});
}

test "URL sort orders supplementary code points before U+E000..U+FFFF in UTF-16 code unit order" {
    // In UTF-16: "a" (0x0061) < "😀" (0xD83D 0xDE00) < "\u{E000}" (0xE000) < "\u{FFFD}" (0xFFFD).
    // In UTF-8 byte order, "\u{E000}" would wrongly precede "😀".
    const input: Entries = &.{
        &.{ .key = "\u{FFFD}", .value = "1" },
        &.{ .key = "\u{E000}", .value = "2" },
        &.{ .key = "😀", .value = "3" },
        &.{ .key = "a", .value = "4" },
        &.{ .key = "😀", .value = "5" },
    };

    const output = try params.sort(std.testing.allocator, input);

    defer std.testing.allocator.free(output);

    const expected_keys = [_][]const u8{ "a", "😀", "😀", "\u{E000}", "\u{FFFD}" };
    const expected_vals = [_][]const u8{ "4", "3", "5", "2", "1" };

    for (output, expected_keys, expected_vals) |entry, key, val| {
        try std.testing.expectEqualStrings(key, entry.key);
        try std.testing.expectEqualStrings(val, entry.value);
    }
}
