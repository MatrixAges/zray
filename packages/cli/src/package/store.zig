const std = @import("std");
const builtin = @import("builtin");
const pkgs = @import("pkgs");
const abi = @import("cli_abi").layouts;
pub const constants = @import("cli_source").store_constants.@"zx.constants";
pub const resolveNative = @import("zx").native_lookup.Resolver(&.{@This()}).resolve;
const prepare_cache = @import("cli_source").materialize_package_archive;
const Staged = *const abi.@"zig:package_cache_host".Staged;
const RenameStatus = abi.@"zig:package_extract_host".RenameStatus;
const ExtractRule = @import("cli_source").extract_staged_archive;
const ArchiveInput = std.meta.Child(@FieldType(std.meta.Child(ExtractRule.Input), "archive"));
const Unpacked = std.meta.Child(@FieldType(ArchiveInput, "payload"));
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

    const result = try prepare_cache.executeIn(temporary, &.{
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

pub fn fetchArchive(allocator: std.mem.Allocator, io: std.Io, source: []const u8) !*const ArchiveTransfer {
    const uri = try std.Uri.parse(source);
    var client: std.http.Client = .{ .io = io, .allocator = allocator };

    defer client.deinit();

    var request = try client.request(.GET, uri, .{
        .redirect_behavior = @fromBackingInt(constants.maximum_redirects),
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

    const decision = try @import("cli_source").package_archive_body_limit.executeIn(allocator, &.{
        .ok = response.head.status == .ok,
        .identity = response.head.content_encoding == .identity,
        .length = response.head.content_length,
    });

    const transfer = try allocator.create(ArchiveTransfer);

    transfer.* = .{ .unsupported_encoding = decision.unsupported_encoding, .archive_too_large = decision.archive_too_large, .body = null };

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

    try directory.createDir(io, constants.package_directory, .default_dir);

    const package = try directory.openDir(io, constants.package_directory, .{});

    defer package.close(io);

    const backing = std.heap.smp_allocator;
    var temporary = std.heap.ArenaAllocator.init(backing);

    defer temporary.deinit();

    const unpacked = try decompress(backing, staged.bytes);

    defer backing.free(unpacked.bytes);

    var stores: @import("cli_source").@"extract_staged_archive.State" = .{ .arena = &temporary };

    defer stores.deinit();

    try stores.initialize();

    const archive_input = archiveInput(&unpacked, package);
    const result = try ExtractRule.execute(&temporary, &.{ .archive = &archive_input, .staged = staged }, &stores, io);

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
    const unpacked = try decoder.reader.allocRemaining(allocator, .limited(constants.maximum_unpacked));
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

fn archiveInput(unpacked: *const Unpacked, directory: std.Io.Dir) ArchiveInput {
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
        if (source.len > constants.maximum_archive) return error.PackageArchiveTooLarge;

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

        const archive_input = archiveInput(&unpacked, directory);
        const digest_hex = std.fmt.bytesToHex(expected, .lower);

        const result = try UnpackReceipt.execute(&store_arena, &.{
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

const verified_stamp_temp = ".verified_sha256.tmp";
const verified_stamp_len = constants.digest_width + 1 + 64 + 1;

pub fn writeVerifiedStamp(io: std.Io, root: []const u8, expected: []const u8) !void {
    if (expected.len != constants.digest_width) return error.InvalidPackageReceipt;

    const directory = try std.Io.Dir.cwd().openDir(io, root, .{ .follow_symlinks = false });

    defer directory.close(io);

    var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);

    defer arena.deinit();

    const fingerprint = try computeTreeFingerprint(io, arena.allocator(), directory);
    const fingerprint_hex = std.fmt.bytesToHex(fingerprint, .lower);
    var payload: [verified_stamp_len]u8 = undefined;

    @memcpy(payload[0..constants.digest_width], expected);

    payload[constants.digest_width] = '\n';

    @memcpy(payload[constants.digest_width + 1 .. constants.digest_width + 1 + 64], &fingerprint_hex);

    payload[verified_stamp_len - 1] = '\n';
    const file = try directory.createFile(io, verified_stamp_temp, .{ .truncate = true });
    var closed = false;

    errdefer {
        if (!closed) file.close(io);

        directory.deleteFile(io, verified_stamp_temp) catch {};
    }

    try file.writeStreamingAll(io, &payload);

    const read_only: std.Io.File.Permissions = if (comptime builtin.os.tag == .windows)
        std.Io.File.Permissions.default_file.setReadOnly(true)

    else
        std.Io.File.Permissions.fromMode(0o444);

    try file.setPermissions(io, read_only);

    file.close(io);

    closed = true;

    try directory.rename(verified_stamp_temp, directory, constants.verified_stamp_file, io);
}

pub fn hasVerifiedStamp(io: std.Io, root: []const u8, expected: []const u8) bool {
    if (expected.len != constants.digest_width) return false;

    const directory = std.Io.Dir.cwd().openDir(io, root, .{ .follow_symlinks = false }) catch return false;

    defer directory.close(io);

    const stamp_stat = directory.statFile(io, constants.verified_stamp_file, .{ .follow_symlinks = false }) catch return false;

    if (stamp_stat.kind != .file or stamp_stat.size != verified_stamp_len) return false;

    var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);

    defer arena.deinit();

    const temporary = arena.allocator();
    const stamp = directory.readFileAlloc(io, constants.verified_stamp_file, temporary, .limited(verified_stamp_len)) catch return false;

    if (stamp.len != verified_stamp_len) return false;
    if (!std.mem.eql(u8, stamp[0..constants.digest_width], expected)) return false;
    if (stamp[constants.digest_width] != '\n' or stamp[verified_stamp_len - 1] != '\n') return false;

    const fingerprint = computeTreeFingerprint(io, temporary, directory) catch return false;
    const fingerprint_hex = std.fmt.bytesToHex(fingerprint, .lower);

    return std.mem.eql(u8, stamp[constants.digest_width + 1 .. constants.digest_width + 1 + 64], &fingerprint_hex);
}

fn lessThanPath(_: void, lhs: []const u8, rhs: []const u8) bool {
    return std.mem.order(u8, lhs, rhs) == .lt;
}

fn hashInt(hasher: *std.crypto.hash.Blake3, value: anytype) void {
    var bytes: [@sizeOf(@TypeOf(value))]u8 = undefined;

    std.mem.writeInt(@TypeOf(value), &bytes, value, .little);
    hasher.update(&bytes);
}

fn computeTreeFingerprint(io: std.Io, allocator: std.mem.Allocator, root_dir: std.Io.Dir) ![32]u8 {
    var hasher = std.crypto.hash.Blake3.init(.{});
    const receipt_stat = try root_dir.statFile(io, constants.receipt_file, .{ .follow_symlinks = false });

    if (receipt_stat.kind != .file) return error.InvalidPackageReceipt;

    const receipt_bytes = try root_dir.readFileAlloc(io, constants.receipt_file, allocator, .limited(constants.maximum_unpacked));

    hashInt(&hasher, @as(u64, receipt_bytes.len));
    hasher.update(receipt_bytes);

    const pkg_stat = try root_dir.statFile(io, constants.package_directory, .{ .follow_symlinks = false });

    if (pkg_stat.kind != .directory) return error.CorruptPackageStore;

    var pending: std.ArrayList([]const u8) = .empty;

    try pending.append(allocator, constants.package_directory);

    while (pending.items.len != 0) {
        const current_path = pending.pop().?;
        var current_dir = try root_dir.openDir(io, current_path, .{ .iterate = true, .follow_symlinks = false });

        defer current_dir.close(io);

        var names: std.ArrayList([]const u8) = .empty;
        var iterator = current_dir.iterate();

        while (try iterator.next(io)) |entry| {
            try names.append(allocator, try allocator.dupe(u8, entry.name));
        }

        std.mem.sort([]const u8, names.items, {}, lessThanPath);
        hasher.update("D");
        hashInt(&hasher, @as(u64, current_path.len));
        hasher.update(current_path);
        hashInt(&hasher, @as(u64, names.items.len));

        var index: usize = 0;

        while (index < names.items.len) : (index += 1) {
            const name = names.items[index];
            const stat = try current_dir.statFile(io, name, .{ .follow_symlinks = false });

            if (stat.kind == .sym_link) return error.CorruptPackageStore;

            const mode: u32 = if (comptime std.Io.File.Permissions.has_executable_bit)
                @intCast(stat.permissions.toMode())
            else
                0;

            hasher.update("E");
            hashInt(&hasher, @as(u64, name.len));
            hasher.update(name);
            hashInt(&hasher, @as(u8, @intFromEnum(stat.kind)));
            hashInt(&hasher, @as(u64, stat.size));
            hashInt(&hasher, @as(i128, stat.mtime.nanoseconds));
            hashInt(&hasher, @as(u64, @intCast(stat.inode)));
            hashInt(&hasher, mode);

            if (stat.kind == .directory) {
                const child_path = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ current_path, name });

                try pending.append(allocator, child_path);
            }
        }
    }

    var out: [32]u8 = undefined;

    hasher.final(&out);

    return out;
}
