const std = @import("std");
const Inputs = @import("watch_inputs").Inputs;
const FileKind = @import("publication_abi").native.@"zig:publication_host".PublicationFileKind;

const ObservedPaths = struct {
    logical: []const []const u8,
    physical: []const []const u8,
};

pub fn collectPaths(allocator: std.mem.Allocator, inputs: *const Inputs) !ObservedPaths {
    const count = inputs.entries.count();
    const logical_inputs = try allocator.alloc([]const u8, count);
    const physical_inputs = try allocator.alloc([]const u8, count);
    var entries = inputs.entries.iterator();
    var index: usize = 0;

    while (entries.next()) |entry| : (index += 1) {
        logical_inputs[index] = entry.key_ptr.*;

        physical_inputs[index] = switch (entry.value_ptr.state) {
            .file => |file| file.physical_path,
            .directory => |directory| directory.physical_path,
            else => entry.key_ptr.*,
        };
    }

    return .{ .logical = logical_inputs, .physical = physical_inputs };
}

pub fn resolvePublicationPath(allocator: std.mem.Allocator, io: std.Io, path: []const u8, allow_missing: bool) ![]const u8 {
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;

    const length = std.Io.Dir.cwd().realPathFile(io, path, &buffer) catch |err| {
        if (allow_missing and err == error.FileNotFound) return "";

        return err;
    };

    return allocator.dupe(u8, buffer[0..length]);
}

pub fn readPublicationFileKind(io: std.Io, path: []const u8) !FileKind {
    const metadata = std.Io.Dir.cwd().statFile(io, path, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return .Missing,
        inline else => |cause| return cause,
    };

    return switch (metadata.kind) {
        .file => .Regular,
        .sym_link => .Symlink,
        else => .Other,
    };
}
