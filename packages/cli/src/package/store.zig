const std = @import("std");
const builtin = @import("builtin");
const pkgs = @import("pkgs");
const abi = @import("cli_abi").layouts;
pub const constants = @import("cli_source").cli_constants.@"zx.constants";
pub const resolveNative = @import("zx").native_lookup.Resolver(&.{@This()}).resolve;
const prepare_cache = @import("cli_source").materialize_package_archive;
const Staged = abi.@"zig:package_cache_host".Staged;
const RenameStatus = abi.@"zig:package_extract_host".RenameStatus;
const ExtractRule = @import("cli_source").extract_staged_archive;
const ArchiveInput = @FieldType(ExtractRule.Input, "archive");
const Unpacked = @FieldType(ArchiveInput, "payload");
const ArchiveTransfer = abi.@"zig:package_download_host".ArchiveTransfer;

pub fn prepare(io: std.Io, allocator: std.mem.Allocator, release: pkgs.Index.Release, source_base: []const u8, cache_root: []const u8, offline: bool) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const temporary = arena.allocator();
    var stores: @import("cli_source").@"materialize_package_archive.State" = .{ .arena = &arena };

    defer stores.deinit();

    try stores.initialize();

    defer if (stores.store_0.*.path.len != 0) {
        std.Io.Dir.cwd().deleteTree(io, stores.store_0.*.path) catch {};
    };

    var nonce: [16]u8 = undefined;

    io.random(&nonce);

    const result = try prepare_cache.executeIn(temporary, .{
        .offline = offline,
        .cache = cache_root,
        .expected = release.sha256,
        .source = release.archive,
        .base = source_base,
        .nonce = &nonce,
    }, &stores, io);

    return switch (result.status) {
        .Ready => allocator.dupe(u8, result.package.?),
        inline else => |reason| @field(anyerror, @tagName(reason)),
    };
}

pub fn fetchArchive(allocator: std.mem.Allocator, io: std.Io, source: []const u8) !ArchiveTransfer {
    const uri = try std.Uri.parse(source);
    var client: std.http.Client = .{ .io = io, .allocator = allocator };

    defer client.deinit();

    var request = try client.request(.GET, uri, .{
        .redirect_behavior = @fromBackingInt(constants.store_maximum_redirects),
        .headers = .{ .accept_encoding = .{ .override = "identity" } },
    });

    var accepted = false;

    defer {
        if (!accepted) {
            if (request.connection) |connection| connection.closing = true;
        }

        request.deinit();
    }

    try request.sendBodiless();

    var redirect_buffer: [8192]u8 = undefined;
    var response = try request.receiveHead(&redirect_buffer);

    const decision = try @import("cli_source").cli_exports.package_archive_body_limit(allocator, .{
        .ok = response.head.status == .ok,
        .identity = response.head.content_encoding == .identity,
        .length = response.head.content_length,
    });

    var transfer: ArchiveTransfer = .{ .unsupported_encoding = decision.unsupported_encoding, .archive_too_large = decision.archive_too_large, .body = null };

    if (decision.read) {
        var buffer: [65536]u8 = undefined;
        transfer.body = try response.reader(&buffer).allocRemaining(allocator, .limited(@intCast(decision.limit)));
        accepted = true;
    }

    return transfer;
}

pub fn renameStaging(io: std.Io, staging: []const u8, destination: []const u8) !RenameStatus {
    const moved: std.Io.Dir.RenamePreserveError!void = if (builtin.os.tag == .windows or builtin.os.tag == .linux)
        std.Io.Dir.cwd().renamePreserve(staging, .cwd(), destination, io)

    else
        std.Io.Dir.cwd().rename(staging, .cwd(), destination, io);

    moved catch |err| switch (err) {
        error.PathAlreadyExists => return .AlreadyExists,
        error.DirNotEmpty => return .DirectoryNotEmpty,
        else => return err,
    };

    return .Moved;
}

const WriteError = std.Io.Dir.CreateDirPathError || std.Io.File.OpenError || std.Io.File.Writer.Error;

pub fn writeExclusiveEntry(io: std.Io, handle: ?u64, path: []const u8, content: ?[]const u8, executable_entry: bool) WriteError!void {
    const directory: std.Io.Dir = if (handle) |value| .{ .handle = switch (@typeInfo(std.Io.Dir.Handle)) {
        .pointer => @ptrFromInt(@as(usize, @intCast(value))),
        .int => |number| if (number.signedness == .signed)
            @intCast(@as(i64, @bitCast(value)))
        else
            @intCast(value),
        else => unreachable,
    } } else .cwd();

    const bytes = content orelse return directory.createDirPath(io, path);

    const file = try directory.createFile(io, path, .{
        .exclusive = true,
        .permissions = if (executable_entry) .executable_file else .default_file,
    });

    errdefer if (handle == null) {
        directory.deleteFile(io, path) catch {};
    };

    defer file.close(io);

    try file.writeStreamingAll(io, bytes);
}

