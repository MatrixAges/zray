const std = @import("std");
const builtin = @import("builtin");
const pkgs = @import("pkgs");
const abi = @import("cli_abi").layouts;
pub const constants = @import("cli_source").store_constants.@"zx.constants";
pub const resolveNative = @import("zx").native_lookup.Resolver(&.{@This()}).resolve;
const prepare_cache = @import("cli_source").prepare;
const CacheInput = std.meta.Child(prepare_cache.Input);
const Staged = std.meta.Child(@FieldType(CacheInput, "staged"));
const Pending = prepare_cache.zx_pending;
const RenameStatus = abi.@"zig:package_cache_host".RenameStatus;
const ExtractRule = @import("cli_source").unpack;
const ArchiveInput = std.meta.Child(ExtractRule.Input);
const Gzip = std.meta.Child(@FieldType(ArchiveInput, "gzip"));

fn Store(comptime name: []const u8) type {
    return std.meta.Child(@FieldType(Pending, name));
}

fn emptyState(comptime State: type) State {
    if (comptime @hasField(std.meta.Child(State), "path")) return &.{ .path = "" };

    return &.{ .paths = &.{} };
}

const StoreHost = struct {
    store_0: *Store("store_0"),
    store_1: *Store("store_1"),
    pub fn commit(self: *StoreHost, pending: Pending) error{}!void {
        inline for (@typeInfo(Pending).@"struct".field_names) |name| {
            if (@field(pending, name)) |next| @field(self, name).* = next;
        }
    }

    fn stagingPath(self: *const StoreHost) []const u8 {
        inline for (@typeInfo(Pending).@"struct".field_names) |name| {
            const current = @field(self, name).*;

            if (comptime @hasField(std.meta.Child(@TypeOf(current)), "path")) return current.path;
        }

        @compileError("Package cache lease Store is missing");
    }
};

pub fn prepare(io: std.Io, allocator: std.mem.Allocator, release: pkgs.Index.Release, source_base: []const u8, cache_root: []const u8, offline: bool) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const temporary = arena.allocator();
    var store_0 = emptyState(Store("store_0"));
    var store_1 = emptyState(Store("store_1"));
    var host: StoreHost = .{ .store_0 = &store_0, .store_1 = &store_1 };

    defer {
        const path = host.stagingPath();

        if (path.len != 0) std.Io.Dir.cwd().deleteTree(io, path) catch {};
    }

    var nonce: [16]u8 = undefined;

    io.random(&nonce);

    var input: CacheInput = .{
        .offline = offline,
        .cache = cache_root,
        .expected = release.sha256,
        .source = release.archive,
        .base = source_base,
        .nonce = &nonce,
        .download = null,
        .extraction = null,
        .staged = null,
        .renamed = null,
    };

    const initial = try prepare_cache.executeIn(temporary, &input, &host, io);

    var result = if (initial.remote) |target| remote: {
        const Download = std.meta.Child(std.meta.Child(@FieldType(@TypeOf(input), "download")));
        var head: std.meta.Child(@FieldType(Download, "head")) = undefined;
        var download: Download = .{ .target = target, .head = &head, .body = null };
        input.download = &download;
        download.body = receive: {
            const uri = try std.Uri.parse(input.source);
            var client: std.http.Client = .{ .io = io, .allocator = temporary };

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

            head = .{
                .ok = response.head.status == .ok,
                .identity = response.head.content_encoding == .identity,
                .length = response.head.content_length,
            };

            const decision = try prepare_cache.executeIn(temporary, &input, &host, io);
            const limit = decision.body_limit orelse break :remote decision;
            var buffer: [65536]u8 = undefined;
            const body = try response.reader(&buffer).allocRemaining(temporary, .limited(@intCast(limit)));

            accepted = true;

            break :receive body;
        };

        break :remote try prepare_cache.executeIn(temporary, &input, &host, io);
    } else initial;

    input.download = null;

    if (result.extract) |staged| {
        try extractToStage(io, input, staged);

        input.staged = staged;
        result = try prepare_cache.executeIn(temporary, &input, &host, io);
        input.staged = null;
    }

    if (result.rename) |rename| {
        input.renamed = &.{
            .staging = rename.staging,
            .destination = rename.destination,
            .hex = rename.hex,
            .status = try renameStaging(io, rename.staging, rename.destination),
        };

        result = try prepare_cache.executeIn(temporary, &input, &host, io);
    }

    return switch (result.status) {
        .Ready => allocator.dupe(u8, initial.package.?),
        .ArchiveRejected => unreachable,
        inline else => |reason| @field(anyerror, @tagName(reason)),
    };
}

