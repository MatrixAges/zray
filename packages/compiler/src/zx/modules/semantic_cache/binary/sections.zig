const std = @import("std");
const format = @import("format.zig");
const SectionEntry = format.SectionEntry;
const Sections = @This();

data: []align(format.alignment) const u8,
entries: []const SectionEntry,
end: usize,

pub fn init(data: []align(format.alignment) const u8, count: usize) format.Error!Sections {
    const payload = data[@sizeOf(format.Header)..];

    if (count < format.initial_sections or count > payload.len / @sizeOf(SectionEntry)) return error.InvalidCache;

    const len = count * @sizeOf(SectionEntry);

    return .{ .data = data, .entries = std.mem.bytesAsSlice(SectionEntry, payload[0..len]), .end = @sizeOf(format.Header) + len };
}

pub fn next(self: *Sections) format.Error![]align(format.alignment) const u8 {
    if (self.entries.len == 0) return error.InvalidCache;

    const section = self.entries[0];
    const offset = format.aligned(self.end);

    if (section.byte_offset != offset or offset > self.data.len or section.byte_len > self.data.len - offset)
        return error.InvalidCache;

    self.entries = self.entries[1..];
    self.end = offset + @as(usize, @intCast(section.byte_len));

    return @alignCast(self.data[offset..self.end]);
}

pub fn column(self: *Sections, comptime T: type) format.Error![]const T {
    const data = try self.next();

    if (data.len % @sizeOf(T) != 0) return error.InvalidCache;

    if (T == bool) {
        for (data) |byte| if (byte > 1) return error.InvalidCache;
    } else if (@typeInfo(T) == .@"enum" and @typeInfo(T).@"enum".mode != .nonexhaustive) {
        const Backing = @typeInfo(T).@"enum".tag_type;

        for (std.mem.bytesAsSlice(Backing, data)) |tag| {
            if (std.enums.fromInt(T, tag) == null) return error.InvalidCache;
        }
    }

    return std.mem.bytesAsSlice(T, data);
}
