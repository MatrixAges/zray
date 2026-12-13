const std = @import("std");

pub fn debug(io: std.Io, message: []const u8) void {
    writeLine(io, "[DEBUG] ", message);
}

pub fn info(io: std.Io, message: []const u8) void {
    writeLine(io, "[INFO] ", message);
}

pub fn warn(io: std.Io, message: []const u8) void {
    writeLine(io, "[WARN] ", message);
}

pub fn @"error"(io: std.Io, message: []const u8) void {
    writeLine(io, "[ERROR] ", message);
}

fn writeLine(io: std.Io, prefix: []const u8, message: []const u8) void {
    var buffer: [4096]u8 = undefined;
    var writer = std.Io.File.stderr().writerStreaming(io, &buffer);

    writer.interface.writeAll(prefix) catch return;
    writer.interface.writeAll(message) catch return;
    writer.interface.writeAll("\n") catch return;
    writer.interface.flush() catch return;
}
