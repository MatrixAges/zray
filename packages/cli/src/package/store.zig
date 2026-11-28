const std = @import("std");
const pkgs = @import("pkgs");
pub const archive = @import("archive.zig");
pub const receipt = @import("store/receipt.zig");
pub const transfer = @import("store/download.zig");
pub const constants = @import("cli_source").store_constants.@"zx.constants";

pub const resolveNative = @import("zx").native_lookup.Resolver(&.{
    @This(),
    @import("archive/extract/storage.zig"),
    @import("store/cache/storage.zig"),
    @import("store/download.zig"),
    receipt,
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
    if (!std.fs.path.isAbsolute(cache_root)) return error.InvalidPackageCacheDirectory;

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const temporary = arena.allocator();
    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;

    if (release.sha256.len != constants.digest_width) return error.InvalidArchiveDigest;

    _ = try std.fmt.hexToBytes(&digest, release.sha256);

    const hex = std.fmt.bytesToHex(digest, .lower);
    const root = try std.fs.path.join(temporary, &.{ cache_root, constants.cache_directory, constants.cache_version });
    const destination = try std.fs.path.join(temporary, &.{ root, constants.content_directory, &hex });
    const package = try std.fs.path.join(temporary, &.{ destination, constants.package_directory });
    var lease: Lease = &.{ .path = "" };
    var host: StoreHost = .{ .store_0 = &lease };

    defer if (lease.path.len != 0) {
        std.Io.Dir.cwd().deleteTree(io, lease.path) catch {};
    };

    const status = try prepare_cache.executeIn(temporary, &.{
        .offline = offline,
        .root = root,
        .destination = destination,
        .hex = &hex,
        .source = release.archive,
        .base = source_base,
    }, &host, io);

    return switch (status) {
        .Ready => allocator.dupe(u8, package),
        inline else => |reason| @field(anyerror, @tagName(reason)),
    };
}
