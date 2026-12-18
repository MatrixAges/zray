const std = @import("std");
const bytes = @import("standard").bytes;
const source = @import("core_source");
const testing = std.testing;

test "count short prefixes and multiple batches" {
    var text: [32768]u8 = @splat(0xff);

    for (&text, 0..) |*byte, i| {
        if (i % 7 == 0) byte.* = 0;
    }

    for (0..201) |len| try testing.expectEqual((len + 6) / 7, bytes.count(text[0..len], 0));

    try testing.expectEqual(std.mem.countScalar(u8, &text, 0xff), bytes.count(&text, 0xff));
    try testing.expectEqual(0, bytes.count(&text, 1));
}

test "indexOfAny through scalar, small set and bitset paths" {
    var text: [256]u8 = undefined;
    var needles: [32]u8 = undefined;

    for (&text, 0..) |*byte, i| byte.* = @intCast(i);
    for (&needles, 0..) |*byte, i| byte.* = @intCast(255 - i * 4);

    needles[1] = 0x80;

    for ([_]usize{ 0, 1, 2, 4, 5, 12, 32 }) |n| {
        const set = needles[0..n];

        for (0..text.len + 2) |start| {
            const expected: ?u64 = if (start >= text.len) null else std.mem.indexOfAnyPos(u8, &text, start, set);

            try testing.expectEqual(expected, bytes.indexOfAny(&text, start, set));
            try testing.expectEqual(@as(?u64, null), bytes.indexOfAny(text[0..128], start, set));
        }
    }
}

fn checkSlice(text: []const u8, start: usize, needle: []const u8, expected: ?u64) !void {
    try testing.expectEqual(expected, bytes.indexOfSlice(text, start, needle));
}

test "indexOfSlice rejects probe collisions and finds subsequent matches" {
    try @import("search_cases.zig").check(checkSlice);
}

test "startsWith respects start and prefix boundaries" {
    const text: [202]u8 = @splat('a');
    var prefix: [201]u8 = @splat('a');

    for (0..201) |len| {
        try testing.expect(bytes.startsWith(text[0 .. len + 1], 1, prefix[0..len]));
        try testing.expect(!bytes.startsWith(text[0 .. len + 1], 1, prefix[0 .. len + 1]));
        if (len == 0) continue;

        prefix[len - 1] = 'b';

        try testing.expect(!bytes.startsWith(&text, 1, prefix[0..len]));

        prefix[len - 1] = 'a';
    }

    try testing.expect(!bytes.startsWith("", 1, ""));
}

test "locate uses one-based byte columns and clamps offsets at EOF" {
    const long = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef\n";

    for ([_][]const u8{ "", "single", "end\n", "ab\ncd", long ++ long ++ "tail" }) |text| {
        var expected = source.Location{ .line = 1, .column = 1 };

        for (text, 0..) |byte, offset| {
            try testing.expectEqual(expected, source.locate(text, offset));

            if (byte == '\n') {
                expected.line += 1;
                expected.column = 1;
            } else expected.column += 1;
        }

        try testing.expectEqual(expected, source.locate(text, text.len));
        try testing.expectEqual(expected, source.locate(text, text.len + 42));
    }
}
