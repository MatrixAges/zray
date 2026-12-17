const std = @import("std");
const zsimd = @import("zsimd");
const bench_config = @import("bench_config");
const EncSimd = zsimd.encoding.Encoding(false);
const EncScalar = zsimd.encoding.Encoding(true);
const default_oracle_dir = "../../../tmp/simd-toolchain-lab/oracle";

test "Base64 standard/url_safe and Hex SIMD==scalar parity across lengths 0..199" {
    var raw_src: [200]u8 = undefined;

    for (0..200) |i| raw_src[i] = @truncate((i * 37) ^ (i >> 2) ^ 0xA5);

    var enc_simd_buf: [512]u8 = undefined;
    var enc_scal_buf: [512]u8 = undefined;
    var dec_simd_buf: [512]u8 = undefined;
    var dec_scal_buf: [512]u8 = undefined;
    var zig_std_buf: [512]u8 = undefined;
    var hex_buf: [512]u8 = undefined;
    var hex_scal_buf: [512]u8 = undefined;
    var hex_dec_buf: [512]u8 = undefined;

    for (0..200) |len| {
        const src = raw_src[0..len];
        // Standard Base64
        const e_simd = try EncSimd.base64Encode(src, &enc_simd_buf, false);
        const e_scal = try EncScalar.base64Encode(src, &enc_scal_buf, false);
        const e_std = std.base64.standard.Encoder.encode(&zig_std_buf, src);

        try std.testing.expectEqualStrings(e_std, e_simd);
        try std.testing.expectEqualStrings(e_std, e_scal);

        const d_simd = try EncSimd.base64Decode(e_simd, &dec_simd_buf, false);
        const d_scal = try EncScalar.base64Decode(e_simd, &dec_scal_buf, false);

        try std.testing.expectEqualSlices(u8, src, d_simd);
        try std.testing.expectEqualSlices(u8, src, d_scal);

        // URL-safe Base64 (with '=' padding matching standard padded length)
        const eu_simd = try EncSimd.base64Encode(src, &enc_simd_buf, true);
        const eu_scal = try EncScalar.base64Encode(src, &enc_scal_buf, true);

        try std.testing.expectEqualStrings(eu_scal, eu_simd);

        const du_simd = try EncSimd.base64Decode(eu_simd, &dec_simd_buf, true);

        try std.testing.expectEqualSlices(u8, src, du_simd);

        // Hex lowercase & uppercase
        const hx_lo = try EncSimd.hexEncode(src, &hex_buf, false);
        const hx_lo_s = try EncScalar.hexEncode(src, &hex_scal_buf, false);

        try std.testing.expectEqualStrings(hx_lo_s, hx_lo);

        const hx_dec = try EncSimd.hexDecode(hx_lo, &hex_dec_buf);

        try std.testing.expectEqualSlices(u8, src, hx_dec);

        const hx_hi = try EncSimd.hexEncode(src, &hex_buf, true);
        const hx_dec_hi = try EncSimd.hexDecode(hx_hi, &hex_dec_buf);

        try std.testing.expectEqualSlices(u8, src, hx_dec_hi);
    }

    // Strict Base64 validation errors (invalid chars, bad padding bits, bad length)
    try std.testing.expectError(error.InvalidLength, EncSimd.base64Decode("abc", &dec_simd_buf, false));
    try std.testing.expectError(error.InvalidPadding, EncSimd.base64Decode("AR==", &dec_simd_buf, false));
    try std.testing.expectError(error.InvalidCharacter, EncSimd.base64Decode("AAAA!!!!AAAA!!!!AAAA", &dec_simd_buf, false));

    // Non-alphabet chars across all SIMD positions 0..63
    var bad_block: [64]u8 = @splat('A');

    for (0..64) |idx| {
        bad_block[idx] = '!';

        try std.testing.expectError(error.InvalidCharacter, EncSimd.base64Decode(&bad_block, &dec_simd_buf, false));

        bad_block[idx] = 'A';
    }

    try std.testing.expectError(error.InvalidCharacter, EncSimd.hexDecode("00112233445566778899aabbccddeeffg0", &hex_dec_buf));
    try std.testing.expectError(error.InvalidLength, EncSimd.hexDecode("abc", &hex_dec_buf));
}

test "simdutf_oracle.txt Base64 parity" {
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

    while (lines.next()) |line| {
        if (line.len == 0) continue;

        var it = std.mem.splitScalar(u8, line, ' ');
        const hex_in = it.next() orelse continue;

        _ = it.next().?;
        _ = it.next().?;
        _ = it.next().?;
        _ = it.next().?;
        _ = it.next().?;
        _ = it.next().?;
        const exp_b64 = it.next().?;
        const input = try allocator.alloc(u8, hex_in.len / 2);

        defer allocator.free(input);

        _ = try std.fmt.hexToBytes(input, hex_in);

        const out = try allocator.alloc(u8, zsimd.encoding.base64EncodeLen(input.len) + 16);

        defer allocator.free(out);

        const enc = try EncSimd.base64Encode(input, out, false);
        const expected = if (std.mem.eql(u8, exp_b64, "-")) "" else exp_b64;

        try std.testing.expectEqualStrings(expected, enc);
    }
}
