const std = @import("std");
const bytes_backend = @import("bytes_backend");
const blake3_stream = @import("crypto_blake3.zig");
const Allocator = std.mem.Allocator;
const Blake3 = std.crypto.hash.Blake3;
const file_buffer_size = 64 * 1024;

pub const Blake3FileError = error{
    AccessDenied, BadPathName, Canceled, FileNotFound, InputOutput,
    InvalidPath, InvalidUtf8, IsDir, NameTooLong, NotDir,
    OutOfMemory, PermissionDenied, SystemResources, Unexpected,
};

pub const Blake3UpdateFileError = blake3_stream.Blake3UpdateFileError;
pub const SimdBlake3 = blake3_stream.SimdBlake3;
pub const blake3Hash32 = blake3_stream.hash32;
pub const blake3Init = blake3_stream.blake3Init;
pub const blake3Update = blake3_stream.blake3Update;
pub const blake3UpdateFile = blake3_stream.blake3UpdateFile;
pub const blake3FinalHex = blake3_stream.blake3FinalHex;

fn validatePath(path: []const u8) error{ InvalidPath, InvalidUtf8 }!void {
    if (std.mem.indexOfScalar(u8, path, 0) != null) return error.InvalidPath;
    if (!bytes_backend.isValidUtf8(path)) return error.InvalidUtf8;
}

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

    blake3_stream.hash32(data, output);

    return output;
}

pub fn blake3File(allocator: Allocator, io: std.Io, path: []const u8) Blake3FileError![]const u8 {
    validatePath(path) catch |err| return mapFileError(err);

    const file = std.Io.Dir.cwd().openFile(io, path, .{ .allow_directory = false }) catch |err| return mapFileError(err);

    defer file.close(io);

    const buffer = allocator.alloc(u8, file_buffer_size) catch return error.OutOfMemory;

    defer allocator.free(buffer);

    var hasher = blake3_stream.SimdBlake3.init();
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
