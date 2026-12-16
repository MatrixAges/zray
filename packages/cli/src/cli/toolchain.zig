const builtin = @import("builtin");
const std = @import("std");
const bundle = @import("bundle");
const source = @import("cli_source");
const archive = @import("zig_archive");
const abi = @import("cli_abi").native.@"zig:toolchain_host";
const layouts = @import("cli_abi").layouts.@"zig:toolchain_host";
const locked = source.toolchain_locked_cache;
const Lease = std.meta.Child(@FieldType(locked.zx_pending, "store_0"));
pub const resolveNative = @import("zx").native_lookup.Resolver(&.{@This()}).resolve;
pub const constants = source.cli_constants.@"zx.constants";
pub const Paths = struct { root: []const u8, executable: []const u8, library: []const u8, standard: []const u8 };

pub fn resolve(io: std.Io, allocator: std.mem.Allocator, environment: *const std.process.Environ.Map) !Paths {
    const zig = environment.get(constants.toolchain_zig_override);
    var scratch = std.heap.ArenaAllocator.init(allocator);

    defer scratch.deinit();

    const ResolveInput = std.meta.Child(@FieldType(source.toolchain_ops.Input, "resolve"));
    const Config = @FieldType(ResolveInput, "cache_config");
    const config = cacheInput(Config, environment);

    const request: ResolveInput = .{
        .cache_config = config,
        .override = zig,
        .bundle_digest = bundle.digest,
        .zip = bundle.zig_format == .zip,
        .zig_source_directory = bundle.zig_directory,
        .standard_archive = bundle.archive,
        .standard_digest = bundle.resources_digest,
        .zig_digest = bundle.zig_digest,
        .zig_archive = if (archive.embedded) bundle.zig_archive else null,
        .zig_archive_base = archive.base,
        .zig_archive_path = archive.path,
    };

    const temporary = scratch.allocator();

    const pending = (try source.toolchain_ops.executeIn(temporary, .{
        .op = .Resolve,
        .resolve = request,
        .installed = null,
        .finish_locked = null,
    }, io)).resolve.?;

    const cache = pending.cache orelse return statusError(pending.status);

    const installed = (try source.toolchain_ops.executeIn(temporary, .{
        .op = .Installed,
        .resolve = null,
        .installed = .{
            .status = try withLockedCache(temporary, io, cache),
            .root = cache.paths.root,
            .executable = pending.executable,
        },
        .finish_locked = null,
    }, io)).installed.?;

    const paths = installed.paths orelse return statusError(installed.status);

    return .{
        .root = try allocator.dupe(u8, paths.root),
        .executable = if (zig == null)
            try allocator.dupe(u8, paths.executable)
        else
            try allocator.dupeSentinel(u8, paths.executable, 0),
        .library = try allocator.dupe(u8, paths.library),
        .standard = try allocator.dupe(u8, paths.standard),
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

    const empty_lease_value: @import("zx").facade.DerefOne(Lease) = .{ .path = "" };
    const empty_lease: Lease = if (comptime @typeInfo(Lease) == .pointer) &empty_lease_value else empty_lease_value;
    var lease: Lease = empty_lease;
    var host: StoreHost = .{ .store_0 = &lease };

    defer if (lease.path.len != 0) {
        cwd.deleteTree(io, lease.path) catch {};
    };

    const request = try source.cli_exports.initial_toolchain_locked_cache(allocator, &input);
    // Commit the staging lease before archive work can fail.
    const first = try locked.executeIn(allocator, request, &host, io);

    const status = (try source.toolchain_ops.executeIn(allocator, .{
        .op = .FinishLocked,
        .resolve = null,
        .installed = null,
        .finish_locked = first,
    }, io)).finish_locked.?;

    if (status == .Ready) lease = empty_lease;

    return status;
}

pub fn clearToolchainStaging(io: std.Io, path: []const u8) std.Io.Dir.DeleteTreeError!void {
    try std.Io.Dir.cwd().deleteTree(io, path);
}

fn cacheInput(comptime Input: type, environment: *const std.process.Environ.Map) Input {
    return .{
        .configured = environment.get(constants.toolchain_cache_override),
        .xdg = environment.get(constants.toolchain_xdg_cache),
        .home = environment.get(constants.toolchain_user_home),
        .local_app_data = environment.get(constants.toolchain_windows_cache),
    };
}

pub fn root(allocator: std.mem.Allocator, environment: *const std.process.Environ.Map) ![]const u8 {
    const Input = std.meta.Child(@typeInfo(@TypeOf(source.cli_exports.cache_root)).@"fn".param_types[1].?);
    const outcome = try source.cli_exports.cache_root(allocator, &cacheInput(Input, environment));

    return outcome.path orelse return statusError(outcome.status);
}

fn statusError(status: abi.Status) anyerror {
    return switch (status) {
        .Ready => unreachable,
        inline else => |failure| @field(anyerror, @tagName(failure)),
    };
}

pub fn extractArchive(allocator: std.mem.Allocator, io: std.Io, request: ?layouts.ArchiveRequest) anyerror!void {
    _ = allocator;

    const item = request.?;
    const directory = try std.Io.Dir.cwd().openDir(io, item.directory, .{});

    defer directory.close(io);

    switch (item.format) {
        .Zip => try zip(io, directory, item.bytes),
        .Xz => try xz(io, std.heap.smp_allocator, directory, item.directory, item.bytes),
        .Gzip => try gzip(io, std.heap.smp_allocator, directory, item.bytes),
    }
}

fn zip(io: std.Io, directory: std.Io.Dir, bytes: []const u8) !void {
    {
        const file = try directory.createFile(io, "zig.zip", .{ .read = true });

        defer file.close(io);

        try file.writeStreamingAll(io, bytes);

        var buffer: [65536]u8 = undefined;
        var reader = file.reader(io, &buffer);

        try std.zip.extract(directory, &reader, .{});
    }

    try directory.deleteFile(io, "zig.zip");
}

fn xz(io: std.Io, allocator: std.mem.Allocator, directory: std.Io.Dir, directory_path: []const u8, bytes: []const u8) !void {
    if (bytes.len >= 4 and std.mem.startsWith(u8, bytes, "\x28\xb5\x2f\xfd")) {
        if (builtin.os.tag != .windows and extractZstdWithTar(io, directory_path, bytes)) return;

        return zstdExtract(io, allocator, directory, bytes);
    }

    if (builtin.os.tag != .windows and bytes.len >= 1024 * 1024 and std.mem.startsWith(u8, bytes, "\xfd7zXZ\x00")) {
        if (extractXzWithTar(io, directory_path, bytes)) return;
    }

    var input: std.Io.Reader = .fixed(bytes);
    var decompressed = try std.compress.xz.Decompress.init(&input, allocator, &.{});

    defer decompressed.deinit();

    try std.tar.extract(io, directory, &decompressed.reader, .{});

    var remaining: [65536]u8 = undefined;

    while (try decompressed.reader.readSliceShort(&remaining) != 0) {}
}

/// Extracts a `.tar.zst` archive stream using Zig's native `std.compress.zstd.Decompress`.
fn zstdExtract(io: std.Io, allocator: std.mem.Allocator, directory: std.Io.Dir, bytes: []const u8) !void {
    const buffer = try allocator.alloc(u8, 2 * std.compress.zstd.default_window_len);

    defer allocator.free(buffer);

    var input: std.Io.Reader = .fixed(bytes);
    var decompressed = std.compress.zstd.Decompress.init(&input, buffer, .{});

    try std.tar.extract(io, directory, &decompressed.reader, .{});

    _ = try decompressed.reader.discardRemaining();
}

fn extractZstdWithTar(io: std.Io, directory_path: []const u8, bytes: []const u8) bool {
    return extractWithTar(io, &.{ "tar", "--zstd", "-xf", "-", "-C", directory_path }, bytes) or
        extractWithTar(io, &.{ "/usr/bin/tar", "--zstd", "-xf", "-", "-C", directory_path }, bytes);
}

fn extractXzWithTar(io: std.Io, directory_path: []const u8, bytes: []const u8) bool {
    return extractWithTar(io, &.{ "tar", "-xJf", "-", "-C", directory_path }, bytes);
}

fn extractWithTar(io: std.Io, argv: []const []const u8, bytes: []const u8) bool {
    var child = std.process.spawn(io, .{
        .argv = argv,
        .stdin = .pipe,
        .stdout = .ignore,
        .stderr = .ignore,
    }) catch return false;

    defer child.kill(io);

    if (child.stdin) |stdin| {
        const write_result = stdin.writeStreamingAll(io, bytes);

        stdin.close(io);

        child.stdin = null;

        write_result catch return false;
    } else return false;

    const term = child.wait(io) catch return false;

    return term == .exited and term.exited == 0;
}

fn gzip(io: std.Io, allocator: std.mem.Allocator, directory: std.Io.Dir, bytes: []const u8) !void {
    var input: std.Io.Reader = .fixed(bytes);
    const buffer = try allocator.alloc(u8, std.compress.flate.max_window_len);

    defer allocator.free(buffer);

    var decompressed = std.compress.flate.Decompress.init(&input, .gzip, buffer);

    try std.tar.extract(io, directory, &decompressed.reader, .{});

    _ = try decompressed.reader.discardRemaining();
}
