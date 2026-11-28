const std = @import("std");
const bundle = @import("bundle");
const reference = @import("zig_archive");
const rules = @import("cli_source");
const abi = @import("cli_abi").native.@"zig:toolchain_host";
pub const embedded = reference.embedded;

pub fn zip(io: std.Io, directory: std.Io.Dir, archive: []const u8) !void {
    {
        const file = try directory.createFile(io, "zig.zip", .{});

        defer file.close(io);

        try file.writeStreamingAll(io, archive);
    }

    {
        const file = try directory.openFile(io, "zig.zip", .{});

        defer file.close(io);

        var buffer: [65536]u8 = undefined;
        var reader = file.reader(io, &buffer);

        try std.zip.extract(directory, &reader, .{});
    }

    try directory.deleteFile(io, "zig.zip");
}

fn xz(io: std.Io, allocator: std.mem.Allocator, directory: std.Io.Dir, archive: []const u8) !void {
    var input: std.Io.Reader = .fixed(archive);
    var decompressed = try std.compress.xz.Decompress.init(&input, allocator, &.{});

    defer decompressed.deinit();

    try std.tar.extract(io, directory, &decompressed.reader, .{});

    var remaining: [65536]u8 = undefined;

    while (try decompressed.reader.readSliceShort(&remaining) != 0) {}
}

fn gzip(io: std.Io, allocator: std.mem.Allocator, directory: std.Io.Dir, archive: []const u8) !void {
    var input: std.Io.Reader = .fixed(archive);
    const buffer = try allocator.alloc(u8, std.compress.flate.max_window_len);

    defer allocator.free(buffer);

    var decompressed = std.compress.flate.Decompress.init(&input, .gzip, buffer);

    try std.tar.extract(io, directory, &decompressed.reader, .{});

    _ = try decompressed.reader.discardRemaining();
}

/// The official Zig archive: embedded by release builds, otherwise read from the build cache of the machine that
/// built zxc. Elsewhere a build without it needs `ZXC_ZIG`.
pub fn zigArchive(io: std.Io, allocator: std.mem.Allocator) ![]const u8 {
    if (reference.embedded) return bundle.zig_archive;

    const path = try std.fs.path.resolve(allocator, &.{ reference.base, reference.path });

    defer allocator.free(path);

    return std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .unlimited) catch |err| switch (err) {
        error.FileNotFound => error.ZxcZigRequired,
        else => err,
    };
}

pub fn withZigArchive(allocator: std.mem.Allocator, io: std.Io, path: []const u8, expected: []const u8, is_zip: bool) anyerror!abi.Status {
    var scratch = std.heap.ArenaAllocator.init(allocator);

    defer scratch.deinit();

    const temporary = scratch.allocator();
    const archive = try zigArchive(io, temporary);

    return rules.toolchain_unpack_zig.executeIn(temporary, &.{
        .directory = path,
        .archive = archive,
        .expected = expected,
        .zip = is_zip,
    }, io);
}

pub fn extractZip(io: std.Io, path: []const u8, archive: []const u8) !void {
    const directory = try std.Io.Dir.cwd().openDir(io, path, .{});

    defer directory.close(io);

    try zip(io, directory, archive);
}

pub fn extractTar(allocator: std.mem.Allocator, io: std.Io, path: []const u8, archive: []const u8, compression: abi.TarCompression) !void {
    const directory = try std.Io.Dir.cwd().openDir(io, path, .{});

    defer directory.close(io);

    switch (compression) {
        .Xz => try xz(io, allocator, directory, archive),
        .Gzip => try gzip(io, allocator, directory, archive),
    }
}
