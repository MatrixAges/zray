const std = @import("std");
const allocation_testing = @import("allocation_testing");
const bytes = @import("standard").bytes;

test "bytes.indexOfAny covers empty, scalar, <=4 SIMD, and >4 fallback paths" {
    const long = "0123456789abcdef0123456789abcdefX\nY\tZ";

    try std.testing.expectEqual(@as(?u64, null), bytes.indexOfAny("", 0, "\n\r"));
    try std.testing.expectEqual(@as(?u64, null), bytes.indexOfAny("abc", 3, "a"));
    try std.testing.expectEqual(@as(?u64, null), bytes.indexOfAny("abc", 0, ""));
    try std.testing.expectEqual(@as(?u64, 2), bytes.indexOfAny("abc", 0, "c"));
    try std.testing.expectEqual(@as(?u64, 33), bytes.indexOfAny(long, 0, "\r\n"));
    try std.testing.expectEqual(@as(?u64, 35), bytes.indexOfAny(long, 34, "\t\r"));
    try std.testing.expectEqual(@as(?u64, 32), bytes.indexOfAny(long, 0, "VWXYZ"));
    try std.testing.expectEqual(@as(?u64, null), bytes.indexOfAny(long, 0, "?!@#"));
}

test "bytes.spanAsciiWhitespace spans spaces tabs CR LF across SIMD chunks" {
    const spaces = @as([40]u8, @splat(' ')) ++ "\t\n\r end";

    try std.testing.expectEqual(@as(u64, 0), bytes.spanAsciiWhitespace("", 0));
    try std.testing.expectEqual(@as(u64, 4), bytes.spanAsciiWhitespace("abcd", 4));
    try std.testing.expectEqual(@as(u64, 0), bytes.spanAsciiWhitespace("abc", 0));
    try std.testing.expectEqual(@as(u64, 44), bytes.spanAsciiWhitespace(spaces, 0));
    try std.testing.expectEqual(@as(u64, 44), bytes.spanAsciiWhitespace(spaces, 31));
    try std.testing.expectEqual(@as(u64, 44), bytes.spanAsciiWhitespace(spaces, 40));
}

test "bytes.readU32Le and readU64Le handle boundaries and little-endian decoding" {
    const raw = [_]u8{ 0x78, 0x56, 0x34, 0x12, 0xef, 0xcd, 0xab, 0x90, 0x01 };

    try std.testing.expectEqual(@as(u32, 0x12345678), try bytes.readU32Le(&raw, 0));
    try std.testing.expectEqual(@as(u64, 0x90abcdef12345678), try bytes.readU64Le(&raw, 0));
    try std.testing.expectError(error.IndexOutOfBounds, bytes.readU32Le(&raw, 6));
    try std.testing.expectError(error.IndexOutOfBounds, bytes.readU64Le(&raw, 2));
}

test "bytes.readU16, readU16Le, and readU*Native handle endianness and boundaries" {
    const raw = [_]u8{ 0x78, 0x56, 0x34, 0x12, 0xef, 0xcd, 0xab, 0x90, 0x01 };
    const native = @import("builtin").target.cpu.arch.endian();

    try std.testing.expectEqual(@as(u16, 0x5678), try bytes.readU16(&raw, 0, true));
    try std.testing.expectEqual(@as(u16, 0x7856), try bytes.readU16(&raw, 0, false));
    try std.testing.expectEqual(@as(u16, 0x5678), try bytes.readU16Le(&raw, 0));
    try std.testing.expectEqual(std.mem.readInt(u16, raw[0..2], native), try bytes.readU16Native(&raw, 0));
    try std.testing.expectEqual(std.mem.readInt(u32, raw[0..4], native), try bytes.readU32Native(&raw, 0));
    try std.testing.expectEqual(std.mem.readInt(u64, raw[0..8], native), try bytes.readU64Native(&raw, 0));
    try std.testing.expectError(error.IndexOutOfBounds, bytes.readU16(&raw, 8, true));
    try std.testing.expectError(error.IndexOutOfBounds, bytes.readU16Le(&raw, 8));
    try std.testing.expectError(error.IndexOutOfBounds, bytes.readU16Native(&raw, 8));
    try std.testing.expectError(error.IndexOutOfBounds, bytes.readU32Native(&raw, 6));
    try std.testing.expectError(error.IndexOutOfBounds, bytes.readU64Native(&raw, 2));
}

test "bytes.concatAll releases allocations on success and OOM" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, struct {
        fn run(allocator: std.mem.Allocator) !void {
            const chunks = [_][]const u8{ "alpha", "-", "beta", "", "-gamma" };
            const joined = try bytes.concatAll(allocator, &chunks);

            defer allocator.free(joined);

            try std.testing.expectEqualStrings("alpha-beta-gamma", joined);
        }
    }.run, .{});
}
