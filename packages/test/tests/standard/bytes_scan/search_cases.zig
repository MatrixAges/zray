const std = @import("std");

pub fn check(comptime search: anytype) !void {
    var text: [200]u8 = undefined;
    var pattern: [64]u8 = undefined;

    for (&pattern, 0..) |*byte, i| byte.* = @intCast(i + 1);

    for ([_]usize{ 0, 1, 2, 3, 15, 64 }) |size| {
        const needle = pattern[0..size];

        @memset(&text, 0);

        for ([_]usize{ 0, 65, 136 }) |at| @memcpy(text[at..][0..size], needle);

        // Keep first, middle and last probes intact on the first candidate.
        if (size >= 15) text[1] = 0xff;

        for (0..text.len + 1) |len| {
            const haystack = text[0..len];

            for ([_]usize{ 0, 1, 64, 66, len, len + 1 }) |start| {
                const expected: ?u64 = if (start > len) null else if (size == 0) start else std.mem.indexOfPos(u8, haystack, start, needle);

                try search(haystack, start, needle, expected);
            }
        }
    }
}
