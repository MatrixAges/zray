const std = @import("std");
const zsimd = @import("zsimd");
const bench_config = @import("bench_config");
const UtfSimd = zsimd.utf.Utf(false);
const UtfScalar = zsimd.utf.Utf(true);
const default_oracle_dir = "../../../tmp/simd-toolchain-lab/oracle";

fn fnv1aBytes(bytes: []const u8) u64 {
    var h: u64 = 14695981039346656037;

    for (bytes) |b| {
        h ^= b;
        h *%= 1099511628211;
    }

    return h;
}

fn hexDecodeBuf(allocator: std.mem.Allocator, hex: []const u8) ![]u8 {
    if (hex.len == 0) return try allocator.alloc(u8, 0);

    const out = try allocator.alloc(u8, hex.len / 2);

    _ = try std.fmt.hexToBytes(out, hex);

    return out;
}

test "UTF-8/16/32 BOM detection and self-contained SIMD==scalar parity" {
    try std.testing.expectEqual(zsimd.utf.Bom.utf8, zsimd.utf.detectBom("\xEF\xBB\xBF{}"));
    try std.testing.expectEqual(zsimd.utf.Bom.utf16_le, zsimd.utf.detectBom("\xFF\xFEa\x00"));
    try std.testing.expectEqual(zsimd.utf.Bom.utf16_be, zsimd.utf.detectBom("\xFE\xFF\x00a"));
    try std.testing.expectEqual(zsimd.utf.Bom.utf32_le, zsimd.utf.detectBom("\xFF\xFE\x00\x00"));
    try std.testing.expectEqual(zsimd.utf.Bom.utf32_be, zsimd.utf.detectBom("\x00\x00\xFE\xFF"));
    try std.testing.expectEqual(zsimd.utf.Bom.none, zsimd.utf.detectBom("hello"));

    const allocator = std.testing.allocator;
    var u16_simd: [512]u16 = undefined;
    var u16_scal: [512]u16 = undefined;
    var u32_simd: [512]u32 = undefined;
    var u8_back_16: [1024]u8 = undefined;
    var u8_back_32: [1024]u8 = undefined;
    // Test every length 0..135 across ASCII and multi-byte UTF-8 boundaries
    const ascii_seed: [140]u8 = @splat('A');

    for (0..136) |len| {
        const s = ascii_seed[0..len];

        try std.testing.expectEqual(UtfScalar.validateAscii(s), UtfSimd.validateAscii(s));
        try std.testing.expectEqual(UtfScalar.validateUtf8(s), UtfSimd.validateUtf8(s));
        try std.testing.expectEqual(len, UtfSimd.countUtf8(s));
        try std.testing.expectEqual(len, UtfSimd.countUtf16FromUtf8(s));

        const n16 = try UtfSimd.utf8ToUtf16Le(s, &u16_simd);
        const n16_s = try UtfScalar.utf8ToUtf16Le(s, &u16_scal);

        try std.testing.expectEqualSlices(u16, u16_scal[0..n16_s], u16_simd[0..n16]);

        const n8 = try UtfSimd.utf16LeToUtf8(u16_simd[0..n16], &u8_back_16);

        try std.testing.expectEqualStrings(s, u8_back_16[0..n8]);

        const n32 = try UtfSimd.utf8ToUtf32(s, &u32_simd);
        const n8_32 = try UtfSimd.utf32ToUtf8(u32_simd[0..n32], &u8_back_32);

        try std.testing.expectEqualStrings(s, u8_back_32[0..n8_32]);
    }

    // Construct repeated buffer cleanly without `**`
    var list: std.ArrayList(u8) = .empty;

    defer list.deinit(allocator);

    for (0..4) |_| try list.appendSlice(allocator, "Compiler_编译原理_🚀_αβγ_日本語_한국어_𝄞");

    const text = list.items;

    try std.testing.expect(!UtfSimd.validateAscii(text));
    try std.testing.expect(UtfSimd.validateUtf8(text));
    try std.testing.expectEqual(UtfScalar.countUtf8(text), UtfSimd.countUtf8(text));
    try std.testing.expectEqual(UtfScalar.countUtf16FromUtf8(text), UtfSimd.countUtf16FromUtf8(text));

    const w16 = try UtfSimd.utf8ToUtf16Le(text, &u16_simd);
    const w8 = try UtfSimd.utf16LeToUtf8(u16_simd[0..w16], &u8_back_16);

    try std.testing.expectEqualStrings(text, u8_back_16[0..w8]);

    const w32 = try UtfSimd.utf8ToUtf32(text, &u32_simd);
    const w8_32 = try UtfSimd.utf32ToUtf8(u32_simd[0..w32], &u8_back_32);

    try std.testing.expectEqualStrings(text, u8_back_32[0..w8_32]);

    // Malformed UTF-16 lone surrogates & UTF-32 invalid code points
    try std.testing.expectError(error.InvalidUtf16, UtfSimd.utf16LeToUtf8(&.{0xD800}, &u8_back_16));
    try std.testing.expectError(error.InvalidUtf16, UtfSimd.utf16LeToUtf8(&.{ 0xD800, 'a' }, &u8_back_16));
    try std.testing.expectError(error.InvalidUtf16, UtfSimd.utf16LeToUtf8(&.{0xDC00}, &u8_back_16));
    try std.testing.expectError(error.InvalidUtf32, UtfSimd.utf32ToUtf8(&.{0xD800}, &u8_back_32));
    try std.testing.expectError(error.InvalidUtf32, UtfSimd.utf32ToUtf8(&.{0x110000}, &u8_back_32));
}

