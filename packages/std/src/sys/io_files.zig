const builtin = @import("builtin");
const std = @import("std");
const path_util = @import("path_util.zig");
const Allocator = std.mem.Allocator;
pub const RegisterMappedFn = *const fn (Allocator, []const u8) bool;

pub fn readFile(allocator: Allocator, io: std.Io, input: anytype) ![]const u8 {
    try path_util.validate(input.path);

    const max_bytes: u64 = input.max_bytes;

    return std.Io.Dir.cwd().readFileAlloc(io, input.path, allocator, .limited64(max_bytes +| 1));
}

pub fn readFileBytes(allocator: Allocator, io: std.Io, input: anytype) ![]const u8 {
    try path_util.validateBytes(input.path);

    const max_bytes: u64 = input.max_bytes;

    return std.Io.Dir.cwd().readFileAlloc(io, input.path, allocator, .limited64(max_bytes +| 1));
}

pub fn mapFile(allocator: Allocator, io: std.Io, path: []const u8) ![]const u8 {
    try path_util.validate(path);

    return mapPath(allocator, io, path, null);
}

pub fn mapFileBytes(allocator: Allocator, io: std.Io, path: []const u8) ![]const u8 {
    try path_util.validateBytes(path);

    return mapPath(allocator, io, path, null);
}

pub fn mapFileWith(allocator: Allocator, io: std.Io, path: []const u8, register: RegisterMappedFn) ![]const u8 {
    try path_util.validate(path);

    return mapPath(allocator, io, path, register);
}

pub fn mapFileBytesWith(allocator: Allocator, io: std.Io, path: []const u8, register: RegisterMappedFn) ![]const u8 {
    try path_util.validateBytes(path);

    return mapPath(allocator, io, path, register);
}

fn mapPath(allocator: Allocator, io: std.Io, path: []const u8, register: ?RegisterMappedFn) ![]const u8 {
    const dir = std.Io.Dir.cwd();

    const can_map = comptime switch (builtin.os.tag) {
        .linux, .macos, .ios, .freebsd, .netbsd, .openbsd, .dragonfly, .illumos => true,
        else => false,
    };

    if (!can_map or register == null) return dir.readFileAlloc(io, path, allocator, .unlimited);

    const file = try dir.openFile(io, path, .{ .allow_directory = false });

    defer file.close(io);

    if (tryMap(allocator, io, file, register.?)) |mapped| return mapped;

    var reader = file.reader(io, &.{});

    return reader.interface.allocRemaining(allocator, .unlimited) catch |err|
        return switch (err) { error.ReadFailed => reader.err.?, else => |e| e };
}

fn tryMap(allocator: Allocator, io: std.Io, file: std.Io.File, reg: RegisterMappedFn) ?[]const u8 {
    if ((file.stat(io) catch return null).kind != .file) return null;

    const len = std.math.cast(usize, file.length(io) catch return null) orelse return null;

    if (len == 0) return null;

    const mapped = std.posix.mmap(null, len, .{ .READ = true }, .{ .TYPE = .PRIVATE }, file.handle, 0) catch return null;

    if (reg(allocator, mapped)) {
        std.posix.madvise(mapped.ptr, mapped.len, std.posix.MADV.SEQUENTIAL) catch {};

        return mapped;
    }

    std.posix.munmap(mapped);

    return null;
}

pub fn readFilePrefix(allocator: Allocator, io: std.Io, input: anytype) !?[]const u8 {
    try path_util.validate(input.path);

    const file = std.Io.Dir.cwd().openFile(io, input.path, .{ .allow_directory = false }) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => |failure| return failure,
    };

    defer file.close(io);

    const limit = std.math.cast(usize, input.max_bytes) orelse return error.FileTooBig;
    var reader = file.reader(io, &.{});
    const bytes = try allocator.alloc(u8, limit);

    errdefer allocator.free(bytes);

    const length = reader.interface.readSliceShort(bytes) catch return reader.err.?;

    return try allocator.realloc(bytes, length);
}

pub fn readFileOptional(allocator: Allocator, io: std.Io, path: []const u8) !?[]const u8 {
    try path_util.validate(path);

    return std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .unlimited) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => |failure| return failure,
    };
}

pub fn writeFile(io: std.Io, input: anytype) !void {
    try path_util.validate(input.path);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = input.path, .data = input.data });
}

pub fn writeFileBytes(io: std.Io, input: anytype) !void {
    try path_util.validateBytes(input.path);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = input.path, .data = input.data });
}

pub fn writeFileAtomic(io: std.Io, input: anytype) !void {
    try path_util.validateBytes(input.path);

    var file = try std.Io.Dir.cwd().createFileAtomic(io, input.path, .{ .make_path = input.make_path, .replace = true });

    defer file.deinit(io);

    try file.file.writeStreamingAll(io, input.data);
    try file.replace(io);
}

pub fn truncate(io: std.Io, input: anytype) !void {
    try path_util.validate(input.path);

    const file = try std.Io.Dir.cwd().openFile(io, input.path, .{ .mode = .write_only, .allow_directory = false });

    defer file.close(io);

    try file.setLength(io, input.length);
}

pub fn readRange(allocator: Allocator, io: std.Io, input: anytype) ![]const u8 {
    try path_util.validate(input.path);

    const file = try std.Io.Dir.cwd().openFile(io, input.path, .{ .allow_directory = false });

    defer file.close(io);

    const file_len = try file.length(io);

    if (input.length == 0 or input.offset >= file_len) return try allocator.alloc(u8, 0);

    const available = file_len - input.offset;
    const to_read = std.math.cast(usize, @min(input.length, available)) orelse return error.FileTooBig;
    const bytes = try allocator.alloc(u8, to_read);

    errdefer allocator.free(bytes);

    const actual = try file.readPositionalAll(io, bytes, input.offset);

    if (actual == bytes.len) return bytes;

    return try allocator.realloc(bytes, actual);
}

pub fn chmod(io: std.Io, input: anytype) !void {
    try path_util.validate(input.path);

    const permissions: std.Io.File.Permissions = if (comptime builtin.os.tag == .windows)
        std.Io.File.Permissions.default_file.setReadOnly((input.mode & 0o222) == 0)

    else if (comptime std.posix.mode_t != u0)
        std.Io.File.Permissions.fromMode(std.math.cast(std.posix.mode_t, input.mode) orelse return error.PermissionDenied)
    else
        return error.OperationUnsupported;

    try std.Io.Dir.cwd().setFilePermissions(io, input.path, permissions, .{});
}
