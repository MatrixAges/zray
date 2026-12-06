const std = @import("std");
const builtin = @import("builtin");
const darwin = @import("darwin_directory.zig");
const api = @import("zxc_abi").native.@"std:fs";
const abi_helper = @import("../abi.zig");
const fast = @import("bytes_backend");
const path = @import("path.zig");
const metadata = @import("metadata.zig");
const Allocator = std.mem.Allocator;

pub fn mkdir(io: std.Io, input: api.mkdir.Input) !void {
    try path.validate(input.path);

    if (input.recursive) {
        try std.Io.Dir.cwd().createDirPath(io, input.path);
    } else try std.Io.Dir.cwd().createDir(io, input.path, .default_dir);
}

pub fn readdir(allocator: Allocator, io: std.Io, input: []const u8) ![]const []const u8 {
    try path.validate(input);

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

pub fn readdirMetadata(allocator: Allocator, io: std.Io, input: []const u8) ![]const api.DirectoryEntry {
    try path.validateBytes(input);

    if (comptime builtin.os.tag.isDarwin()) {
        if (listMetadata(allocator, io, input, true)) |entries| return entries else |err| switch (err) {
            error.BulkDirectoryUnavailable => {},
            else => |failure| return failure,
        }
    }

    return listMetadata(allocator, io, input, false);
}

pub const readdirMetadataBytes = readdirMetadata;

pub fn mkdtemp(allocator: Allocator, io: std.Io, prefix: []const u8) ![]const u8 {
    try path.validate(prefix);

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

fn listMetadata(allocator: Allocator, io: std.Io, input: []const u8, comptime bulk: bool) ![]const api.DirectoryEntry {
    const directory = try std.Io.Dir.cwd().openDir(io, input, .{ .iterate = true });

    defer directory.close(io);

    var entries: std.ArrayList(api.DirectoryEntry) = .empty;

    errdefer {
        for (entries.items) |entry| {
            if (entry.mtime_ns) |modified| abi_helper.free(api.TimestampNs, allocator, modified);

            if (comptime @hasField(abi_helper.Value(api.DirectoryEntry), "ctime_ns")) {
                if (entry.ctime_ns) |changed| abi_helper.free(api.TimestampNs, allocator, changed);
            }

            allocator.free(entry.name);
            abi_helper.free(api.DirectoryEntry, allocator, entry);
        }

        entries.deinit(allocator);
    }

    if (bulk) {
        var iterator: darwin.Iterator = .{ .directory = directory };

        while (try iterator.next()) |entry| {
            if (std.mem.eql(u8, entry.name, ".") or std.mem.eql(u8, entry.name, "..")) continue;
            if (!fast.isValidUtf8(entry.name)) return error.InvalidPath;

            const info: EntryStat = if (entry.stat) |stat| .{
                .inode = stat.inode,
                .size = stat.size,
                .mtime = stat.mtime,
                .ctime = stat.ctime,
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

const EntryStat = struct {
    inode: ?u64,
    size: ?u64 = null,
    mtime: ?i96 = null,
    ctime: ?i96 = null,
};

fn entryStat(io: std.Io, directory: std.Io.Dir, name: []const u8, inode: u64) !EntryStat {
    const stat = directory.statFile(io, name, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return .{ .inode = if (inode != 0) inode else null },
        else => |failure| return failure,
    };

    return .{
        .inode = stat.inode,
        .size = stat.size,
        .mtime = stat.mtime.nanoseconds,
        .ctime = stat.ctime.nanoseconds,
    };
}

fn appendMetadata(allocator: Allocator, entries: *std.ArrayList(api.DirectoryEntry), name: []const u8, kind: std.Io.File.Kind, info: EntryStat) !void {
    try entries.ensureUnusedCapacity(allocator, 1);

    const owned_name = try allocator.dupe(u8, name);

    errdefer allocator.free(owned_name);

    const modified = if (info.mtime) |ns| try timestamp(allocator, ns) else null;

    errdefer if (modified) |time| abi_helper.free(api.TimestampNs, allocator, time);

    var item: abi_helper.Value(api.DirectoryEntry) = undefined;
    item.name = owned_name;
    item.kind = metadata.kind(kind);
    item.inode = info.inode;
    item.size = info.size;
    item.mtime_ns = modified;

    // A previously built generator may still emit the ABI without change time.
    const changed = if (comptime @hasField(abi_helper.Value(api.DirectoryEntry), "ctime_ns"))
        if (info.ctime) |ns| try timestamp(allocator, ns) else null
    else
        null;

    errdefer if (comptime @hasField(abi_helper.Value(api.DirectoryEntry), "ctime_ns")) {
        if (changed) |time| abi_helper.free(api.TimestampNs, allocator, time);
    };

    if (comptime @hasField(abi_helper.Value(api.DirectoryEntry), "ctime_ns")) {
        item.ctime_ns = changed;
    }

    const value = try abi_helper.box(api.DirectoryEntry, allocator, item);

    entries.appendAssumeCapacity(value);
}

fn timestamp(allocator: Allocator, nanoseconds: i96) !api.TimestampNs {
    return abi_helper.box(api.TimestampNs, allocator, .{
        .high = @intCast(nanoseconds >> 64),
        .low = @truncate(@as(u96, @bitCast(nanoseconds))),
    });
}

pub fn rmdir(io: std.Io, input: []const u8) !void {
    try path.validate(input);
    try std.Io.Dir.cwd().deleteDir(io, input);
}
