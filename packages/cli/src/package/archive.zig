const std = @import("std");
const Sha256 = std.crypto.hash.sha2.Sha256;
pub const File = @import("cli_abi").layouts.@"zig:package_receipt_host".ReceiptFile;

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    files: []const File,
    pub fn deinit(self: *Result) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

const constants = @import("cli_source").store_constants.@"zx.constants";
pub const maximum_archive: usize = constants.maximum_archive;
pub const maximum_unpacked: usize = constants.maximum_unpacked;
pub const maximum_entries: usize = constants.maximum_entries;
pub const Verified = struct { source: []const u8 };

pub fn verify(source: []const u8, expected: [32]u8) !Verified {
    if (source.len > maximum_archive) return error.PackageArchiveTooLarge;

    var digest: [32]u8 = undefined;

    Sha256.hash(source, &digest, .{});

    if (!std.mem.eql(u8, &digest, &expected)) return error.PackageArchiveChecksumMismatch;

    return .{ .source = source };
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
    const unpacked = try @import("archive/decode.zig").decode(allocator, verified.source, maximum_unpacked, maximum_entries);

    defer allocator.free(unpacked);

    var store_arena = std.heap.ArenaAllocator.init(allocator);

    defer store_arena.deinit();

    const rule = @import("cli_source").unpack;
    const StoreState = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

    const StoreHost = struct {
        store_0: *StoreState,
        pub fn commit(self: *@This(), pending: anytype) error{}!void {
            if (pending.store_0) |next| self.store_0.* = next;
        }
    };

    var claimed_value: std.meta.Child(StoreState) = .{ .paths = &.{} };
    var claimed: StoreState = &claimed_value;
    var host: StoreHost = .{ .store_0 = &claimed };

    const result = try rule.execute(&store_arena, &.{
        .directory = @ptrCast(&directory),
        .source = unpacked,
        .names = unpacked,
        .maximum_name = std.fs.max_path_bytes,
    }, &host, io);

    switch (result.status) {
        .Valid => {},
        inline else => |reason| return @field(anyerror, @tagName(reason)),
    }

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

pub const extraction = @import("archive/extract/storage.zig");
const ExtractedFile = @import("cli_abi").native.@"zig:package_cache_host".ExtractedFile;

pub fn unpackStaging(allocator: std.mem.Allocator, io: std.Io, staging: []const u8, bytes: []const u8) ![]const ExtractedFile {
    const directory = try std.Io.Dir.cwd().openDir(io, staging, .{ .follow_symlinks = false });

    defer directory.close(io);

    try directory.createDir(io, constants.package_directory, .default_dir);

    const package = try directory.openDir(io, constants.package_directory, .{});

    defer package.close(io);

    const files = try unpackInto(io, std.heap.smp_allocator, allocator, .{ .source = bytes }, package);

    return @import("zx").columns.pointers([]const ExtractedFile, allocator, files);
}
