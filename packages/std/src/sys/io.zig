const std = @import("std");
const fs_path = @import("../fs/path.zig");
const fs_files = @import("../fs/files.zig");
const fs_dirs = @import("../fs/directories.zig");
const fs_paths = @import("../fs/paths.zig");
const time = @import("../time.zig");
const stdio = @import("../process_stdio.zig");
const Allocator = std.mem.Allocator;

pub const IoError = error{
    AccessDenied,
    BadPathName,
    Canceled,
    FileNotFound,
    FileTooBig,
    InputOutput,
    InvalidPath,
    InvalidUtf8,
    IsDir,
    NameTooLong,
    NotDir,
    OutOfMemory,
    PermissionDenied,
    StreamTooLong,
    SystemResources,
    Timeout,
    Unexpected,
};

pub const WriteError = error{
    AccessDenied,
    BadPathName,
    Canceled,
    FileNotFound,
    FileTooBig,
    InputOutput,
    InvalidPath,
    InvalidUtf8,
    IsDir,
    NameTooLong,
    NotDir,
    PermissionDenied,
    SystemResources,
    Timeout,
    Unexpected,
};

pub const PathOpError = error{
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
    PermissionDenied,
    SystemResources,
    Timeout,
    Unexpected,
};

pub const DirListError = error{
    AccessDenied,
    BadPathName,
    Canceled,
    FileNotFound,
    InputOutput,
    InvalidPath,
    InvalidUtf8,
    NameTooLong,
    NotDir,
    OutOfMemory,
    PermissionDenied,
    SystemResources,
    Timeout,
    Unexpected,
};

pub const ChmodError = error{
    AccessDenied,
    BadPathName,
    Canceled,
    FileNotFound,
    InputOutput,
    InvalidPath,
    InvalidUtf8,
    NameTooLong,
    NotDir,
    PermissionDenied,
    SystemResources,
    Timeout,
    Unexpected,
};

pub const StdioReadError = error{
    Canceled,
    InputOutput,
    OutOfMemory,
    StreamTooLong,
    Timeout,
    Unexpected,
};

pub const StdioWriteError = error{
    Canceled,
    InputOutput,
    Timeout,
    Unexpected,
};

pub const ExistsError = error{
    AccessDenied,
    BadPathName,
    Canceled,
    InputOutput,
    InvalidPath,
    InvalidUtf8,
    NameTooLong,
    NotDir,
    PermissionDenied,
    SystemResources,
    Timeout,
    Unexpected,
};

fn mapError(err: anyerror) IoError {
    return switch (err) {
        error.AccessDenied => error.AccessDenied,
        error.BadPathName => error.BadPathName,
        error.Canceled => error.Canceled,
        error.FileNotFound => error.FileNotFound,
        error.FileTooBig => error.FileTooBig,
        error.InputOutput, error.ReadFailed, error.WriteFailed, error.BrokenPipe, error.FileSystem, error.HardwareFailure => error.InputOutput,
        error.InvalidPath => error.InvalidPath,
        error.InvalidUtf8 => error.InvalidUtf8,
        error.IsDir => error.IsDir,
        error.NameTooLong => error.NameTooLong,
        error.NotDir => error.NotDir,
        error.OutOfMemory => error.OutOfMemory,
        error.PermissionDenied, error.ReadOnlyFileSystem => error.PermissionDenied,
        error.StreamTooLong => error.StreamTooLong,
        error.SystemResources, error.ProcessFdQuotaExceeded, error.SystemFdQuotaExceeded, error.NoSpaceLeft, error.DiskQuota, error.NoDevice => error.SystemResources,
        error.Timeout => error.Timeout,
        else => error.Unexpected,
    };
}

fn narrowError(comptime E: type, err: anyerror) E {
    const mapped = mapError(err);

    inline for (@typeInfo(E).error_set.error_names.?) |name| {
        if (mapped == @field(E, name)) return @field(E, name);
    }

    return error.Unexpected;
}

fn mapExistsError(err: anyerror) ExistsError {
    return switch (mapError(err)) {
        error.AccessDenied => error.AccessDenied,
        error.BadPathName => error.BadPathName,
        error.Canceled => error.Canceled,
        error.InputOutput => error.InputOutput,
        error.InvalidPath => error.InvalidPath,
        error.InvalidUtf8 => error.InvalidUtf8,
        error.NameTooLong => error.NameTooLong,
        error.NotDir => error.NotDir,
        error.PermissionDenied => error.PermissionDenied,
        error.SystemResources => error.SystemResources,
        error.Timeout => error.Timeout,
        else => error.Unexpected,
    };
}

