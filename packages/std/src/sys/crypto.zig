const std = @import("std");
const Sha256 = @import("sha256_backend").Sha256;
const fs_path = @import("../fs/path.zig");
const Allocator = std.mem.Allocator;
const Blake3 = std.crypto.hash.Blake3;
const file_buffer_size = 64 * 1024;

pub const Blake3FileError = error{
    AccessDenied,
    BadPathName,
    Canceled,
    FileNotFound,
    InputOutput,
    InvalidPath,
    InvalidUtf8,
    IsDir,
    NameTooLong,
    NotDir,
    OutOfMemory,
    PermissionDenied,
    SystemResources,
    Unexpected,
};

fn mapFileError(err: anyerror) Blake3FileError {
    return switch (err) {
        error.AccessDenied => error.AccessDenied,
        error.BadPathName => error.BadPathName,
        error.Canceled => error.Canceled,
        error.FileNotFound => error.FileNotFound,
        error.InputOutput, error.ReadFailed, error.FileSystem, error.HardwareFailure => error.InputOutput,
        error.InvalidPath => error.InvalidPath,
        error.InvalidUtf8 => error.InvalidUtf8,
        error.IsDir => error.IsDir,
        error.NameTooLong => error.NameTooLong,
        error.NotDir => error.NotDir,
        error.OutOfMemory => error.OutOfMemory,
        error.PermissionDenied => error.PermissionDenied,
        error.SystemResources, error.ProcessFdQuotaExceeded, error.SystemFdQuotaExceeded, error.NoDevice => error.SystemResources,
        else => error.Unexpected,
    };
}

pub fn randomBytes(allocator: Allocator, io: std.Io, length: u64) Allocator.Error![]const u8 {
    const size = std.math.cast(usize, length) orelse return error.OutOfMemory;
    const output = try allocator.alloc(u8, size);

    errdefer allocator.free(output);
    io.random(output);

    return output;
}

pub fn blake3(allocator: Allocator, data: []const u8) Allocator.Error![]const u8 {
    const output = try allocator.create([Blake3.digest_length]u8);

    Blake3.hash(data, output, .{});

    return output;
}

pub fn blake3File(allocator: Allocator, io: std.Io, path: []const u8) Blake3FileError![]const u8 {
    fs_path.validate(path) catch |err| return mapFileError(err);

    const file = std.Io.Dir.cwd().openFile(io, path, .{ .allow_directory = false }) catch |err| return mapFileError(err);

    defer file.close(io);

    const buffer = allocator.alloc(u8, file_buffer_size) catch return error.OutOfMemory;

    defer allocator.free(buffer);

    var hasher = Blake3.init(.{});
    var offset: u64 = 0;

    while (true) {
        const read_len = file.readPositionalAll(io, buffer, offset) catch |err| return mapFileError(err);

        if (read_len == 0) break;

        hasher.update(buffer[0..read_len]);

        offset += read_len;

        if (read_len < buffer.len) break;
    }

    const output = allocator.create([Blake3.digest_length]u8) catch return error.OutOfMemory;

    hasher.final(output);

    return output;
}

pub fn sha256(allocator: Allocator, data: []const u8) Allocator.Error![]const u8 {
    const output = try allocator.create([Sha256.digest_length]u8);

    Sha256.hash(data, output, .{});

    return output;
}
