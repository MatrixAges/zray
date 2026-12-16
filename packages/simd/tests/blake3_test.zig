const std = @import("std");
const simd = @import("simd");
const Reference = std.crypto.hash.Blake3;

fn check(comptime Hash: type, data: []const u8, expected: *const [32]u8) !void {
    var actual: [32]u8 = undefined;

    Hash.hash(data, &actual);

    try std.testing.expectEqualSlices(u8, expected, &actual);

    for ([_]usize{ 1, 7, 63, 500, 4095, 8192 }) |step| {
        var h = Hash.init(.{});
        var offset: usize = 0;

        while (offset < data.len) {
            const next = @min(offset + step, data.len);

            h.update(data[offset..next]);

            offset = next;
        }

        h.update(&.{});
        h.final(&actual);

        try std.testing.expectEqualSlices(u8, expected, &actual);
    }
}

test "one-shot and streaming BLAKE3 match the standard library" {
    var bytes: [131072]u8 = undefined;

    for (&bytes, 0..) |*b, i| b.* = @intCast(i % 251);

    for ([_]usize{ 0, 1, 63, 64, 65, 1023, 1024, 1025, 2048, 4096, 4097, 8192, 16385, 65536, 131072 }) |len| {
        const data = bytes[0..len];
        var expected: [32]u8 = undefined;

        Reference.hash(data, &expected, .{});

        try check(simd.SimdBlake3, data, &expected);
        try check(simd.Blake3(true), data, &expected);
    }
}

fn writerDigest(comptime Hasher: type, data: []const u8) ![32]u8 {
    var buf: [128]u8 = undefined;
    var hashing = std.Io.Writer.Hashing(Hasher).init(&buf);
    var offset: usize = 0;

    while (offset < data.len) {
        for ([_]usize{ 7, 61, 1025, 8193 }) |size| {
            const end = @min(offset + size, data.len);

            try hashing.writer.writeAll(data[offset..end]);

            offset = end;

            if (offset == data.len) break;
        }
    }

    try hashing.writer.flush();

    var digest: [32]u8 = undefined;

    hashing.hasher.final(&digest);

    return digest;
}

test "BLAKE3 hashing writers match the standard library across uneven writes" {
    var bytes: [16384]u8 = undefined;

    for (&bytes, 0..) |*b, i| b.* = @intCast(i % 251);

    for ([_]usize{ 0, 64, 1024, 4096, 16384 }) |len| {
        const data = bytes[0..len];
        const expected = try writerDigest(Reference, data);

        inline for (.{ simd.SimdBlake3, simd.blake3.Blake3(true) }) |Hasher| {
            const actual = try writerDigest(Hasher, data);

            try std.testing.expectEqualSlices(u8, &expected, &actual);
        }
    }
}

test "final preserves the rightmost branch for later updates" {
    var h = simd.SimdBlake3.init(.{});
    var bytes: [17411]u8 = undefined;

    for (&bytes, 0..) |*b, i| b.* = @truncate(i ^ (i >> 8));

    var offset: usize = 0;

    for ([_]usize{ 1025, 10240, 17411 }) |next| {
        h.update(bytes[offset..next]);

        offset = next;

        var expected: [32]u8 = undefined;
        var actual: [32]u8 = undefined;

        Reference.hash(bytes[0..next], &expected, .{});
        h.final(&actual);

        try std.testing.expectEqualSlices(u8, &expected, &actual);
    }
}
