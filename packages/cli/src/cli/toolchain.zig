const std = @import("std");
const builtin = @import("builtin");
const bundle = @import("bundle");
const source = @import("cli_source");
const extract = @import("toolchain/extract.zig");
const abi = @import("cli_abi").native.@"zig:toolchain_host";
const locked = source.toolchain_locked_cache;
const Lease = std.meta.Child(@FieldType(locked.zx_pending, "store_0"));
const columns = @import("zx").columns;
pub const extractTar = extract.extractTar;
pub const extractZip = extract.extractZip;
pub const withZigArchive = extract.withZigArchive;
pub const constants = source.toolchain_constants.@"zx.constants";
pub const Paths = struct { root: []const u8, executable: []const u8, library: []const u8, standard: []const u8 };

pub fn resolve(io: std.Io, allocator: std.mem.Allocator, environment: *const std.process.Environ.Map) !Paths {
    const zig = environment.get(constants.zig_override);
    const windows = builtin.os.tag == .windows;
    var scratch = std.heap.ArenaAllocator.init(allocator);

    defer scratch.deinit();

    const Entry = source.resolve;
    const Config = std.meta.Child(@FieldType(std.meta.Child(Entry.Input), "cache_config"));
    const config = cacheInput(Config, environment);

    const outcome = try Entry.executeIn(scratch.allocator(), &.{
        .cache_config = &config,
        .override = zig,
        .windows = windows,
        .expected_marker = if (zig != null) bundle.resources_digest else bundle.digest,
        .zip = bundle.zig_format == .zip,
        .zig_source_directory = bundle.zig_directory,
        .standard_archive = bundle.archive,
        .standard_digest = bundle.resources_digest,
        .zig_digest = bundle.zig_digest,
        .library_suffixes = &.{
            .official = constants.official_lib,
            .system = constants.system_lib,
            .sibling = constants.sibling_lib,
        },
    }, io);

    switch (outcome.status) {
        .Ready => {},
        .IncompleteToolchainCache => return error.IncompleteToolchainCache,
        .ZxcZigNotFound => return error.ZxcZigNotFound,
        .ZxcZigLibraryNotFound => return error.ZxcZigLibraryNotFound,
        .CorruptBundledToolchain => return error.CorruptBundledToolchain,
        .InvalidZxcCacheDirectory => return error.InvalidZxcCacheDirectory,
        .MissingUserCacheDirectory => return error.MissingUserCacheDirectory,
        .InvalidUserCacheDirectory => return error.InvalidUserCacheDirectory,
        .OutOfMemory => return error.OutOfMemory,
    }

    const root_path = try allocator.dupe(u8, outcome.root.?);

    return .{
        .root = root_path,
        .executable = if (outcome.executable) |path|
            try allocator.dupeSentinel(u8, path, 0)
        else
            try std.fs.path.join(allocator, &.{ root_path, constants.zig_directory, if (windows) constants.windows_zig_executable else constants.zig_directory }),
        .library = if (outcome.library) |path|
            try allocator.dupe(u8, path)
        else
            try std.fs.path.join(allocator, &.{ root_path, constants.zig_directory, constants.official_lib }),
        .standard = try std.fs.path.join(allocator, &.{ root_path, constants.standard_directory }),
    };
}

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

pub fn clearStaging(io: std.Io, path: []const u8) !void {
    try std.Io.Dir.cwd().deleteTree(io, path);
}

fn cacheInput(comptime Input: type, environment: *const std.process.Environ.Map) Input {
    return .{
        .configured = environment.get(constants.cache_override),
        .xdg = environment.get(constants.xdg_cache),
        .home = environment.get(constants.user_home),
        .local_app_data = environment.get(constants.windows_cache),
    };
}

pub fn root(allocator: std.mem.Allocator, environment: *const std.process.Environ.Map) ![]const u8 {
    const rule = source.cache_root;
    const input = cacheInput(std.meta.Child(rule.Input), environment);
    const outcome = try rule.executeIn(allocator, &input);

    return switch (outcome.status) {
        .Ready => outcome.path.?,
        .InvalidZxcCacheDirectory => error.InvalidZxcCacheDirectory,
        .MissingUserCacheDirectory => error.MissingUserCacheDirectory,
        .InvalidUserCacheDirectory => error.InvalidUserCacheDirectory,
    };
}
