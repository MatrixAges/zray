const std = @import("std");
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
    var input: std.Io.Reader = .fixed(verified.source);
    const window = try allocator.alloc(u8, std.compress.flate.max_window_len);
    var decoder = std.compress.flate.Decompress.init(&input, .gzip, window);

    const unpacked = unpacked: {
        defer allocator.free(window);

        break :unpacked try decoder.reader.allocRemaining(allocator, .limited(maximum_unpacked));
    };

    defer allocator.free(unpacked);

    const metadata = decoder.container_metadata.gzip;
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
        .maximum_entries = maximum_entries,
        .gzip = &.{
            .expected_crc = metadata.crc,
            .actual_crc = std.hash.Crc32.hash(unpacked),
            .expected_size = metadata.count,
            .actual_size = @truncate(unpacked.len),
            .consumed = input.seek,
            .compressed_size = verified.source.len,
        },
    }, &host, io);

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

const WriteError = std.Io.Dir.CreateDirPathError || std.Io.File.OpenError || std.Io.File.Writer.Error;

pub fn writeTarEntry(io: std.Io, handle: *const anyopaque, path: []const u8, content: ?[]const u8, executable: bool) WriteError!void {
    const directory: *const std.Io.Dir = @ptrCast(@alignCast(handle));
    const bytes = content orelse return directory.createDirPath(io, path);

    const file = try directory.createFile(io, path, .{
        .exclusive = true,
        .permissions = if (executable) .executable_file else .default_file,
    });

    defer file.close(io);

    try file.writeStreamingAll(io, bytes);
}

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
