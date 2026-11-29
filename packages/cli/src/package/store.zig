const std = @import("std");
const builtin = @import("builtin");
const pkgs = @import("pkgs");
const abi = @import("cli_abi").layouts;
pub const constants = @import("cli_source").store_constants.@"zx.constants";
pub const resolveNative = @import("zx").native_lookup.Resolver(&.{@This()}).resolve;
const prepare_cache = @import("cli_source").prepare;
const Lease = std.meta.Child(@FieldType(prepare_cache.zx_pending, "store_0"));

const StoreHost = struct {
    store_0: *Lease,
    pub fn commit(self: *StoreHost, pending: anytype) error{}!void {
        if (pending.store_0) |next| self.store_0.* = next;
    }
};

pub fn prepare(io: std.Io, allocator: std.mem.Allocator, release: pkgs.Index.Release, source_base: []const u8, cache_root: []const u8, offline: bool) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const temporary = arena.allocator();
    var response: ResponseState = .{ .client = .{ .io = io, .allocator = temporary } };
    const reader = &response;

    defer response.close(false);

    var lease: Lease = &.{ .path = "" };
    var host: StoreHost = .{ .store_0 = &lease };

    defer if (lease.path.len != 0) {
        std.Io.Dir.cwd().deleteTree(io, lease.path) catch {};
    };

    const result = prepare_cache.executeIn(temporary, &.{
        .offline = offline,
        .reader = @ptrCast(&reader),
        .cache = cache_root,
        .expected = release.sha256,
        .source = release.archive,
        .base = source_base,
    }, &host, io) catch |err| return if (err == error.PackageDownloadHostFailure) response.failure.? else err;

    return switch (result.status) {
        .Ready => allocator.dupe(u8, result.package.?),
        inline else => |reason| @field(anyerror, @tagName(reason)),
    };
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

pub fn stagingNonce(allocator: std.mem.Allocator, io: std.Io) std.mem.Allocator.Error![]const u8 {
    const random = try allocator.alloc(u8, 16);

    io.random(random);

    return random;
}

const ResponseHead = abi.@"zig:package_download_host".ResponseHead;
const Error = error{PackageDownloadHostFailure};

const ResponseState = struct {
    client: ?std.http.Client,
    request: ?std.http.Client.Request = null,
    response: std.http.Client.Response = undefined,
    head_view: ResponseHead = undefined,
    redirect_buffer: [8192]u8 = undefined,
    failure: ?anyerror = null,
    fn get(handle: *const anyopaque) *ResponseState {
        return @as(*const *ResponseState, @ptrCast(@alignCast(handle))).*;
    }
    fn fail(self: *ResponseState, err: anyerror) Error {
        self.failure = err;

        return error.PackageDownloadHostFailure;
    }
    fn close(self: *ResponseState, accepted: bool) void {
        const client = if (self.client) |*instance| instance else return;

        if (self.request) |*request| {
            if (!accepted) {
                if (request.connection) |connection| connection.closing = true;
            }

            request.deinit();
        }

        client.deinit();

        self.client = null;
    }
};

pub fn receiveHead(handle: *const anyopaque, url: []const u8) Error!*const ResponseHead {
    const self = ResponseState.get(handle);
    const uri = std.Uri.parse(url) catch |err| return self.fail(err);

    self.request = self.client.?.request(.GET, uri, .{
        .redirect_behavior = @fromBackingInt(constants.maximum_redirects),
        .headers = .{ .accept_encoding = .{ .override = "identity" } },
    }) catch |err| return self.fail(err);

    const request = &self.request.?;

    request.sendBodiless() catch |err| return self.fail(err);

    self.response = request.receiveHead(&self.redirect_buffer) catch |err| return self.fail(err);

    self.head_view = .{
        .ok = self.response.head.status == .ok,
        .identity = self.response.head.content_encoding == .identity,
        .length = self.response.head.content_length,
    };

    return &self.head_view;
}

pub fn readBody(allocator: std.mem.Allocator, handle: *const anyopaque, limit: u64) Error![]const u8 {
    const self = ResponseState.get(handle);
    var buffer: [65536]u8 = undefined;
    const body = self.response.reader(&buffer).allocRemaining(allocator, .limited(@intCast(limit))) catch |err| return self.fail(err);

    self.close(true);

    return body;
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

        const rule = @import("cli_source").unpack;
        const result = try runExtraction(rule, &store_arena, &unpacked, directory, io, null);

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

pub fn writeTarEntry(io: std.Io, handle: *const anyopaque, path: []const u8, content: ?[]const u8, executable_entry: bool) WriteError!void {
    const directory: *const std.Io.Dir = @ptrCast(@alignCast(handle));
    const bytes = content orelse return directory.createDirPath(io, path);

    const file = try directory.createFile(io, path, .{
        .exclusive = true,
        .permissions = if (executable_entry) .executable_file else .default_file,
    });

    defer file.close(io);

    try file.writeStreamingAll(io, bytes);
}

pub fn unpackReceipt(allocator: std.mem.Allocator, io: std.Io, staging: []const u8, bytes: []const u8, digest: []const u8) ![]const u8 {
    const directory = try std.Io.Dir.cwd().openDir(io, staging, .{ .follow_symlinks = false });

    defer directory.close(io);

    try directory.createDir(io, constants.package_directory, .default_dir);

    const package = try directory.openDir(io, constants.package_directory, .{});

    defer package.close(io);

    const backing = std.heap.smp_allocator;
    var temporary = std.heap.ArenaAllocator.init(backing);
    const rule = @import("cli_source").unpack_receipt;

    defer temporary.deinit();

    const unpacked = try decompress(backing, bytes);

    defer backing.free(unpacked.bytes);

    const result = try runExtraction(rule, &temporary, &unpacked, package, io, digest);

    try checkExtraction(result);

    return allocator.dupe(u8, result.body);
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

fn runExtraction(comptime rule: type, temporary: *std.heap.ArenaAllocator, unpacked: *const Unpacked, directory: std.Io.Dir, io: std.Io, digest: ?[]const u8) !rule.Output {
    const State = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

    const Host = struct {
        store_0: *State,
        pub fn commit(self: *@This(), pending: rule.zx_pending) error{}!void {
            if (pending.store_0) |next| self.store_0.* = next;
        }
    };

    var claimed: State = &.{ .paths = &.{} };
    var host: Host = .{ .store_0 = &claimed };
    const Input = std.meta.Child(rule.Input);
    const Gzip = std.meta.Child(@FieldType(Input, "gzip"));

    const gzip: Gzip = .{
        .expected_crc = unpacked.expected_crc,
        .actual_crc = std.hash.Crc32.hash(unpacked.bytes),
        .expected_size = unpacked.expected_size,
        .actual_size = @truncate(unpacked.bytes.len),
        .consumed = unpacked.consumed,
        .compressed_size = unpacked.compressed_size,
    };

    var input: Input = undefined;

    input.directory = @ptrCast(&directory);
    input.source = unpacked.bytes;
    input.names = unpacked.bytes;
    input.maximum_name = std.fs.max_path_bytes;
    input.maximum_entries = archive.maximum_entries;
    input.gzip = &gzip;

    if (comptime @hasField(Input, "digest")) input.digest = digest.?;

    return rule.execute(temporary, &input, &host, io);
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
