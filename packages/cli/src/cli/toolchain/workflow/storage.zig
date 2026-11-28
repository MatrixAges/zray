const std = @import("std");
const extract = @import("../extract.zig");
const abi = @import("cli_abi").native.@"zig:toolchain_host";
const rules = @import("cli_source");
const locked = rules.toolchain_locked_cache;
const Lease = std.meta.Child(@FieldType(locked.zx_pending, "store_0"));
const columns = @import("zx").columns;

const StoreHost = struct {
    store_0: *Lease,
    pub fn commit(self: *StoreHost, pending: anytype) error{}!void {
        if (pending.store_0) |next| self.store_0.* = next;
    }
};

pub fn withLockedCache(allocator: std.mem.Allocator, io: std.Io, input: abi.CacheInput) anyerror!abi.Status {
    const cwd: std.Io.Dir = .cwd();

    try cwd.createDirPath(io, input.paths.parent);

    const lock = try cwd.createFile(io, input.paths.lock, .{ .truncate = false });

    defer lock.close(io);

    try lock.lock(io, .exclusive);

    var lease: Lease = &.{ .path = "" };
    var host: StoreHost = .{ .store_0 = &lease };

    defer if (lease.path.len != 0) {
        cwd.deleteTree(io, lease.path) catch {};
    };

    const status = try locked.executeIn(allocator, columns.pointer(locked.Input, input), &host, io);

    if (status == .Ready) lease = &.{ .path = "" };

    return status;
}

pub fn openCache(io: std.Io, path: []const u8) !bool {
    const directory = std.Io.Dir.cwd().openDir(io, path, .{}) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };

    directory.close(io);

    return true;
}

pub fn regularFile(io: std.Io, directory: []const u8, path: []const u8) !bool {
    const dir = std.Io.Dir.cwd().openDir(io, directory, .{}) catch return error.IncompleteToolchainCache;

    defer dir.close(io);

    const file = dir.openFile(io, path, .{}) catch return error.IncompleteToolchainCache;

    defer file.close(io);

    const info = try file.stat(io);

    return info.kind == .file and info.size != 0;
}

pub fn createStaging(io: std.Io, path: []const u8) !void {
    const cwd: std.Io.Dir = .cwd();

    try cwd.deleteTree(io, path);
    try cwd.createDirPath(io, path);
}

pub fn withZigArchive(allocator: std.mem.Allocator, io: std.Io, path: []const u8, expected: []const u8, zip: bool) anyerror!abi.Status {
    var scratch = std.heap.ArenaAllocator.init(allocator);

    defer scratch.deinit();

    const temporary = scratch.allocator();
    const archive = try extract.zigArchive(io, temporary);

    return rules.toolchain_unpack_zig.executeIn(temporary, &.{
        .directory = path,
        .archive = archive,
        .expected = expected,
        .zip = zip,
    }, io);
}

pub fn extractZip(io: std.Io, path: []const u8, archive: []const u8) !void {
    const directory = try std.Io.Dir.cwd().openDir(io, path, .{});

    defer directory.close(io);

    try extract.zip(io, directory, archive);
}

pub fn extractTar(allocator: std.mem.Allocator, io: std.Io, path: []const u8, archive: []const u8) !void {
    const directory = try std.Io.Dir.cwd().openDir(io, path, .{});

    defer directory.close(io);

    try extract.tar(io, allocator, directory, archive);
}

pub fn extractStandard(allocator: std.mem.Allocator, io: std.Io, path: []const u8) anyerror!void {
    const directory = try std.Io.Dir.cwd().openDir(io, path, .{});

    defer directory.close(io);

    try extract.resources(io, allocator, directory);
}
