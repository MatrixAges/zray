const std = @import("std");
const format = @import("format.zig");
const Plan = @import("measure.zig");
const Writer = @This();

output: []u8,

directory: usize = @sizeOf(format.Header),
end: usize,

metadata: []u8 = undefined,
offsets: []u8 = undefined,
blob: []u8 = undefined,
text_end: u32 = 0,
pub fn init(output: []u8, plan: Plan) Writer {
    var self: Writer = .{ .output = output, .end = @sizeOf(format.Header) + plan.sections * @sizeOf(format.SectionEntry) };
    self.metadata = self.reserve(plan.metadata);
    self.offsets = self.reserve(plan.strings * @sizeOf(u32));
    self.blob = self.reserve(plan.blob);

    @memset(self.offsets[0..4], 0);

    return self;
}

fn reserve(self: *Writer, len: usize) []u8 {
    const offset = format.aligned(self.end);
    const section: format.SectionEntry = .{ .byte_offset = offset, .byte_len = len };

    @memset(self.output[self.end..offset], 0);
    @memcpy(self.output[self.directory..][0..@sizeOf(format.SectionEntry)], std.mem.asBytes(&section));

    self.directory += @sizeOf(format.SectionEntry);
    self.end = offset + len;

    return self.output[offset..self.end];
}

pub fn column(self: *Writer, value: []const u8) format.EncodeError!void {
    @memcpy(self.reserve(value.len), value);
}

pub fn bytes(self: *Writer, value: []const u8) format.EncodeError!void {
    @memcpy(self.metadata[0..value.len], value);

    self.metadata = self.metadata[value.len..];
}

pub fn text(self: *Writer, value: []const u8) format.EncodeError!void {
    @memcpy(self.blob[0..value.len], value);

    self.blob = self.blob[value.len..];
    self.text_end += @intCast(value.len);
    self.offsets = self.offsets[4..];

    @memcpy(self.offsets[0..4], std.mem.asBytes(&self.text_end));
}
