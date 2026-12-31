const builtin = @import("builtin");
const std = @import("std");
const fast = @import("bytes_backend");
const path_util = @import("path_util.zig");
const darwin = @import("darwin_dir.zig");
const meta = @import("io_meta.zig");
const Allocator = std.mem.Allocator;

fn abi() type {
    return @import("zxc_abi").native.@"std:sys/io";
}

pub fn mkdir(io: std.Io, input: anytype) !void {
    try path_util.validate(input.path);

    if (input.recursive) {
        try std.Io.Dir.cwd().createDirPath(io, input.path);
    } else try std.Io.Dir.cwd().createDir(io, input.path, .default_dir);
}

pub fn readdir(allocator: Allocator, io: std.Io, input: []const u8) ![]const []const u8 {
    try path_util.validate(input);

    const directory = try std.Io.Dir.cwd().openDir(io, input, .{ .iterate = true });

    defer directory.close(io);

    var entries: std.ArrayList([]const u8) = .empty;

    errdefer {
        for (entries.items) |entry| allocator.free(entry);

        entries.deinit(allocator);
    }

    var iterator = directory.iterate();

    while (try iterator.next(io)) |entry| {
        if (!fast.isValidUtf8(entry.name)) return error.InvalidUtf8;
        try entries.ensureUnusedCapacity(allocator, 1);

        entries.appendAssumeCapacity(try allocator.dupe(u8, entry.name));
    }

    return entries.toOwnedSlice(allocator);
}

pub fn readdirMetadata(allocator: Allocator, io: std.Io, input: []const u8) ![]const abi().DirectoryEntry {
    try path_util.validateBytes(input);

    if (comptime builtin.os.tag.isDarwin()) {
        if (listMetadata(allocator, io, input, true)) |entries| return entries else |err| switch (err) {
            error.BulkDirectoryUnavailable => {},
            else => |failure| return failure,
        }
    }

    return listMetadata(allocator, io, input, false);
}

pub const readdirMetadataBytes = readdirMetadata;

const EntryStat = struct {
    inode: ?u64,
    size: ?u64 = null,
    mtime: ?i96 = null,
    ctime: ?i96 = null,
};

fn listMetadata(allocator: Allocator, io: std.Io, input: []const u8, comptime bulk: bool) ![]const abi().DirectoryEntry {
    const directory = try std.Io.Dir.cwd().openDir(io, input, .{ .iterate = true });

    defer directory.close(io);

    var entries: std.ArrayList(abi().DirectoryEntry) = .empty;

    errdefer {
        for (entries.items) |entry| allocator.free(entry.name);

        entries.deinit(allocator);
    }

    if (bulk) {
        var iterator: darwin.Iterator = .{ .directory = directory };

        while (try iterator.next()) |entry| {
            if (std.mem.eql(u8, entry.name, ".") or std.mem.eql(u8, entry.name, "..")) continue;
            if (!fast.isValidUtf8(entry.name)) return error.InvalidPath;

            const info: EntryStat = if (entry.stat) |st| .{
                .inode = st.inode,
                .size = st.size,
                .mtime = st.mtime,
                .ctime = st.ctime,
            } else try entryStat(io, directory, entry.name, entry.inode);

            try appendMetadata(allocator, &entries, entry.name, entry.kind, info);
        }
    } else {
        var iterator = directory.iterate();

        while (try iterator.next(io)) |entry| {
            if (!fast.isValidUtf8(entry.name)) return error.InvalidPath;

            const info = try entryStat(io, directory, entry.name, entry.inode);

            try appendMetadata(allocator, &entries, entry.name, entry.kind, info);
        }
    }

    return entries.toOwnedSlice(allocator);
}

fn entryStat(io: std.Io, directory: std.Io.Dir, name: []const u8, inode: u64) !EntryStat {
    const st = directory.statFile(io, name, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return .{ .inode = if (inode != 0) inode else null },
        else => |failure| return failure,
    };

    return .{
        .inode = st.inode,
        .size = st.size,
        .mtime = st.mtime.nanoseconds,
        .ctime = st.ctime.nanoseconds,
    };
}

fn appendMetadata(allocator: Allocator, entries: *std.ArrayList(abi().DirectoryEntry), name: []const u8, file_kind: std.Io.File.Kind, info: EntryStat) !void {
    try entries.ensureUnusedCapacity(allocator, 1);

    const owned_name = try allocator.dupe(u8, name);

    entries.appendAssumeCapacity(.{
        .name = owned_name,
        .kind = meta.mapKind(file_kind),
        .inode = info.inode,
        .size = info.size,
        .mtime_ns = if (info.mtime) |ns| makeTimestamp(ns) else null,
        .ctime_ns = if (info.ctime) |ns| makeTimestamp(ns) else null,
    });
}

fn makeTimestamp(nanoseconds: i96) abi().TimestampNs {
    return .{
        .high = @intCast(nanoseconds >> 64),
        .low = @truncate(@as(u96, @bitCast(nanoseconds))),
    };
}

pub fn mkdtemp(allocator: Allocator, io: std.Io, prefix: []const u8) ![]const u8 {
    try path_util.validate(prefix);

    const hex_digits = "0123456789abcdef";
    const suffix_len = 12;
    const candidate = try allocator.alloc(u8, prefix.len + suffix_len);

    errdefer allocator.free(candidate);
    @memcpy(candidate[0..prefix.len], prefix);

    const permissions: std.Io.Dir.Permissions = if (comptime builtin.os.tag != .windows and std.posix.mode_t != u0)
        .fromMode(0o700)

    else
        .default_dir;

    var attempt: usize = 0;

    while (attempt < 64) : (attempt += 1) {
        var random_bytes: [6]u8 = undefined;

        io.random(&random_bytes);

        for (random_bytes, 0..) |byte, index| {
            candidate[prefix.len + index * 2] = hex_digits[byte >> 4];
            candidate[prefix.len + index * 2 + 1] = hex_digits[byte & 0x0f];
        }

        std.Io.Dir.cwd().createDir(io, candidate, permissions) catch |err| switch (err) {
            error.PathAlreadyExists => continue,
            else => |failure| return failure,
        };

        return candidate;
    }

    return error.PathAlreadyExists;
}

pub fn rmdir(io: std.Io, path: []const u8) !void {
    try path_util.validate(path);
    try std.Io.Dir.cwd().deleteDir(io, path);
}

pub fn unlink(io: std.Io, path: []const u8) !void {
    try path_util.validate(path);
    try std.Io.Dir.cwd().deleteFile(io, path);
}

pub fn unlinkBytes(io: std.Io, path: []const u8) !void {
    try path_util.validateBytes(path);
    try std.Io.Dir.cwd().deleteFile(io, path);
}

pub fn remove(io: std.Io, input: anytype) !void {
    try path_util.validate(input.path);

    if (input.recursive) {
        std.Io.Dir.cwd().deleteTree(io, input.path) catch |err| return switch (err) {
            error.ProcessFdQuotaExceeded, error.SystemFdQuotaExceeded, error.NoDevice => error.SystemResources,
            error.FileTooBig => error.Unexpected,
            else => |failure| failure,
        };

        return;
    }

    std.Io.Dir.cwd().deleteFile(io, input.path) catch |err| switch (err) {
        error.IsDir => try std.Io.Dir.cwd().deleteDir(io, input.path),
        else => |failure| return failure,
    };
}
