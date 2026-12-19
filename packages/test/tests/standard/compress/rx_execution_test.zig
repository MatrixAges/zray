const std = @import("std");
const compress_rx = @import("compress_rx");
const zsimd = @import("zsimd");
const allocation_testing = @import("allocation_testing");
const deflate = zsimd.deflate;
const testing = std.testing;
const Arena = std.heap.ArenaAllocator;

fn unwrapResult(raw: anytype) if (@typeInfo(@TypeOf(raw)) == .pointer and @typeInfo(@TypeOf(raw)).pointer.size == .one) @typeInfo(@TypeOf(raw)).pointer.child else @TypeOf(raw) {
    return if (@typeInfo(@TypeOf(raw)) == .pointer and @typeInfo(@TypeOf(raw)).pointer.size == .one) raw.* else raw;
}

fn runRx(arena: *Arena, mode: []const u8, data: []const u8, level: i32) ![]const u8 {
    const raw = try compress_rx.execute(arena, .{
        .mode = mode,
        .data = data,
        .level = level,
    });

    return unwrapResult(raw);
}

fn makeRepetitiveJson(allocator: std.mem.Allocator, target_len: usize) ![]u8 {
    var out: std.ArrayList(u8) = .empty;

    errdefer out.deinit(allocator);

    try out.appendSlice(allocator, "{\"records\":[");

    var i: usize = 0;

    while (out.items.len < target_len) : (i += 1) {
        if (i > 0) try out.append(allocator, ',');

        var buf: [160]u8 = undefined;

        const entry = std.fmt.bufPrint(
            &buf,
            "{{\"id\":{d},\"kind\":\"rx_pipe_{d}\",\"ok\":{s},\"val\":{d}}}",
            .{ i, i % 13, if (i % 2 == 0) "true" else "false", (i * 97) % 10000 },
        ) catch unreachable;

        try out.appendSlice(allocator, entry);
    }

    try out.appendSlice(allocator, "]}");

    return try out.toOwnedSlice(allocator);
}

fn makeMultiKbMixed(allocator: std.mem.Allocator) ![]u8 {
    const part_json = try makeRepetitiveJson(allocator, 28 * 1024);

    defer allocator.free(part_json);

    const part_rand = try allocator.alloc(u8, 24 * 1024);

    defer allocator.free(part_rand);

    var prng = std.Random.DefaultPrng.init(0xC001_CAFE_2026_0911);

    prng.random().bytes(part_rand);

    const part_rle = try allocator.alloc(u8, 16 * 1024);

    defer allocator.free(part_rle);
    @memset(part_rle, 'M');

    const out = try allocator.alloc(u8, part_json.len + part_rand.len + part_rle.len);

    @memcpy(out[0..part_json.len], part_json);
    @memcpy(out[part_json.len..][0..part_rand.len], part_rand);
    @memcpy(out[part_json.len + part_rand.len ..][0..part_rle.len], part_rle);

    return out;
}

fn assertRxPipelineParity(
    allocator: std.mem.Allocator,
    arena: *Arena,
    payload: []const u8,
    level: i32,
) !void {
    // Zlib pipeline
    {
        _ = arena.reset(.retain_capacity);

        const rx_zlib_view = try runRx(arena, "compress_zlib_pipeline", payload, level);
        const rx_zlib = try allocator.dupe(u8, rx_zlib_view);

        defer allocator.free(rx_zlib);

        const z_dec = try deflate.decompressZlib(allocator, rx_zlib, payload.len + 64);

        defer allocator.free(z_dec);

        try testing.expectEqualSlices(u8, payload, z_dec);

        _ = arena.reset(.retain_capacity);

        const rx_dec = try runRx(arena, "decompress_zlib_pipeline", rx_zlib, 0);

        try testing.expectEqualSlices(u8, payload, rx_dec);

        const z_zlib = try deflate.compressZlib(allocator, payload, level);

        defer allocator.free(z_zlib);

        _ = arena.reset(.retain_capacity);

        const rx_from_z = try runRx(arena, "decompress_zlib_pipeline", z_zlib, 0);

        try testing.expectEqualSlices(u8, payload, rx_from_z);
    }

    // Gzip pipeline
    {
        _ = arena.reset(.retain_capacity);

        const rx_gzip_view = try runRx(arena, "compress_gzip_pipeline", payload, level);
        const rx_gzip = try allocator.dupe(u8, rx_gzip_view);

        defer allocator.free(rx_gzip);

        const z_dec = try deflate.decompressGzip(allocator, rx_gzip, payload.len + 64);

        defer allocator.free(z_dec);

        try testing.expectEqualSlices(u8, payload, z_dec);

        _ = arena.reset(.retain_capacity);

        const rx_dec = try runRx(arena, "decompress_gzip_pipeline", rx_gzip, 0);

        try testing.expectEqualSlices(u8, payload, rx_dec);

        const z_gzip = try deflate.compressGzip(allocator, payload, level);

        defer allocator.free(z_gzip);

        _ = arena.reset(.retain_capacity);

        const rx_from_z = try runRx(arena, "decompress_gzip_pipeline", z_gzip, 0);

        try testing.expectEqualSlices(u8, payload, rx_from_z);
    }
}

