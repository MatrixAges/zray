const std = @import("std");
const testing = std.testing;
const pilot = @import("pilot_program");
const reference = @import("reference");
const corpus = @import("corpus.zig");

// utf8ValidateSlice uses @Vector on NEON, even with the native Zig backend.
fn scalarValid(bytes: []const u8) bool {
    var rest = bytes;

    while (rest.len != 0) {
        const n = std.unicode.utf8ByteSequenceLength(rest[0]) catch return false;

        if (n > rest.len) return false;

        _ = std.unicode.utf8Decode(rest[0..n]) catch return false;
        rest = rest[n..];
    }

    return true;
}

fn compare(bytes: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    const llvm = @import("builtin").zig_backend == .stage2_llvm;
    const expected = if (llvm) std.unicode.utf8ValidateSlice(bytes) else scalarValid(bytes);

    errdefer std.debug.print("UTF-8 mismatch at length {d}, suffix {x}\n", .{ bytes.len, bytes[bytes.len -| 12..] });

    if (llvm) {
        try testing.expectEqual(expected, reference.validateUtf8(bytes));
    }

    try testing.expectEqual(expected, try pilot.execute(&arena, bytes));
}

test "UTF-8 scalar limits, overlong encodings, surrogates and misplaced continuations" {
    for ([_][]const u8{
        "",                 "ascii\x00\x7f",    &@as([256]u8, @splat(97)),
        "é",
        "中",
        "🐦",
        "\xc2\x80",         "\xdf\xbf",         "\xe0\xa0\x80",
        "\xed\x9f\xbf",     "\xee\x80\x80",     "\xf0\x90\x80\x80",
        "\xf4\x8f\xbf\xbf", "\x80",             "\xbf",
        "\xc0\x80",         "\xc1\xbf",         "\xe0\x9f\xbf",
        "\xf0\x8f\xbf\xbf", "\xed\xa0\x80",     "\xed\xbf\xbf",
        "\xf4\x90\x80\x80", "\xf5\x80\x80\x80", "\xff",
        "\xe2\x82!",        "\xc2\xc2\x80",
        "é\x80",
        "\xf0\x90\x80\x00",
    }) |bytes| try compare(bytes);
}

test "each prefix and truncation across 16-byte lanes and 64-byte blocks" {
    var data: [196]u8 = undefined;

    for (0..65) |offset| {
        for ([_][]const u8{ "é", "中", "🐦", "\xed\xa0\x80", "\xf4\x90\x80\x80" }) |seq| {
            @memset(&data, 'a');
            @memcpy(data[offset..][0..seq.len], seq);

            for (0..seq.len + 1) |len| try compare(data[0 .. offset + len]);
            try compare(&data);

            data[offset + seq.len - 1] = 'a';

            try compare(&data);
        }
    }
}

test "simdjson UTF-8 examples" {
    inline for (corpus.samples) |sample| {
        const data = try corpus.read(testing.io, testing.allocator, sample);

        defer testing.allocator.free(data);

        try compare(data);
    }
}
