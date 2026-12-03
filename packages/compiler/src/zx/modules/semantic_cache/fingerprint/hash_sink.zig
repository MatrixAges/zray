const std = @import("std");
const Sha256 = std.crypto.hash.sha2.Sha256;
const Error = std.mem.Allocator.Error;
const Sink = @This();

hash: Sha256 = Sha256.init(.{}),
pub fn bytes(self: *Sink, value: []const u8) Error!void {
    self.hash.update(value);
}

pub fn text(self: *Sink, value: []const u8) Error!void {
    try self.column(value);
}

pub fn column(self: *Sink, value: []const u8) Error!void {
    const len: u64 = value.len;

    self.hash.update(std.mem.asBytes(&len));

    try self.bytes(value);
}
