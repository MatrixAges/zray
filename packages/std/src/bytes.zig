const std = @import("std");
const fast = @import("bytes_backend");

pub fn join(allocator: std.mem.Allocator, separator: []const u8, values: []const []const u8) std.mem.Allocator.Error![]const u8 {
    return std.mem.join(allocator, separator, values);
}

pub fn concatAll(allocator: std.mem.Allocator, chunks: []const []const u8) std.mem.Allocator.Error![]const u8 {
    return std.mem.concat(allocator, u8, chunks);
}

const reader = @import("bytes/reader.zig");
pub const readU8s = reader.readU8s;
pub const readU32sLe = reader.readU32sLe;
pub const readU64sLe = reader.readU64sLe;
pub const readU16 = reader.readU16;
pub const readU16Le = reader.readU16Le;
pub const readU16Native = reader.readU16Native;
pub const readU32Le = reader.readU32Le;
pub const readU32LeOrZero = reader.readU32LeOrZero;
pub const readU32Native = reader.readU32Native;
pub const readU64Le = reader.readU64Le;
pub const readU64LeOrZero = reader.readU64LeOrZero;
pub const readU64Native = reader.readU64Native;

pub fn repeat(allocator: std.mem.Allocator, count_value: u64, value: u8) std.mem.Allocator.Error![]const u8 {
    const length = std.math.cast(usize, count_value) orelse return error.OutOfMemory;
    const output = try allocator.alloc(u8, length);

    @memset(output, value);

    return output;
}

pub fn mask(allocator: std.mem.Allocator, value: []const u8, bits: u8) std.mem.Allocator.Error![]const u8 {
    const output = try allocator.alloc(u8, value.len);

    for (output, value) |*byte, source| byte.* = source & bits;

    return output;
}

pub fn fromText(text: []const u8) []const u8 {
    return text;
}

pub fn encodeU32Le(allocator: std.mem.Allocator, value: u32) std.mem.Allocator.Error![]const u8 {
    const output = try allocator.create([@sizeOf(u32)]u8);

    std.mem.writeInt(u32, output, value, .little);

    return output;
}

pub fn encodeU64Le(allocator: std.mem.Allocator, value: u64) std.mem.Allocator.Error![]const u8 {
    const output = try allocator.create([@sizeOf(u64)]u8);

    std.mem.writeInt(u64, output, value, .little);

    return output;
}

pub fn encodeU32sLe(allocator: std.mem.Allocator, values: []const u32) std.mem.Allocator.Error![]const u8 {
    const byte_len = std.math.mul(usize, values.len, @sizeOf(u32)) catch return error.OutOfMemory;
    const output = try allocator.alloc(u8, byte_len);

    for (values, 0..) |value, index| {
        std.mem.writeInt(u32, output[index * @sizeOf(u32) ..][0..@sizeOf(u32)], value, .little);
    }

    return output;
}

pub fn encodeU64sLe(allocator: std.mem.Allocator, values: []const u64) std.mem.Allocator.Error![]const u8 {
    const byte_len = std.math.mul(usize, values.len, @sizeOf(u64)) catch return error.OutOfMemory;
    const output = try allocator.alloc(u8, byte_len);

    for (values, 0..) |value, index| {
        std.mem.writeInt(u64, output[index * @sizeOf(u64) ..][0..@sizeOf(u64)], value, .little);
    }

    return output;
}

pub fn count(haystack: []const u8, needle: u8) u64 {
    return @intCast(@import("bytes/find.zig").countScalar(haystack, needle));
}

pub fn allEqual(source: []const u8, start: u64, end: u64, value: u8) error{IndexOutOfBounds}!bool {
    if (start > end or end > source.len) return error.IndexOutOfBounds;

    return std.mem.allEqual(u8, source[@intCast(start)..@intCast(end)], value);
}

pub inline fn indexOfScalar(haystack: []const u8, start: u64, needle: u8) ?u64 {
    if (start >= haystack.len) return null;

    return if (@import("bytes/find.zig").findScalar(haystack, @intCast(start), needle)) |index| @intCast(index) else null;
}

pub fn indexOfAny(haystack: []const u8, start: u64, needles: []const u8) ?u64 {
    if (start >= haystack.len) return null;

    return if (@import("bytes/find.zig").findAny(haystack, @intCast(start), needles)) |index| @intCast(index) else null;
}

pub fn spanAsciiWhitespace(haystack: []const u8, start: u64) u64 {
    if (start >= haystack.len) return haystack.len;

    return @intCast(@import("bytes/find.zig").spanAsciiWhitespace(haystack, @intCast(start)));
}

pub fn lastIndexOfScalar(haystack: []const u8, needle: u8) ?u64 {
    return if (std.mem.lastIndexOfScalar(u8, haystack, needle)) |index| @intCast(index) else null;
}

pub fn indexOfSlice(haystack: []const u8, start: u64, needle: []const u8) ?u64 {
    if (start > haystack.len) return null;

    return if (@import("bytes/find.zig").find(haystack, @intCast(start), needle)) |index| @intCast(index) else null;
}

pub fn indexOfText(haystack: []const u8, start: u64, needle: []const u8) ?u64 {
    return indexOfSlice(haystack, start, needle);
}

pub inline fn startsWith(haystack: []const u8, start: u64, prefix: []const u8) bool {
    if (start > haystack.len or prefix.len > haystack.len - start) return false;

    return fast.equal(haystack[@intCast(start)..][0..prefix.len], prefix);
}

pub fn slice(in: []const u8, start: u64, end: u64) error{IndexOutOfBounds}![]const u8 {
    if (start > end or end > in.len) return error.IndexOutOfBounds;

    return in[@intCast(start)..@intCast(end)];
}

pub fn startsWithText(haystack: []const u8, start: u64, prefix: []const u8) bool {
    return startsWith(haystack, start, prefix);
}

pub fn startsWithTextIgnoreAsciiCase(haystack: []const u8, prefix: []const u8) bool {
    return prefix.len <= haystack.len and std.ascii.eqlIgnoreCase(haystack[0..prefix.len], prefix);
}

pub const equals = fast.equal;

pub fn lessThan(left: []const u8, right: []const u8) bool {
    return std.mem.lessThan(u8, left, right);
}

pub const hashSeeded = fast.hash;

pub fn hash(in: []const u8) u64 {
    return fast.hash(0, in);
}

pub fn readU32(in: []const u8, offset: u64, little_endian: bool) error{IndexOutOfBounds}!u32 {
    const width = @sizeOf(u32);

    if (offset > in.len or in.len - offset < width) return error.IndexOutOfBounds;

    const value: *const [width]u8 = in[@intCast(offset)..][0..width];

    return if (little_endian) std.mem.readInt(u32, value, .little) else std.mem.readInt(u32, value, .big);
}
