const std = @import("std");
const pkgs = @import("pkgs");
const maximum_bytes = @import("../host.zig").maximum_bytes;
const LoadedLock = struct { lock: pkgs.Lock, source: []const u8 };

pub fn loadLock(io: std.Io, allocator: std.mem.Allocator, root: []const u8) !?LoadedLock {
    const path = try std.fs.path.join(allocator, &.{ root, "pkg.lock.json" });
    const source = (try readLockFile(io, allocator, path)) orelse return null;
    const parsed = try pkgs.Lock.parse(allocator, source);

    return .{ .lock = parsed.value, .source = source };
}

fn readLockFile(io: std.Io, allocator: std.mem.Allocator, path: []const u8) !?[]const u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(maximum_bytes)) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
}
