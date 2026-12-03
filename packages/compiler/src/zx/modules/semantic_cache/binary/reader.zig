const std = @import("std");
const format = @import("format.zig");
const Sections = @import("sections.zig");
const Reader = @This();

sections: Sections,
metadata: []const u8,
offsets: []const u32,
blob: []const u8,
pub fn init(data: []align(format.alignment) const u8, count: usize) format.Error!Reader {
    var sections = try Sections.init(data, count);
    const metadata = try sections.next();
    const offsets = try sections.column(u32);
    const blob = try sections.next();

    if (offsets.len == 0 or offsets[0] != 0 or offsets[offsets.len - 1] != blob.len) return error.InvalidCache;

    for (offsets[0 .. offsets.len - 1], offsets[1..]) |start, end| {
        if (start > end) return error.InvalidCache;
    }

    return .{ .sections = sections, .metadata = metadata, .offsets = offsets, .blob = blob };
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

pub fn remaining(self: Reader) usize {
    return self.metadata.len + (self.offsets.len - 1) + self.sections.entries.len;
}

pub fn done(self: Reader) bool {
    return self.remaining() == 0 and self.sections.end == self.sections.data.len;
}
