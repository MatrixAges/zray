const std = @import("std");
const builtin = @import("builtin");
const pkgs = @import("pkgs");
const abi = @import("cli_abi").layouts;
pub const constants = @import("cli_source").store_constants.@"zx.constants";
pub const resolveNative = @import("zx").native_lookup.Resolver(&.{@This()}).resolve;
const prepare_cache = @import("cli_source").materialize_package_archive;
const archive_io = abi.@"zig:package_cache_host";
const Staged = *const archive_io.Staged;
const RenameStatus = abi.@"zig:package_extract_host".RenameStatus;
const ExtractRule = @import("cli_source").extract_staged_archive;
const ArchiveInput = std.meta.Child(@FieldType(std.meta.Child(ExtractRule.Input), "archive"));
const Unpacked = std.meta.Child(@FieldType(ArchiveInput, "payload"));
const ArchiveTransfer = abi.@"zig:package_download_host".ArchiveTransfer;

pub fn preparePackage(allocator: std.mem.Allocator, io: std.Io, request: *const archive_io.ArchiveRequest) error{OutOfMemory}!*const archive_io.ArchiveResult {
    const result = try allocator.create(archive_io.ArchiveResult);

    result.* = if (prepareArchive(io, allocator, request)) |directory|
        .{ .directory = directory, .error_name = null }

    else |err|
        .{ .directory = null, .error_name = if (err == error.OutOfMemory) return error.OutOfMemory else @errorName(err) };

    return result;
}

pub fn prepare(io: std.Io, allocator: std.mem.Allocator, release: pkgs.Index.Release, source_base: []const u8, cache_root: []const u8, offline: bool) ![]u8 {
    return prepareArchive(io, allocator, &.{ .source = release.archive, .expected = release.sha256, .base = source_base, .cache = cache_root, .offline = offline });
}

fn prepareArchive(io: std.Io, allocator: std.mem.Allocator, request: *const archive_io.ArchiveRequest) ![]u8 {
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
        .offline = request.offline,
        .cache = request.cache,
        .expected = request.expected,
        .source = request.source,
        .base = request.base,
        .nonce = &nonce,
    }, &stores, io);

    return switch (result.status) {
        .Ready => allocator.dupe(u8, result.package.?),
        inline else => |reason| @field(anyerror, @tagName(reason)),
    };
}

