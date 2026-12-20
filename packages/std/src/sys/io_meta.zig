const std = @import("std");
const path_util = @import("path_util.zig");
const Allocator = std.mem.Allocator;

fn abi() type {
    return @import("zxc_abi").native.@"std:sys/io";
}

pub fn stat(allocator: Allocator, io: std.Io, input: []const u8) !abi().Stat {
    _ = allocator;

    try path_util.validate(input);

    return read(io, input, true);
}

pub fn statBytes(allocator: Allocator, io: std.Io, input: []const u8) !abi().Stat {
    _ = allocator;

    try path_util.validateBytes(input);

    return read(io, input, true);
}

pub fn lstat(allocator: Allocator, io: std.Io, input: []const u8) !abi().Stat {
    _ = allocator;

    try path_util.validate(input);

    return read(io, input, false);
}

fn read(io: std.Io, input: []const u8, follow: bool) !abi().Stat {
    const metadata = try std.Io.Dir.cwd().statFile(io, input, .{ .follow_symlinks = follow });

    return .{
        .kind = mapKind(metadata.kind),
        .size = metadata.size,
        .mtime_ms = try milliseconds(metadata.mtime),
        .ctime_ms = try milliseconds(metadata.ctime),
        .atime_ms = if (metadata.atime) |time| try milliseconds(time) else null,
    };
}

pub fn mapKind(value: std.Io.File.Kind) abi().Kind {
    return switch (value) {
        .file => .File,
        .directory => .Directory,
        .sym_link => .SymbolicLink,
        .block_device => .BlockDevice,
        .character_device => .CharacterDevice,
        .named_pipe => .Fifo,
        .unix_domain_socket => .Socket,
        else => .Unknown,
    };
}

fn milliseconds(time: std.Io.Timestamp) !i64 {
    return std.math.cast(i64, @divTrunc(time.nanoseconds, std.time.ns_per_ms)) orelse error.TimestampOutOfRange;
}

pub fn exists(io: std.Io, input: []const u8) !bool {
    try path_util.validate(input);

    _ = std.Io.Dir.cwd().statFile(io, input, .{ .follow_symlinks = true }) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => |failure| return failure,
    };

    return true;
}
