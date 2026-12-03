const std = @import("std");
const format = @import("format.zig");
const Plan = @This();

metadata: usize = 0,
sections: usize = format.initial_sections,
columns: usize = 0,
strings: usize = 1,
blob: usize = 0,
pub fn bytes(self: *Plan, value: []const u8) format.EncodeError!void {
    self.metadata = try add(self.metadata, value.len);
}

pub fn text(self: *Plan, value: []const u8) format.EncodeError!void {
    self.strings = try add(self.strings, 1);
    self.blob = try add(self.blob, value.len);

    if (self.blob > std.math.maxInt(u32)) return error.OutOfMemory;
}

pub fn column(self: *Plan, value: []const u8) format.EncodeError!void {
    self.sections = try add(self.sections, 1);
    self.columns = try add(try round(self.columns), value.len);
}

pub fn size(self: Plan) format.EncodeError!usize {
    if (self.sections > std.math.maxInt(u32)) return error.OutOfMemory;

    const directory = try multiply(self.sections, @sizeOf(format.SectionEntry));
    const header = try add(@sizeOf(format.Header), directory);
    const after_meta = try round(try add(header, self.metadata));
    const offsets = try multiply(self.strings, @sizeOf(u32));
    const after_offsets = try round(try add(after_meta, offsets));
    const blob_end = try add(after_offsets, self.blob);

    if (self.sections == format.initial_sections) return blob_end;

    return try add(try round(blob_end), self.columns);
}

fn round(value: usize) format.EncodeError!usize {
    return std.mem.alignBackward(usize, try add(value, format.alignment - 1), format.alignment);
}

fn add(left: usize, right: usize) format.EncodeError!usize {
    return std.math.add(usize, left, right) catch error.OutOfMemory;
}

fn multiply(left: usize, right: usize) format.EncodeError!usize {
    return std.math.mul(usize, left, right) catch error.OutOfMemory;
}