fn renameStaging(io: std.Io, staging: []const u8, destination: []const u8) !RenameStatus {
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

pub fn loadReceipt(allocator: std.mem.Allocator, io: std.Io, root: []const u8, allow_missing: bool) !*const receipt_abi.ReceiptLoad {
    const directory = std.Io.Dir.cwd().openDir(io, root, .{ .follow_symlinks = false }) catch |err| {
        if (allow_missing and err == error.FileNotFound) return &.{ .root_missing = true, .receipt = null };

        return err;
    };

    defer directory.close(io);

    const stat = try directory.statFile(io, constants.receipt_file, .{ .follow_symlinks = false });

    if (stat.kind != .file) return &.{ .root_missing = false, .receipt = null };

    const file = try directory.openFile(io, constants.receipt_file, .{ .follow_symlinks = false });

    defer file.close(io);

    var buffer: [4096]u8 = undefined;
    var reader = file.reader(io, &buffer);
    const bytes = try reader.interface.allocRemaining(allocator, .limited(archive.maximum_unpacked));

    const content = try std.json.parseFromSliceLeaky(struct {
        format_version: u32 = constants.receipt_version,
        archive_sha256: []const u8,
        files: []const receipt_abi.ReceiptFile,
    }, allocator, bytes, .{});

    const entries = try @import("zx").columns.pointers(@FieldType(receipt_abi.LoadedReceipt, "entries"), allocator, content.files);

    const view = try allocator.create(struct {
        result: receipt_abi.ReceiptLoad,
        receipt: receipt_abi.LoadedReceipt,
    });

    view.receipt = .{ .format_version = content.format_version, .archive_hash = content.archive_sha256, .entries = entries };
    view.result = .{ .root_missing = false, .receipt = &view.receipt };

    return &view.result;
}

pub fn listReceiptTree(allocator: std.mem.Allocator, io: std.Io, root: []const u8) !*const receipt_abi.Tree {
    const package = try openPackage(io, root, true);

    defer package.close(io);

    const stat = try package.stat(io);
    var walker = try package.walk(allocator);

    defer walker.deinit();
    defer while (walker.inner.stack.items.len != 0) walker.leave(io);

    var entries: std.ArrayList(*const receipt_abi.TreeEntry) = .empty;

    while (entries.items.len <= archive.maximum_entries) {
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

pub const archive = struct {
    pub const File = @import("cli_abi").layouts.@"zig:package_receipt_host".ReceiptFile;

    pub const Result = struct {
        arena: std.heap.ArenaAllocator,
        files: []const File,
        pub fn deinit(self: *Result) void {
            self.arena.deinit();

            self.* = undefined;
        }
    };
    pub const maximum_archive: usize = constants.maximum_archive;
    pub const maximum_unpacked: usize = constants.maximum_unpacked;
    pub const maximum_entries: usize = constants.maximum_entries;
    pub const Verified = struct { source: []const u8 };

    pub fn verify(source: []const u8, expected: [32]u8) !Verified {
        var scratch: [expected.len]u8 = undefined;
        var fixed = std.heap.FixedBufferAllocator.init(&scratch);

        const status = try @import("cli_source").archive_integrity.executeIn(fixed.allocator(), &.{
            .bytes = source,
            .digest = &expected,
        });

        return switch (status) {
            .Ready => .{ .source = source },
            .PackageArchiveTooLarge => error.PackageArchiveTooLarge,
            .PackageArchiveChecksumMismatch => error.PackageArchiveChecksumMismatch,
            else => unreachable,
        };
    }

    pub fn extract(io: std.Io, allocator: std.mem.Allocator, source: []const u8, expected: [32]u8, directory: std.Io.Dir) !Result {
        return unpack(io, allocator, try verify(source, expected), directory);
    }
    pub fn unpack(io: std.Io, allocator: std.mem.Allocator, verified: Verified, directory: std.Io.Dir) !Result {
        var arena = std.heap.ArenaAllocator.init(allocator);

        errdefer arena.deinit();

        const files = try unpackInto(io, allocator, arena.allocator(), verified, directory);

        return .{ .arena = arena, .files = files };
    }
    pub fn unpackInto(io: std.Io, allocator: std.mem.Allocator, owned: std.mem.Allocator, verified: Verified, directory: std.Io.Dir) ![]const File {
        const unpacked = try decompress(allocator, verified.source);

        defer allocator.free(unpacked.bytes);

        var store_arena = std.heap.ArenaAllocator.init(allocator);

        defer store_arena.deinit();

        const State = std.meta.Child(@FieldType(ExtractRule.zx_pending, "store_0"));

        const Host = struct {
            store_0: *State,
            pub fn commit(self: *@This(), pending: ExtractRule.zx_pending) error{}!void {
                if (pending.store_0) |next| self.store_0.* = next;
            }
        };

        var claimed: State = &.{ .paths = &.{} };
        var host: Host = .{ .store_0 = &claimed };
        var gzip: Gzip = undefined;
        const input = archiveInput(&unpacked, directory, &gzip);
        const result = try ExtractRule.execute(&store_arena, &input, &host, io);

        try checkExtraction(result);

        const files = try owned.alloc(File, result.files.len);

        for (result.files, files) |entry, *file| {
            file.* = .{
                .path = try owned.dupe(u8, entry.path),
                .sha256 = try owned.dupe(u8, entry.sha256),
                .executable = entry.executable,
            };
        }

        return files;
    }
};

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

fn extractToStage(io: std.Io, request: CacheInput, staged: Staged) !void {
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

    var store_0 = emptyState(Store("store_0"));
    var store_1 = emptyState(Store("store_1"));
    var host: StoreHost = .{ .store_0 = &store_0, .store_1 = &store_1 };
    var gzip: Gzip = undefined;
    const archive_input = archiveInput(&unpacked, package, &gzip);
    var input = request;

    input.extraction = &.{ .archive = &archive_input, .staged = staged };

    const result = try prepare_cache.executeIn(temporary.allocator(), &input, &host, io);

    try checkExtraction(.{ .validation = result.tar_error, .status = result.entry_error orelse .Valid });
}

const Unpacked = struct {
    bytes: []u8,
    expected_crc: u32,
    expected_size: u32,
    consumed: usize,
    compressed_size: usize,
};

fn decompress(allocator: std.mem.Allocator, bytes: []const u8) !Unpacked {
    var input: std.Io.Reader = .fixed(bytes);
    const window = try allocator.alloc(u8, std.compress.flate.max_window_len);

    defer allocator.free(window);

    var decoder = std.compress.flate.Decompress.init(&input, .gzip, window);
    const unpacked = try decoder.reader.allocRemaining(allocator, .limited(archive.maximum_unpacked));
    const metadata = decoder.container_metadata.gzip;

    return .{
        .bytes = unpacked,
        .expected_crc = metadata.crc,
        .expected_size = metadata.count,
        .consumed = input.seek,
        .compressed_size = bytes.len,
    };
}

fn archiveInput(unpacked: *const Unpacked, directory: std.Io.Dir, gzip: *Gzip) ArchiveInput {
    gzip.* = .{
        .expected_crc = unpacked.expected_crc,
        .actual_crc = std.hash.Crc32.hash(unpacked.bytes),
        .expected_size = unpacked.expected_size,
        .consumed = unpacked.consumed,
        .compressed_size = unpacked.compressed_size,
    };

    return .{
        .directory = switch (@typeInfo(std.Io.Dir.Handle)) {
            .pointer => @intFromPtr(directory.handle),
            .int => |number| if (number.signedness == .signed)
                @bitCast(@as(i64, @intCast(directory.handle)))
            else
                @intCast(directory.handle),
            else => unreachable,
        },
        .source = unpacked.bytes,
        .names = unpacked.bytes,
        .maximum_name = std.fs.max_path_bytes,
        .maximum_entries = archive.maximum_entries,
        .gzip = gzip,
    };
}

fn checkExtraction(result: anytype) !void {
    if (result.validation) |validation| {
        switch (validation) {
            .Valid, .Next => unreachable,
            inline else => |reason| return @field(anyerror, @tagName(reason)),
        }
    }

    switch (result.status) {
        .Valid => {},
        inline else => |reason| return @field(anyerror, @tagName(reason)),
    }
}