pub fn extractToStage(io: std.Io, staged: Staged) !void {
    const directory = try std.Io.Dir.cwd().openDir(io, staged.staging, .{ .follow_symlinks = false });

    defer directory.close(io);

    try directory.createDir(io, constants.store_package_directory, .default_dir);

    const package = try directory.openDir(io, constants.store_package_directory, .{});

    defer package.close(io);

    const backing = std.heap.smp_allocator;
    var temporary = std.heap.ArenaAllocator.init(backing);

    defer temporary.deinit();

    const unpacked = try decompress(backing, staged.bytes);

    defer backing.free(unpacked.bytes);

    var stores: @import("cli_source").@"extract_staged_archive.State" = .{ .arena = &temporary };

    defer stores.deinit();

    try stores.initialize();

    const archive_input = archiveInput(unpacked, package);
    const result = try ExtractRule.execute(&temporary, .{ .archive = archive_input, .staged = staged }, &stores, io);

    switch (result.status) {
        .Valid => {},
        .Next => unreachable,
        inline else => |reason| return @field(anyerror, @tagName(reason)),
    }
}

fn decompress(allocator: std.mem.Allocator, bytes: []const u8) !Unpacked {
    var input: std.Io.Reader = .fixed(bytes);
    const window = try allocator.alloc(u8, std.compress.flate.max_window_len);

    defer allocator.free(window);

    var decoder = std.compress.flate.Decompress.init(&input, .gzip, window);
    const unpacked = try decoder.reader.allocRemaining(allocator, .limited(constants.store_maximum_unpacked));
    const metadata = decoder.container_metadata.gzip;

    return .{
        .bytes = unpacked,
        .names = unpacked,
        .actual_crc = std.hash.Crc32.hash(unpacked),
        .expected_crc = metadata.crc,
        .expected_size = metadata.count,
        .consumed = input.seek,
        .compressed_size = bytes.len,
    };
}

fn archiveInput(unpacked: Unpacked, directory: std.Io.Dir) ArchiveInput {
    return .{
        .directory = switch (@typeInfo(std.Io.Dir.Handle)) {
            .pointer => @intFromPtr(directory.handle),
            .int => |number| if (number.signedness == .signed)
                @bitCast(@as(i64, @intCast(directory.handle)))
            else
                @intCast(directory.handle),
            else => unreachable,
        },
        .maximum_name = std.fs.max_path_bytes,
        .payload = unpacked,
    };
}

pub const archive = struct {
    pub const File = struct {
        path: []const u8,
        sha256: []const u8,
        executable: bool,
    };
    pub const Result = struct {
        arena: std.heap.ArenaAllocator,
        files: []const File,
        pub fn deinit(self: *Result) void {
            self.arena.deinit();

            self.* = undefined;
        }
    };
    pub fn extract(io: std.Io, allocator: std.mem.Allocator, source: []const u8, expected: [32]u8, directory: std.Io.Dir) !Result {
        if (source.len > constants.store_maximum_archive) return error.PackageArchiveTooLarge;

        var actual: [32]u8 = undefined;

        std.crypto.hash.sha2.Sha256.hash(source, &actual, .{});

        if (!std.mem.eql(u8, &actual, &expected)) return error.PackageArchiveChecksumMismatch;

        const unpacked = try decompress(allocator, source);

        defer allocator.free(unpacked.bytes);

        var store_arena = std.heap.ArenaAllocator.init(allocator);

        defer store_arena.deinit();

        const UnpackReceipt = @import("cli_source").unpack_receipt;
        var stores: @import("cli_source").@"unpack_receipt.State" = .{ .arena = &store_arena };

        defer stores.deinit();

        try stores.initialize();

        const archive_input = archiveInput(unpacked, directory);
        const digest_hex = std.fmt.bytesToHex(expected, .lower);

        const result = try UnpackReceipt.execute(&store_arena, .{
            .directory = archive_input.directory,
            .maximum_name = archive_input.maximum_name,
            .payload = archive_input.payload,
            .digest = &digest_hex,
        }, &stores, io);

        switch (result.status) {
            .Valid => {},
            .Next => unreachable,
            inline else => |reason| return @field(anyerror, @tagName(reason)),
        }

        var arena = std.heap.ArenaAllocator.init(allocator);

        errdefer arena.deinit();

        const Parsed = struct { files: []const File };

        const parsed = try std.json.parseFromSliceLeaky(Parsed, arena.allocator(), result.body, .{
            .ignore_unknown_fields = true,
            .allocate = .alloc_always,
            .max_value_len = result.body.len,
        });

        return .{ .arena = arena, .files = parsed.files };
    }
};
