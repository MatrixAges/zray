const std = @import("std");
const builtin = @import("builtin");
const bundle = @import("bundle");
const source = @import("cli_source");
const archive = @import("zig_archive");
const abi = @import("cli_abi").native.@"zig:toolchain_host";
const locked = source.toolchain_locked_cache;
const Lease = std.meta.Child(@FieldType(locked.zx_pending, "store_0"));
const columns = @import("zx").columns;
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

    var request: std.meta.Child(Entry.Input) = .{
        .cache_config = &config,
        .override = zig,
        .windows = windows,
        .expected_marker = if (zig != null) bundle.resources_digest else bundle.digest,
        .zip = bundle.zig_format == .zip,
        .zig_source_directory = bundle.zig_directory,
        .standard_archive = bundle.archive,
        .standard_digest = bundle.resources_digest,
        .zig_digest = bundle.zig_digest,
        .zig_archive = if (archive.embedded) bundle.zig_archive else null,
        .zig_archive_base = archive.base,
        .zig_archive_path = archive.path,
        .completed = null,
        .library_suffixes = &.{
            .official = constants.official_lib,
            .system = constants.system_lib,
            .sibling = constants.sibling_lib,
        },
    };

    var outcome = try Entry.executeIn(scratch.allocator(), &request, io);

    if (outcome.cache) |cache| {
        const completed = try withLockedCache(scratch.allocator(), io, cache);

        request.completed = &.{ .status = completed, .root = cache.paths.root, .executable = outcome.executable };
        outcome = try Entry.executeIn(scratch.allocator(), &request, io);
    }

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
        .ZxcZigRequired => return error.ZxcZigRequired,
    }

    return .{
        .root = try allocator.dupe(u8, outcome.root.?),
        .executable = if (zig != null)
            try allocator.dupeSentinel(u8, outcome.executable.?, 0)
        else
            try allocator.dupe(u8, outcome.executable.?),
        .library = try allocator.dupe(u8, outcome.library.?),
        .standard = try allocator.dupe(u8, outcome.standard.?),
    };
}

const StoreHost = struct {
    store_0: *Lease,
    pub fn commit(self: *StoreHost, pending: anytype) error{}!void {
        if (pending.store_0) |next| self.store_0.* = next;
    }
};

fn withLockedCache(allocator: std.mem.Allocator, io: std.Io, input: abi.CacheInput) anyerror!abi.Status {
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

    const Locked = std.meta.Child(locked.Input);

    var request: Locked = .{
        .phase = .Start,
        .cache = columns.pointer(@FieldType(Locked, "cache"), input),
        .opened = false,
        .status = .Ready,
        .archive = null,
        .probes = &.{},
        .probe_index = 0,
        .readable = false,
    };

    while (true) {
        const step = try locked.executeIn(allocator, &request, &host, io);

        request = step.*;

        switch (request.phase) {
            .OpenRoot => request.opened = try openCache(io, input.paths.root),
            .ClearStaging => try cwd.deleteTree(io, input.paths.staging),
            .ZigArchive, .StandardArchive => try extractArchive(allocator, io, request.archive.?),
            .OpenStaging => request.opened = try openCache(io, input.paths.staging),
            .ProbeRoot, .ProbeStaging => {
                const directory = if (request.phase == .ProbeRoot) input.paths.root else input.paths.staging;

                request.readable = try regularFile(io, directory, request.probes[@intCast(request.probe_index)]);
            },
            .Done => {
                if (request.status == .Ready) lease = &.{ .path = "" };

                return request.status;
            },
            .Start => unreachable,
        }
    }
}

fn openCache(io: std.Io, path: []const u8) !bool {
    const directory = std.Io.Dir.cwd().openDir(io, path, .{}) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };

    directory.close(io);

    return true;
}

fn regularFile(io: std.Io, directory: []const u8, path: []const u8) !bool {
    const dir = std.Io.Dir.cwd().openDir(io, directory, .{}) catch return error.IncompleteToolchainCache;

    defer dir.close(io);

    const file = dir.openFile(io, path, .{}) catch return error.IncompleteToolchainCache;

    defer file.close(io);

    const info = try file.stat(io);

    return info.kind == .file and info.size != 0;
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

fn extractArchive(allocator: std.mem.Allocator, io: std.Io, item: anytype) !void {
    const directory = try std.Io.Dir.cwd().openDir(io, item.directory, .{});

    defer directory.close(io);

    switch (item.format) {
        .Zip => try zip(io, directory, item.bytes),
        .Xz => try xz(io, allocator, directory, item.bytes),
        .Gzip => try gzip(io, allocator, directory, item.bytes),
    }
}

fn zip(io: std.Io, directory: std.Io.Dir, bytes: []const u8) !void {
    {
        const file = try directory.createFile(io, "zig.zip", .{});

        defer file.close(io);

        try file.writeStreamingAll(io, bytes);
    }

    {
        const file = try directory.openFile(io, "zig.zip", .{});

        defer file.close(io);

        var buffer: [65536]u8 = undefined;
        var reader = file.reader(io, &buffer);

        try std.zip.extract(directory, &reader, .{});
    }

    try directory.deleteFile(io, "zig.zip");
}

fn xz(io: std.Io, allocator: std.mem.Allocator, directory: std.Io.Dir, bytes: []const u8) !void {
    var input: std.Io.Reader = .fixed(bytes);
    var decompressed = try std.compress.xz.Decompress.init(&input, allocator, &.{});

    defer decompressed.deinit();

    try std.tar.extract(io, directory, &decompressed.reader, .{});

    var remaining: [65536]u8 = undefined;

    while (try decompressed.reader.readSliceShort(&remaining) != 0) {}
}

fn gzip(io: std.Io, allocator: std.mem.Allocator, directory: std.Io.Dir, bytes: []const u8) !void {
    var input: std.Io.Reader = .fixed(bytes);
    const buffer = try allocator.alloc(u8, std.compress.flate.max_window_len);

    defer allocator.free(buffer);

    var decompressed = std.compress.flate.Decompress.init(&input, .gzip, buffer);

    try std.tar.extract(io, directory, &decompressed.reader, .{});

    _ = try decompressed.reader.discardRemaining();
}
