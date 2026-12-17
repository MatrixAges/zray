const std = @import("std");
const zsimd = @import("zsimd");
const BytesSimd = zsimd.bytes.Bytes(false);
const BytesScalar = zsimd.bytes.Bytes(true);

test "StringZilla-class byte scan, LineMap offsets, substring, bitset, and case SIMD==scalar parity" {
    var buf: [512]u8 = undefined;

    for (0..buf.len) |i| {
        buf[i] = switch (i % 19) {
            0 => '\n',
            5 => '{',
            11 => 'A',
            13 => 'z',
            17 => ':',
            else => @truncate('a' + (i % 23)),
        };
    }

    const needle = "marker_target_xy";

    @memcpy(buf[240 .. 240 + needle.len], needle);

    // countScalar & buildLineOffsets across offsets
    for (0..130) |len| {
        const sub = buf[0..len];

        try std.testing.expectEqual(BytesScalar.countScalar(sub, '\n'), BytesSimd.countScalar(sub, '\n'));

        var offs_simd: [128]u32 = undefined;
        var offs_scal: [128]u32 = undefined;
        const c1 = BytesSimd.buildLineOffsets(sub, '\n', &offs_simd);
        const c2 = BytesScalar.buildLineOffsets(sub, '\n', &offs_scal);

        try std.testing.expectEqualSlices(u32, offs_scal[0..c2], offs_simd[0..c1]);
        try std.testing.expectEqual(BytesScalar.indexOfScalar(sub, 0, ':'), BytesSimd.indexOfScalar(sub, 0, ':'));
    }

    // indexOf exact parity with std.mem.indexOfPos
    try std.testing.expectEqual(std.mem.indexOfPos(u8, &buf, 0, needle), BytesSimd.indexOf(&buf, 0, needle));
    try std.testing.expectEqual(std.mem.indexOfPos(u8, &buf, 0, needle), BytesScalar.indexOf(&buf, 0, needle));
    try std.testing.expectEqual(@as(?usize, null), BytesSimd.indexOf(&buf, 241, needle));
    try std.testing.expectEqual(@as(?usize, 5), BytesSimd.indexOf(&buf, 0, buf[5..7]));

    // ByteSet exact match including high-bit bytes (> 128)
    const set = BytesSimd.ByteSet.init("\n{}:");
    var pos: usize = 0;

    while (pos < buf.len) {
        const s1 = BytesSimd.findAnyBitset(&buf, pos, &set);
        const s2 = BytesScalar.findAnyBitset(&buf, pos, &set);
        const std_hit = std.mem.indexOfAnyPos(u8, &buf, pos, "\n{}:");

        try std.testing.expectEqual(std_hit, s1);
        try std.testing.expectEqual(std_hit, s2);

        pos = if (s1) |h| h + 1 else break;
    }

    // ASCII case conversion and equality
    var low1: [512]u8 = undefined;
    var low2: [512]u8 = undefined;
    const r_low1 = BytesSimd.toLowerAscii(&buf, &low1);
    const r_low2 = BytesScalar.toLowerAscii(&buf, &low2);

    try std.testing.expectEqualStrings(r_low2, r_low1);
    try std.testing.expect(BytesSimd.eql(r_low1, r_low2));

    var up1: [512]u8 = undefined;
    var up2: [512]u8 = undefined;
    const r_up1 = BytesSimd.toUpperAscii(&buf, &up1);
    const r_up2 = BytesScalar.toUpperAscii(&buf, &up2);

    try std.testing.expectEqualStrings(r_up2, r_up1);

    low1[511] ^= 1;

    try std.testing.expect(!BytesSimd.eql(low1[0..], low2[0..]));
}