test "std:compress RX pipelines parity across empty, small, RLE, repetitive, and multi-KB payloads" {
    const allocator = testing.allocator;
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const rle_16k = try allocator.alloc(u8, 16 * 1024);

    defer allocator.free(rle_16k);

    @memset(rle_16k, 0x5A);

    const repetitive_8k = try makeRepetitiveJson(allocator, 8 * 1024);

    defer allocator.free(repetitive_8k);

    const multi_kb = try makeMultiKbMixed(allocator);

    defer allocator.free(multi_kb);

    const payloads = [_][]const u8{
        "",
        "hello zray compress_rx pipeline!",
        rle_16k,
        repetitive_8k,
        multi_kb,
    };

    for (payloads) |payload| {
        for ([_]i32{ 0, 1, 6, 9 }) |level| {
            try assertRxPipelineParity(allocator, &arena, payload, level);
        }
    }
}

test "std:compress RX error propagation on tampered headers, Adler-32, CRC-32, ISIZE, and levels" {
    const allocator = testing.allocator;
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const sample = "RX error propagation verification payload - repeated repeated repeated 12345!";
    // Tampered Zlib header / Adler-32 / truncated / trailing
    {
        const zlib_c = try deflate.compressZlib(allocator, sample, 6);

        defer allocator.free(zlib_c);

        // Bad CM/CINFO -> InvalidHeader
        var bad_cm = try allocator.dupe(u8, zlib_c);

        defer allocator.free(bad_cm);

        bad_cm[0] = 0x79;
        bad_cm[1] = 0x94;

        try testing.expectError(error.InvalidHeader, runRx(&arena, "decompress_zlib_pipeline", bad_cm, 0));

        // Bad FCHECK -> InvalidHeaderChecksum
        var bad_fcheck = try allocator.dupe(u8, zlib_c);

        defer allocator.free(bad_fcheck);

        bad_fcheck[1] ^= 0x01;

        try testing.expectError(error.InvalidHeaderChecksum, runRx(&arena, "decompress_zlib_pipeline", bad_fcheck, 0));

        // FDICT set (0x78, 0xbb satisfies % 31 == 0) -> UnsupportedDictionary
        try testing.expectError(
            error.UnsupportedDictionary,
            runRx(&arena, "decompress_zlib_pipeline", &.{ 0x78, 0xbb, 0x00, 0x00, 0x00, 0x01 }, 0),
        );

        // Tampered Adler-32 -> InvalidChecksum
        zlib_c[zlib_c.len - 1] ^= 0x01;

        try testing.expectError(error.InvalidChecksum, runRx(&arena, "decompress_zlib_pipeline", zlib_c, 0));

        zlib_c[zlib_c.len - 1] ^= 0x01;

        // Truncated zlib -> TruncatedInput
        try testing.expectError(error.TruncatedInput, runRx(&arena, "decompress_zlib_pipeline", zlib_c[0..5], 0));
    }

    // Tampered Gzip CRC-32, ISIZE, header, truncated
    {
        const gzip_c = try deflate.compressGzip(allocator, sample, 6);

        defer allocator.free(gzip_c);

        // Tampered CRC-32 -> InvalidChecksum
        gzip_c[gzip_c.len - 8] ^= 0x01;

        try testing.expectError(error.InvalidChecksum, runRx(&arena, "decompress_gzip_pipeline", gzip_c, 0));

        gzip_c[gzip_c.len - 8] ^= 0x01;
        // Tampered ISIZE -> InvalidLength
        gzip_c[gzip_c.len - 1] ^= 0x01;

        try testing.expectError(error.InvalidLength, runRx(&arena, "decompress_gzip_pipeline", gzip_c, 0));

        gzip_c[gzip_c.len - 1] ^= 0x01;
        // Bad gzip magic -> InvalidHeader
        var bad_magic = try allocator.dupe(u8, gzip_c);

        defer allocator.free(bad_magic);

        bad_magic[1] = 0x8a;

        try testing.expectError(error.InvalidHeader, runRx(&arena, "decompress_gzip_pipeline", bad_magic, 0));
        // Truncated gzip -> TruncatedInput
        try testing.expectError(error.TruncatedInput, runRx(&arena, "decompress_gzip_pipeline", gzip_c[0..17], 0));
    }

    // Invalid compression levels
    for ([_]i32{ -2, 13 }) |bad_lvl| {
        try testing.expectError(error.InvalidCompressionLevel, runRx(&arena, "compress_zlib_pipeline", sample, bad_lvl));
        try testing.expectError(error.InvalidCompressionLevel, runRx(&arena, "compress_gzip_pipeline", sample, bad_lvl));
    }
}

fn checkRxAllocations(allocator: std.mem.Allocator) !void {
    const sample = "compress_rx OOM cleanup verification payload - repeated repeated repeated 0123456789!";
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const zlib_c = try runRx(&arena, "compress_zlib_pipeline", sample, 6);
    const zlib_d = try runRx(&arena, "decompress_zlib_pipeline", zlib_c, 0);

    try testing.expectEqualStrings(sample, zlib_d);

    const gzip_c = try runRx(&arena, "compress_gzip_pipeline", sample, 6);
    const gzip_d = try runRx(&arena, "decompress_gzip_pipeline", gzip_c, 0);

    try testing.expectEqualStrings(sample, gzip_d);
}

test "std:compress RX OOM allocation failure zero-leak check" {
    try allocation_testing.checkAllAllocationFailures(testing.allocator, checkRxAllocations, .{});
}
