const std = @import("std");
const Error = std.mem.Allocator.Error || error{IndexOutOfBounds};

pub fn readU8s(allocator: std.mem.Allocator, source: []const u8, start: u64, end: u64) Error![]const u8 {
    return read(u8, allocator, source, start, end);
}

pub fn readU32sLe(allocator: std.mem.Allocator, source: []const u8, start: u64, end: u64) Error![]const u32 {
    return read(u32, allocator, source, start, end);
}

pub fn readU64sLe(allocator: std.mem.Allocator, source: []const u8, start: u64, end: u64) Error![]const u64 {
    return read(u64, allocator, source, start, end);
}

pub fn readU16(source: []const u8, offset: u64, little_endian: bool) error{IndexOutOfBounds}!u16 {
    return if (little_endian) readScalar(u16, source, offset, .little) else readScalar(u16, source, offset, .big);
}

pub fn readU16Le(source: []const u8, offset: u64) error{IndexOutOfBounds}!u16 {
    return readScalar(u16, source, offset, .little);
}

pub fn readU16Native(source: []const u8, offset: u64) error{IndexOutOfBounds}!u16 {
    return readScalar(u16, source, offset, @import("builtin").target.cpu.arch.endian());
}

pub inline fn readU32LeOrZero(source: []const u8, offset: u64) u32 {
    return readScalarOrZero(u32, source, offset, .little);
}

pub fn readU32Le(source: []const u8, offset: u64) error{IndexOutOfBounds}!u32 {
    return readScalar(u32, source, offset, .little);
}

pub fn readU32Native(source: []const u8, offset: u64) error{IndexOutOfBounds}!u32 {
    return readScalar(u32, source, offset, @import("builtin").target.cpu.arch.endian());
}

pub inline fn readU64LeOrZero(source: []const u8, offset: u64) u64 {
    return readScalarOrZero(u64, source, offset, .little);
}

pub fn readU64Le(source: []const u8, offset: u64) error{IndexOutOfBounds}!u64 {
    return readScalar(u64, source, offset, .little);
}

pub fn readU64Native(source: []const u8, offset: u64) error{IndexOutOfBounds}!u64 {
    return readScalar(u64, source, offset, @import("builtin").target.cpu.arch.endian());
}

inline fn readScalarOrZero(comptime T: type, source: []const u8, offset: u64, comptime endian: std.builtin.Endian) T {
    const width = @sizeOf(T);

    if (source.len >= width and offset <= source.len - width) {
        @branchHint(.likely);

        return std.mem.readInt(T, source[@intCast(offset)..][0..width], endian);
    }

    return 0;
}

fn readScalar(comptime T: type, source: []const u8, offset: u64, comptime endian: std.builtin.Endian) error{IndexOutOfBounds}!T {
    const width = @sizeOf(T);

    if (offset > source.len or source.len - offset < width) return error.IndexOutOfBounds;

    return std.mem.readInt(T, source[@intCast(offset)..][0..width], endian);
}

fn read(comptime T: type, allocator: std.mem.Allocator, source: []const u8, start: u64, end: u64) Error![]const T {
    if (start > end or end > source.len or (end - start) % @sizeOf(T) != 0) return error.IndexOutOfBounds;

    const raw = source[@intCast(start)..@intCast(end)];
    const output = try allocator.alloc(T, raw.len / @sizeOf(T));

    @memcpy(std.mem.sliceAsBytes(output), raw);

    if (@sizeOf(T) != 1 and @import("builtin").target.cpu.arch.endian() != .little) {
        for (output) |*value| value.* = @byteSwap(value.*);
    }

    return output;
}
