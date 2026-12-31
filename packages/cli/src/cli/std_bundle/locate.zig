const std = @import("std");

pub fn find(io: std.Io, allocator: std.mem.Allocator, env: ?*const std.process.Environ.Map) !?[]const u8 {
    if (env) |vars| {
        if (vars.get("ZXC_STD_BUNDLE")) |path| {
            if (path.len == 0) return null;

            std.Io.Dir.cwd().access(io, path, .{}) catch return null;

            return try allocator.dupe(u8, path);
        }
    }

    const exe = std.process.executablePathAlloc(io, allocator) catch return null;

    defer allocator.free(exe);

    const dir = std.fs.path.dirname(exe) orelse return null;
    const share = try std.fs.path.resolve(allocator, &.{ dir, "..", "share", "zxc", "std.zxcir" });

    if (std.Io.Dir.cwd().access(io, share, .{})) |_| return share else |_| allocator.free(share);

    const local = try std.fs.path.join(allocator, &.{ dir, "std.zxcir" });

    if (std.Io.Dir.cwd().access(io, local, .{})) |_| return local else |_| allocator.free(local);

    return null;
}
