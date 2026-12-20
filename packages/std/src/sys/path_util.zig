const std = @import("std");
const fast = @import("bytes_backend");

pub fn validate(path: []const u8) error{ InvalidPath, InvalidUtf8 }!void {
    try validateBytes(path);
    if (!fast.isValidUtf8(path)) return error.InvalidUtf8;
}

pub fn validateBytes(path: []const u8) error{InvalidPath}!void {
    if (std.mem.indexOfScalar(u8, path, 0) != null) return error.InvalidPath;
}
