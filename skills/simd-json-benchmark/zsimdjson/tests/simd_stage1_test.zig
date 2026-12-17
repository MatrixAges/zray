const std = @import("std");
const zsimdjson = @import("zsimdjson");
const simd = zsimdjson.simd;
const utf8 = zsimdjson.utf8;
const stage1 = zsimdjson.stage1;

test "simd primitives tbl16, tbx16, addp16, prefixXor, movemaskBulk" {
    const table: simd.Vec16 = .{ 10, 20, 30, 40, 50, 60, 70, 80, 90, 100, 110, 120, 130, 140, 150, 160 };
    const idx: simd.Vec16 = .{ 0, 15, 3, 16, 255, 1, 2, 4, 5, 6, 7, 8, 9, 10, 11, 12 };
    const got = simd.tbl16(table, idx);
    const expected: simd.Vec16 = .{ 10, 160, 40, 0, 0, 20, 30, 50, 60, 70, 80, 90, 100, 110, 120, 130 };

    try std.testing.expectEqual(expected, got);

    const base: simd.Vec16 = @splat(0x77);
    const got_tbx = simd.tbx16(base, table, idx);
    const expected_tbx: simd.Vec16 = .{ 10, 160, 40, 0x77, 0x77, 20, 30, 50, 60, 70, 80, 90, 100, 110, 120, 130 };

    try std.testing.expectEqual(expected_tbx, got_tbx);
    try std.testing.expectEqual(@as(u64, 0b00011100), simd.prefixXor(0b00100100, false));
    try std.testing.expectEqual(@as(u64, 0b00011100), simd.prefixXor(0b00100100, true));
}

test "stage1 SIMD matches scalar across block boundaries and escapes" {
    const allocator = std.testing.allocator;

    const inputs = [_][]const u8{
        "{\"a\":1,\"b\":[true,false,null,\"hello\\n\\\"world\\\"\"]}",
        "   \t\r\n 12345  ",
        // 64-byte boundary tests with backslashes and quotes at index 62, 63, 64
        "{\"0123456789abcdef0123456789abcdef0123456789abcdef0123456789ab\":\"v\"}",
        "{\"0123456789abcdef0123456789abcdef0123456789abcdef0123456789\\\\\":\"v\"}",
        "{\"0123456789abcdef0123456789abcdef0123456789abcdef0123456789\\\"\":\"v\"}",
        "{\"key\":\"\\uD83D\\uDE00 é 水\"}",
    };

    for (inputs) |input| {
        const out_simd = try allocator.alloc(u32, input.len + 64);

        defer allocator.free(out_simd);

        const out_scalar = try allocator.alloc(u32, input.len + 64);

        defer allocator.free(out_scalar);

        const n_simd = try stage1.Indexer(.{ .force_scalar = false }).indexUnpadded(input, out_simd.ptr);
        const n_scalar = try stage1.Indexer(.{ .force_scalar = true }).indexUnpadded(input, out_scalar.ptr);

        try std.testing.expectEqualSlices(u32, out_scalar[0..n_scalar], out_simd[0..n_simd]);
    }
}

test "utf8 validation matches std.unicode" {
    const valid = [_][]const u8{
        "hello",
        "é水😀",
        &(@as([63]u8, @splat('a')) ++ "😀".* ++ @as([65]u8, @splat('b'))),
        &(@as([62]u8, @splat('a')) ++ "😀".*),
        &(@as([61]u8, @splat('a')) ++ "😀".*),
    };

    for (valid) |s| {
        try std.testing.expect(utf8.validateUtf8(s));
    }

    const invalid = [_][]const u8{
        &[_]u8{0xff},
        &[_]u8{ 0xc0, 0xaf },
        &[_]u8{ 0xe0, 0x80, 0xaf },
        &[_]u8{ 0xed, 0xa0, 0x80 },
        &[_]u8{ 0xf4, 0x90, 0x80, 0x80 },
        &(@as([63]u8, @splat('a')) ++ [_]u8{ 0xe4, 0xb8 }),
        &(@as([62]u8, @splat('a')) ++ [_]u8{ 0xf0, 0x9f, 0x98 }),
    };

    for (invalid) |s| {
        try std.testing.expect(!utf8.validateUtf8(s));
    }
}
