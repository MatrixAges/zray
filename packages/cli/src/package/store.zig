const std = @import("std");
const builtin = @import("builtin");
const pkgs = @import("pkgs");
const abi = @import("cli_abi").layouts;
pub const archive = @import("archive.zig");
pub const unpack = archive.unpackStaging;
pub const constants = @import("cli_source").store_constants.@"zx.constants";

pub const resolveNative = @import("zx").native_lookup.Resolver(&.{
    @This(),
    archive,
}).resolve;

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

    var lease: Lease = &.{ .path = "" };
    var host: StoreHost = .{ .store_0 = &lease };

    defer if (lease.path.len != 0) {
        std.Io.Dir.cwd().deleteTree(io, lease.path) catch {};
    };

    const result = try prepare_cache.executeIn(arena.allocator(), &.{
        .offline = offline,
        .cache = cache_root,
        .expected = release.sha256,
        .source = release.archive,
        .base = source_base,
    }, &host, io);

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
    var random: [16]u8 = undefined;

    io.random(&random);

    const hex = std.fmt.bytesToHex(random, .lower);

    return allocator.dupe(u8, &hex);
}

const download_rule = @import("cli_source").download;
const ResponseHead = abi.@"zig:package_download_host".ResponseHead;
const Error = error{PackageDownloadHostFailure};

const ResponseState = struct {
    client: std.http.Client,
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

    fn deinit(self: *ResponseState, accepted: bool) void {
        if (self.request) |*request| {
            if (!accepted) {
                if (request.connection) |connection| connection.closing = true;
            }

            request.deinit();
        }

        self.client.deinit();
    }
};

pub fn downloadRemote(allocator: std.mem.Allocator, io: std.Io, source: []const u8) ![]const u8 {
    var state: ResponseState = .{ .client = .{ .io = io, .allocator = allocator } };
    const reader = &state;
    var accepted = false;

    defer state.deinit(accepted);

    const result = download_rule.executeIn(allocator, &.{
        .reader = @ptrCast(&reader),
        .source = source,
        .maximum_archive = constants.maximum_archive,
    }) catch |err| return if (err == error.PackageDownloadHostFailure) state.failure.? else err;

    switch (result.status) {
        .Ready => accepted = true,
        .PackageArchiveTooLarge => return error.PackageArchiveTooLarge,
        .PackageDownloadFailed => return error.PackageDownloadFailed,
        .UnsupportedPackageContentEncoding => return error.UnsupportedPackageContentEncoding,
    }

    return result.body.?;
}

pub fn receiveHead(handle: *const anyopaque, url: []const u8) Error!*const ResponseHead {
    const self = ResponseState.get(handle);
    const uri = std.Uri.parse(url) catch |err| return self.fail(err);

    self.request = self.client.request(.GET, uri, .{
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

    return self.response.reader(&buffer).allocRemaining(allocator, .limited(@intCast(limit))) catch |err| self.fail(err);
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

    const digest = std.fmt.bytesToHex(hash.finalResult(), .lower);
    const view = try allocator.create(receipt_abi.HashedFile);
    view.* = .{ .length = length, .digest = try allocator.dupe(u8, &digest) };

    return view;
}
