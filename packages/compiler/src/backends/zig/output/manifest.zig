const std = @import("std");
pub const name = ".zxc-files";
pub const Listed = struct { paths: []const []const u8, hashes: []const u64 };

pub fn list(comptime generated: ?type, allocator: std.mem.Allocator, text: []const u8) !Listed {
    if (generated) |entry| {
        const listed = try entry.executeValue(allocator, &.{ .text = text });

        return .{ .paths = listed.paths, .hashes = listed.hashes };
    }

    const count = std.mem.countScalar(u8, text, '\n') + 1;
    const paths = try allocator.alloc([]const u8, count);
    const hashes = try allocator.alloc(u64, count);
    var lines = std.mem.splitScalar(u8, text, '\n');
    var length: usize = 0;

    while (lines.next()) |line| {
        if (line.len < 18) continue;

        paths[length] = line[17..];
        hashes[length] = try std.fmt.parseInt(u64, line[0..16], 16);
        length += 1;
    }

    return .{ .paths = paths[0..length], .hashes = hashes[0..length] };
}

pub fn writeManifest(out: *std.Io.Writer, paths: []const []const u8, hashes: []const u64) !void {
    for (paths, hashes) |path, hash| try out.print("{x:0>16} {s}\n", .{ hash, path });
}
