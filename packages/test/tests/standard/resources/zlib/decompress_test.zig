const std = @import("std");
const allocation_testing = @import("allocation_testing");
const zlib = @import("standard").zlib;
const fixtures = @import("fixtures.zig");
const Format = enum { gzip, zlib, raw };
const Failure = enum { limit, checksum, length, truncated };

test "zlib gunzip releases all output allocations" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkSuccess, .{Format.gzip});
}

test "zlib inflate releases all output allocations" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkSuccess, .{Format.zlib});
}

test "zlib inflateRaw releases all output allocations" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkSuccess, .{Format.raw});
}

test "zlib gunzip releases output when limit is exceeded" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkFailure, .{ Format.gzip, Failure.limit });
}

test "zlib inflate releases output when limit is exceeded" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkFailure, .{ Format.zlib, Failure.limit });
}

test "zlib inflateRaw releases output when limit is exceeded" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkFailure, .{ Format.raw, Failure.limit });
}

test "zlib gunzip releases decoded output on checksum failure" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkFailure, .{ Format.gzip, Failure.checksum });
}

test "zlib inflate releases decoded output on checksum failure" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkFailure, .{ Format.zlib, Failure.checksum });
}

test "zlib gunzip releases decoded output on length failure" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkFailure, .{ Format.gzip, Failure.length });
}

test "zlib gunzip releases decoded output on truncated footer" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkFailure, .{ Format.gzip, Failure.truncated });
}

fn input(format: Format) []const u8 {
    return switch (format) {
        .gzip => &fixtures.gzip,
        .zlib => &fixtures.zlib,
        .raw => &fixtures.raw,
    };
}

fn execute(allocator: std.mem.Allocator, format: Format, data: []const u8, limit: u32) ![]const u8 {
    return switch (format) {
        .gzip => zlib.gunzip(allocator, &.{ .data = data, .max_output_length = limit }),
        .zlib => zlib.inflate(allocator, &.{ .data = data, .max_output_length = limit }),
        .raw => zlib.inflateRaw(allocator, &.{ .data = data, .max_output_length = limit }),
    };
}

fn checkSuccess(allocator: std.mem.Allocator, format: Format) !void {
    const output = try execute(allocator, format, input(format), 3);

    defer allocator.free(output);

    try std.testing.expectEqualStrings("abc", output);
}

fn checkFailure(allocator: std.mem.Allocator, format: Format, failure: Failure) !void {
    var storage: [64]u8 = undefined;
    const source = input(format);

    @memcpy(storage[0..source.len], source);

    var data = storage[0..source.len];

    switch (failure) {
        .checksum => data[data.len - (if (format == .gzip) @as(usize, 8) else 4)] ^= 1,
        .length => data[data.len - 4] ^= 1,
        .truncated => data = data[0 .. data.len - 1],
        .limit => {},
    }

    const output = execute(allocator, format, data, if (failure == .limit) 2 else 3) catch |err| {
        if (err == error.OutOfMemory) return err;

        const expected = switch (failure) {
            .limit => error.OutputTooLarge,
            .checksum => error.InvalidChecksum,
            .length => error.InvalidLength,
            .truncated => error.EndOfStream,
        };

        try std.testing.expectEqual(expected, err);

        return;
    };

    defer allocator.free(output);

    return error.TestExpectedError;
}

test "zlib gunzip handles multi-member and large online-checksummed streams" {
    const allocator = std.testing.allocator;
    const combined = fixtures.gzip ++ fixtures.gzip;
    const multi = try zlib.gunzip(allocator, &.{ .data = &combined, .max_output_length = 16 });

    defer allocator.free(multi);

    try std.testing.expectEqualStrings("abcabc", multi);

    const large = try allocator.alloc(u8, 80 * 1024);

    defer allocator.free(large);

    for (large, 0..) |*byte, index| byte.* = @truncate(index *% 31 +% 7);

    const compressed = try zlib.gzip(allocator, large);

    defer allocator.free(compressed);

    const roundtrip = try zlib.gunzip(allocator, &.{ .data = compressed, .max_output_length = @intCast(large.len) });

    defer allocator.free(roundtrip);

    try std.testing.expectEqualSlices(u8, large, roundtrip);
}

fn buildZstdRawFrame(payload: []const u8, out: []u8) []const u8 {
    var pos: usize = 0;

    std.mem.writeInt(u32, out[pos..][0..4], 0xFD2FB528, .little);

    pos += 4;
    // Single_Segment_Flag (0x20) | Content_Checksum_Flag (0x04), 1-byte Frame_Content_Size.
    out[pos] = 0x24;
    pos += 1;
    out[pos] = @intCast(payload.len);
    pos += 1;

    // Block header: Last_Block=1, Block_Type=0 (raw), Block_Size=payload.len.
    const block_header: u24 = (@as(u24, @intCast(payload.len)) << 3) | 1;

    std.mem.writeInt(u24, out[pos..][0..3], block_header, .little);

    pos += 3;

    @memcpy(out[pos..][0..payload.len], payload);

    pos += payload.len;

    const checksum: u32 = @truncate(std.hash.XxHash64.hash(0, payload));

    std.mem.writeInt(u32, out[pos..][0..4], checksum, .little);

    pos += 4;

    return out[0..pos];
}

fn checkZstdSmallFrame(allocator: std.mem.Allocator) !void {
    var frame_buf: [64]u8 = undefined;
    const frame = buildZstdRawFrame("abc", &frame_buf);
    const decoded = try zlib.zstdDecompress(allocator, &.{ .data = frame, .max_output_length = 3, .max_window_length = 1024 });

    defer allocator.free(decoded);

    try std.testing.expectEqualStrings("abc", decoded);

    if (zlib.zstdDecompress(allocator, &.{ .data = frame, .max_output_length = 2, .max_window_length = 1024 })) |unexpected| {
        allocator.free(unexpected);

        return error.TestExpectedError;
    } else |err| {
        if (err == error.OutOfMemory) return err;

        try std.testing.expectEqual(error.OutputTooLarge, err);
    }

    frame_buf[frame.len - 1] ^= 1;

    if (zlib.zstdDecompress(allocator, &.{ .data = frame, .max_output_length = 3, .max_window_length = 1024 })) |unexpected| {
        allocator.free(unexpected);

        return error.TestExpectedError;
    } else |err| {
        if (err == error.OutOfMemory) return err;
        try std.testing.expectEqual(error.InvalidChecksum, err);
    }
}

test "zlib zstdDecompress validates small frames and online checksum across allocation failures" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkZstdSmallFrame, .{});
}
