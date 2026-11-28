const std = @import("std");
const builtin = @import("builtin");
const store = @import("../../store.zig");
const archive = store.archive;
const receipt = store.receipt;
const transfer = @import("../download.zig");
const constants = store.constants;
const StagingDirectory = @import("cli_abi").layouts.@"zig:package_cache_host".StagingDirectory;

pub fn cached(allocator: std.mem.Allocator, io: std.Io, destination: []const u8, hex: []const u8) !bool {
    const directory = std.Io.Dir.cwd().openDir(io, destination, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };

    directory.close(io);

    try receipt.verify(io, allocator, destination, hex);

    return true;
}

pub fn readBlob(allocator: std.mem.Allocator, io: std.Io, path: []const u8) !?[]const u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(archive.maximum_archive + 1)) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
}

pub fn download(allocator: std.mem.Allocator, io: std.Io, source: []const u8, base: []const u8) ![]const u8 {
    const payload = try transfer.read(io, allocator, source, base);

    return payload.bytes;
}

pub fn createStaging(allocator: std.mem.Allocator, io: std.Io, root: []const u8) !*const StagingDirectory {
    const cwd: std.Io.Dir = .cwd();
    const staging = try allocator.create(StagingDirectory);
    var random: [16]u8 = undefined;

    std.Io.random(io, &random);

    const path = try std.fmt.allocPrint(allocator, "{s}/{s}/.prepare-{s}", .{ root, constants.content_directory, std.fmt.bytesToHex(random, .lower) });
    const content = try std.fs.path.join(allocator, &.{ root, constants.content_directory });

    staging.* = .{ .path = path };

    try cwd.createDirPath(io, content);
    try cwd.createDir(io, path, .default_dir);

    return staging;
}

pub fn unpack(allocator: std.mem.Allocator, io: std.Io, staging: []const u8, bytes: []const u8, hex: []const u8) ![]const u8 {
    const directory = try std.Io.Dir.cwd().openDir(io, staging, .{ .follow_symlinks = false });

    defer directory.close(io);

    try directory.createDir(io, constants.package_directory, .default_dir);

    const package = try directory.openDir(io, constants.package_directory, .{});

    defer package.close(io);

    var extracted = try archive.unpack(io, allocator, .{ .source = bytes }, package);

    defer extracted.deinit();

    return std.json.Stringify.valueAlloc(allocator, receipt.Receipt{ .archive_sha256 = hex, .files = extracted.files }, .{});
}

pub fn publishStaging(io: std.Io, staging: []const u8, destination: []const u8) !bool {
    const moved: std.Io.Dir.RenamePreserveError!void = if (builtin.os.tag == .windows or builtin.os.tag == .linux)
        std.Io.Dir.cwd().renamePreserve(staging, .cwd(), destination, io)

    else
        std.Io.Dir.cwd().rename(staging, .cwd(), destination, io);

    moved catch |err| switch (err) {
        error.PathAlreadyExists, error.DirNotEmpty => return false,
        else => return err,
    };

    return true;
}
