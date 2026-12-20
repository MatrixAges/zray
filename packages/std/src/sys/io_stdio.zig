const std = @import("std");
const Allocator = std.mem.Allocator;

pub fn readStdin(allocator: Allocator, io: std.Io, max_bytes: u64) ![]const u8 {
    var buffer: [4096]u8 = undefined;
    var reader = std.Io.File.stdin().readerStreaming(io, &buffer);

    return reader.interface.allocRemaining(allocator, .limited64(max_bytes));
}

pub fn writeStdout(io: std.Io, data: []const u8) !void {
    try writeStdio(.stdout(), io, data);
}

pub fn writeStderr(io: std.Io, data: []const u8) !void {
    try writeStdio(.stderr(), io, data);
}

fn writeStdio(file: std.Io.File, io: std.Io, data: []const u8) !void {
    var buffer: [4096]u8 = undefined;
    var writer = file.writerStreaming(io, &buffer);

    try writer.interface.writeAll(data);
    try writer.interface.flush();
}