pub fn createManifestExclusive(io: std.Io, path: []const u8, text: []const u8) ?[]const u8 {
    const dir = std.Io.Dir.cwd();
    const file = dir.createFile(io, path, .{ .exclusive = true }) catch |err| return @errorName(err);
    const written = file.writeStreamingAll(io, text);

    file.close(io);

    written catch |err| {
        dir.deleteFile(io, path) catch {};

        return @errorName(err);
    };

    return null;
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
    const Head = std.meta.Child(@FieldType(ArchiveTransfer, "head"));
    const head = try allocator.create(Head);
    const transfer = try allocator.create(ArchiveTransfer);

    head.* = .{
        .ok = response.head.status == .ok,
        .identity = response.head.content_encoding == .identity,
        .length = response.head.content_length,
    };

    transfer.* = .{ .head = head, .body = null };

    const decision = try @import("cli_source").package_archive_body_limit.executeIn(allocator, head);

    if (decision.status != .Ready) return transfer;

    var buffer: [65536]u8 = undefined;

    transfer.body = try response.reader(&buffer).allocRemaining(allocator, .limited(@intCast(decision.limit)));
    accepted = true;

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

const receipt_abi = abi.@"zig:package_receipt_host";

pub fn readReceiptContent(allocator: std.mem.Allocator, io: std.Io, root: []const u8, allow_missing: bool) !*const receipt_abi.ReceiptContent {
    const directory = std.Io.Dir.cwd().openDir(io, root, .{ .follow_symlinks = false }) catch |err| {
        if (allow_missing and err == error.FileNotFound) return &.{ .state = .Missing, .bytes = null };

        return err;
    };

    defer directory.close(io);

    const stat = try directory.statFile(io, constants.receipt_file, .{ .follow_symlinks = false });

    if (stat.kind != .file) return &.{ .state = .Invalid, .bytes = null };

    const file = try directory.openFile(io, constants.receipt_file, .{ .follow_symlinks = false });

    defer file.close(io);

    var buffer: [4096]u8 = undefined;
    var reader = file.reader(io, &buffer);
    const bytes = try reader.interface.allocRemaining(allocator, .limited(constants.maximum_unpacked));
    const result = try allocator.create(receipt_abi.ReceiptContent);

    result.* = .{ .state = .Ready, .bytes = bytes };

    return result;
}

pub fn listReceiptTree(allocator: std.mem.Allocator, io: std.Io, root: []const u8) !*const receipt_abi.Tree {
    const package = try openPackage(io, root, true);

    defer package.close(io);

    const stat = try package.stat(io);
    var walker = try package.walk(allocator);

    defer walker.deinit();
    defer while (walker.inner.stack.items.len != 0) walker.leave(io);

    var entries: std.ArrayList(*const receipt_abi.TreeEntry) = .empty;

    while (entries.items.len <= constants.maximum_entries) {
        const next = (try walker.next(io)) orelse break;
        const item = try allocator.create(receipt_abi.TreeEntry);

        item.* = .{
            .kind = switch (next.kind) {
                .directory => .Directory,
                .file => .File,
                else => .Other,
            },
            .path = try allocator.dupe(u8, next.path),
        };

        try entries.append(allocator, item);
    }

    const view = try allocator.create(receipt_abi.Tree);

    view.* = .{ .inode = @intCast(stat.inode), .entries = try entries.toOwnedSlice(allocator) };

    return view;
}

fn openPackage(io: std.Io, root: []const u8, iterate: bool) !std.Io.Dir {
    const directory = try std.Io.Dir.cwd().openDir(io, root, .{ .follow_symlinks = false });

    defer directory.close(io);

    return directory.openDir(io, constants.package_directory, .{ .iterate = iterate, .follow_symlinks = false });
}

fn openFile(io: std.Io, root: []const u8, inode: u64, path: []const u8) !std.Io.File {
    const package = try openPackage(io, root, false);

    defer package.close(io);

    const stat = try package.stat(io);

    if (stat.inode != inode) return error.CorruptPackageStore;

    return package.openFile(io, path, .{ .follow_symlinks = false });
}

fn executable(stat: std.Io.File.Stat) ?bool {
    if (comptime !std.Io.File.Permissions.has_executable_bit) return null;

    return stat.permissions.toMode() & 0o100 != 0;
}

pub fn hashTreeFile(allocator: std.mem.Allocator, io: std.Io, root: []const u8, inode: u64, path: []const u8, remaining: u64, expected_mode: bool) !?*const receipt_abi.HashedFile {
    const file = try openFile(io, root, inode, path);

    defer file.close(io);

    const stat = try file.stat(io);

    if (stat.kind != .file) return null;
    if (executable(stat)) |mode| if (mode != expected_mode) return null;

    var buffer: [65536]u8 = undefined;
    var reader_buffer: [65536]u8 = undefined;
    var reader = file.reader(io, &reader_buffer);
    var hash = std.crypto.hash.sha2.Sha256.init(.{});
    var length: u64 = 0;

    while (true) {
        const size = try reader.interface.readSliceShort(&buffer);

        if (size == 0) break;
        if (size > remaining - length) return null;

        length += size;

        hash.update(buffer[0..size]);
    }

    const digest = hash.finalResult();
    const view = try allocator.create(receipt_abi.HashedFile);
    view.* = .{ .length = length, .digest = try allocator.dupe(u8, &digest) };

    return view;
}

const WriteError = std.Io.Dir.CreateDirPathError || std.Io.File.OpenError || std.Io.File.Writer.Error;

pub fn writeTarEntry(io: std.Io, handle: u64, path: []const u8, content: ?[]const u8, executable_entry: bool) WriteError!void {
    const directory: std.Io.Dir = .{ .handle = switch (@typeInfo(std.Io.Dir.Handle)) {
        .pointer => @ptrFromInt(@as(usize, @intCast(handle))),
        .int => |number| if (number.signedness == .signed)
            @intCast(@as(i64, @bitCast(handle)))
        else
            @intCast(handle),
        else => unreachable,
    } };

    const bytes = content orelse return directory.createDirPath(io, path);

    const file = try directory.createFile(io, path, .{
        .exclusive = true,
        .permissions = if (executable_entry) .executable_file else .default_file,
    });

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

    try checkExtraction(result);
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

fn checkExtraction(result: anytype) !void {
    switch (result.status) {
        .Valid => {},
        .Next => unreachable,
        inline else => |reason| return @field(anyerror, @tagName(reason)),
    }
}
