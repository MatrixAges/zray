const std = @import("std");
const valid = @import("core_utf8").isValidUtf8;
const expect = std.testing.expect;

test "ASCII, CJK and emoji across 64-byte blocks" {
    try expect(valid(""));
    try expect(valid("Hello 世界 🚀"));

    for (61..68) |offset| {
        for ([_][]const u8{ "α", "字", "🚀" }) |point| {
            var bytes: [192]u8 = @splat('a');

            try expect(valid(&bytes));

            @memcpy(bytes[offset..][0..point.len], point);

            try expect(valid(&bytes));
            try expect(valid(bytes[0 .. offset + point.len]));

            bytes[offset + 1] = 'a';

            try expect(!valid(&bytes));
        }
    }
}

test "truncated code points at block boundaries and before ASCII blocks" {
    for ([_]usize{ 64, 128 }) |end| {
        for ([_][]const u8{ "\xc2", "\xe2", "\xe2\x82", "\xf0", "\xf0\x9f", "\xf0\x9f\x9a" }) |tail| {
            var bytes: [192]u8 = @splat('a');

            @memcpy(bytes[end - tail.len .. end], tail);

            try expect(!valid(bytes[0..end]));
            try expect(!valid(&bytes));
        }
    }
}

test "reject stray continuations, overlong forms, surrogates and out-of-range values" {
    for ([_][]const u8{ "\x80", "\xc0\x80", "\xe0\x80\x80", "\xf0\x80\x80\x80", "\xed\xa0\x80", "\xf4\x90\x80\x80", "\xff" }) |bad| {
        var block: [128]u8 = @splat('x');

        @memcpy(block[63..][0..bad.len], bad);

        try expect(!valid(bad));
        try expect(!valid(&block));
    }
}