fn mapStdioReadError(err: anyerror) StdioReadError {
    return switch (mapError(err)) {
        error.Canceled => error.Canceled,
        error.InputOutput => error.InputOutput,
        error.OutOfMemory => error.OutOfMemory,
        error.StreamTooLong => error.StreamTooLong,
        error.Timeout => error.Timeout,
        else => error.Unexpected,
    };
}

fn mapStdioWriteError(err: anyerror) StdioWriteError {
    return switch (mapError(err)) {
        error.Canceled => error.Canceled,
        error.InputOutput => error.InputOutput,
        error.Timeout => error.Timeout,
        else => error.Unexpected,
    };
}

pub fn readFile(allocator: Allocator, io: std.Io, input: anytype) IoError![]const u8 {
    fs_path.validate(input.path) catch |err| return mapError(err);

    return std.Io.Dir.cwd().readFileAlloc(io, input.path, allocator, .limited64(input.max_bytes)) catch |err| return mapError(err);
}

pub fn writeFile(io: std.Io, input: anytype) WriteError!void {
    fs_path.validate(input.path) catch |err| return narrowError(WriteError, err);
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = input.path, .data = input.data }) catch |err| return narrowError(WriteError, err);
}

pub fn writeFileAtomic(io: std.Io, input: anytype) WriteError!void {
    fs_files.writeFileAtomic(io, input) catch |err| return narrowError(WriteError, err);
}

pub fn mkdir(io: std.Io, input: anytype) PathOpError!void {
    fs_path.validate(input.path) catch |err| return narrowError(PathOpError, err);

    if (input.recursive) {
        std.Io.Dir.cwd().createDirPath(io, input.path) catch |err| return narrowError(PathOpError, err);
    } else {
        std.Io.Dir.cwd().createDir(io, input.path, .default_dir) catch |err| return narrowError(PathOpError, err);
    }
}

pub fn readdir(allocator: Allocator, io: std.Io, path: []const u8) DirListError![]const []const u8 {
    return fs_dirs.readdir(allocator, io, path) catch |err| return narrowError(DirListError, err);
}

pub fn remove(io: std.Io, input: anytype) PathOpError!void {
    fs_path.validate(input.path) catch |err| return narrowError(PathOpError, err);

    if (input.recursive) {
        std.Io.Dir.cwd().deleteTree(io, input.path) catch |err| return narrowError(PathOpError, err);

        return;
    }

    std.Io.Dir.cwd().deleteFile(io, input.path) catch |err| switch (err) {
        error.IsDir => std.Io.Dir.cwd().deleteDir(io, input.path) catch |dir_err| return narrowError(PathOpError, dir_err),
        else => return narrowError(PathOpError, err),
    };
}

pub fn rename(io: std.Io, input: anytype) PathOpError!void {
    fs_paths.rename(io, input) catch |err| return narrowError(PathOpError, err);
}

pub fn exists(io: std.Io, path: []const u8) ExistsError!bool {
    fs_path.validate(path) catch |err| return mapExistsError(err);

    _ = std.Io.Dir.cwd().statFile(io, path, .{ .follow_symlinks = true }) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return mapExistsError(err),
    };

    return true;
}

pub fn realpath(allocator: Allocator, io: std.Io, path: []const u8) DirListError![]const u8 {
    return fs_paths.realpath(allocator, io, path) catch |err| return narrowError(DirListError, err);
}

pub fn chmod(io: std.Io, input: anytype) ChmodError!void {
    fs_files.chmod(io, input) catch |err| return narrowError(ChmodError, err);
}

pub const monotonicNs = time.monotonicNs;
pub const nowUnixNs = time.nowUnixNs;
pub const sleepMs = time.sleepMs;

pub fn readStdin(allocator: Allocator, io: std.Io, max_bytes: u64) StdioReadError![]const u8 {
    return stdio.readStdin(allocator, io, max_bytes) catch |err| return mapStdioReadError(err);
}

pub fn writeStdout(io: std.Io, data: []const u8) StdioWriteError!void {
    stdio.writeStdout(io, data) catch |err| return mapStdioWriteError(err);
}

pub fn writeStderr(io: std.Io, data: []const u8) StdioWriteError!void {
    stdio.writeStderr(io, data) catch |err| return mapStdioWriteError(err);
}
