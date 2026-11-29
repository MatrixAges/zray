const std = @import("std");
const abi = @import("cli_abi").native.@"zig:toolchain_host";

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
