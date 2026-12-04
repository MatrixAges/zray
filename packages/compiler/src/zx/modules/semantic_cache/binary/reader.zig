const std = @import("std");
const format = @import("format.zig");
const Reader = @This();

data: []align(format.alignment) const u8,
metadata: []const u8,
offsets: []const u32,
blob: []const u8,
column_starts: []const u64,
column_ends: []const u64,

column_index: usize = 0,
pub fn init(data: []align(format.alignment) const u8, layout: anytype) Reader {
    const offsets_bytes: []align(format.alignment) const u8 = @alignCast(data[@intCast(layout.offsets.start)..@intCast(layout.offsets.end)]);

    return .{
        .data = data,
        .metadata = data[@intCast(layout.metadata.start)..@intCast(layout.metadata.end)],
        .offsets = std.mem.bytesAsSlice(u32, offsets_bytes),
        .blob = data[@intCast(layout.blob.start)..@intCast(layout.blob.end)],
        .column_starts = layout.column_starts,
        .column_ends = layout.column_ends,
    };
}

pub fn read(self: *Reader, comptime T: type) format.Error!T {
    if (@sizeOf(T) > self.metadata.len) return error.InvalidCache;

    const value = std.mem.bytesToValue(T, self.metadata[0..@sizeOf(T)]);

    self.metadata = self.metadata[@sizeOf(T)..];

    return value;
}

pub fn text(self: *Reader) format.Error![]const u8 {
    if (self.offsets.len < 2) return error.InvalidCache;

    const value = self.blob[self.offsets[0]..self.offsets[1]];

    self.offsets = self.offsets[1..];

    return value;
}

pub fn column(self: *Reader, comptime T: type) format.Error![]const T {
    if (self.column_index >= self.column_starts.len) return error.InvalidCache;

    const start: usize = @intCast(self.column_starts[self.column_index]);
    const end: usize = @intCast(self.column_ends[self.column_index]);
    self.column_index += 1;

    const slice: []align(format.alignment) const u8 = @alignCast(self.data[start..end]);

    if (slice.len % @sizeOf(T) != 0) return error.InvalidCache;

    if (T == bool) {
        for (slice) |byte| if (byte > 1) return error.InvalidCache;
    } else if (@typeInfo(T) == .@"enum" and @typeInfo(T).@"enum".mode != .nonexhaustive) {
        const Backing = @typeInfo(T).@"enum".tag_type;

        for (std.mem.bytesAsSlice(Backing, slice)) |tag| if (std.enums.fromInt(T, tag) == null) return error.InvalidCache;
    }

    return std.mem.bytesAsSlice(T, slice);
}

pub fn remaining(self: Reader) usize {
    return self.metadata.len + (self.offsets.len - 1) + (self.column_starts.len - self.column_index);
}

pub fn done(self: Reader) bool {
    return self.remaining() == 0;
}