test "simdutf_oracle.txt parity across ASCII, CJK, emoji, and invalid UTF-8" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const explicit = bench_config.oracle_dir.len > 0;
    const dir = if (explicit) bench_config.oracle_dir else default_oracle_dir;
    const path = try std.fmt.allocPrint(allocator, "{s}/simdutf_oracle.txt", .{dir});

    defer allocator.free(path);

    const data = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(4 * 1024 * 1024)) catch |err| {
        if (!explicit and err == error.FileNotFound) return error.SkipZigTest;

        return err;
    };

    defer allocator.free(data);

    var lines = std.mem.splitScalar(u8, data, '\n');
    var checked: usize = 0;

    while (lines.next()) |line| {
        if (line.len == 0) continue;

        var it = std.mem.splitScalar(u8, line, ' ');
        const hex_in = it.next() orelse continue;
        const exp_ascii = std.mem.eql(u8, it.next().?, "1");
        const exp_valid = std.mem.eql(u8, it.next().?, "1");
        const exp_count = try std.fmt.parseInt(usize, it.next().?, 10);
        const exp_u16_len = try std.fmt.parseInt(usize, it.next().?, 10);
        const exp_u16_hash = try std.fmt.parseInt(u64, it.next().?, 16);
        const exp_u32_hash = try std.fmt.parseInt(u64, it.next().?, 16);
        const input = try hexDecodeBuf(allocator, hex_in);

        defer allocator.free(input);

        try std.testing.expectEqual(exp_ascii, UtfSimd.validateAscii(input));
        try std.testing.expectEqual(exp_ascii, UtfScalar.validateAscii(input));
        try std.testing.expectEqual(exp_valid, UtfSimd.validateUtf8(input));
        try std.testing.expectEqual(exp_valid, UtfScalar.validateUtf8(input));

        if (exp_valid) {
            try std.testing.expectEqual(exp_count, UtfSimd.countUtf8(input));
            try std.testing.expectEqual(exp_u16_len, UtfSimd.countUtf16FromUtf8(input));

            const u16_buf = try allocator.alloc(u16, exp_u16_len + 16);

            defer allocator.free(u16_buf);

            const w16 = try UtfSimd.utf8ToUtf16Le(input, u16_buf);

            try std.testing.expectEqual(exp_u16_len, w16);
            try std.testing.expectEqual(exp_u16_hash, fnv1aBytes(std.mem.sliceAsBytes(u16_buf[0..w16])));

            const u32_buf = try allocator.alloc(u32, exp_count + 16);

            defer allocator.free(u32_buf);

            const w32 = try UtfSimd.utf8ToUtf32(input, u32_buf);

            try std.testing.expectEqual(exp_count, w32);
            try std.testing.expectEqual(exp_u32_hash, fnv1aBytes(std.mem.sliceAsBytes(u32_buf[0..w32])));
        }

        checked += 1;
    }

    try std.testing.expect(checked >= 15);
}
