const std = @import("std");
const archive_source = @import("archive.zig");
const model = @import("manifest.zig");
const local_archive = @import("pack_options").local_archive;

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);

    if (args.len != 5) return error.InvalidArguments;

    const source = try std.Io.Dir.cwd().readFileAlloc(init.io, args[1], allocator, .unlimited);
    const manifest = try std.json.parseFromSliceLeaky(model.Manifest, allocator, source, .{});
    const official = try archive_source.find(allocator, manifest.host);
    const release = official.release;
    const output_directory = args[4];
    const zig_archive_path = try std.fs.path.join(allocator, &.{ output_directory, "zig.archive" });

    try std.Io.Dir.cwd().createDirPath(init.io, output_directory);
    try archive_source.prepare(local_archive, init.io, allocator, release, args[3], zig_archive_path);

    const archive_path = try std.fs.path.join(allocator, &.{ output_directory, "resources.tar.gz" });
    const file = try std.Io.Dir.cwd().createFile(init.io, archive_path, .{});

    defer file.close(init.io);

    var output_buffer: [65536]u8 = undefined;
    var hash_buffer: [65536]u8 = undefined;
    var output = file.writer(init.io, &output_buffer);
    var hashed = std.Io.Writer.Hashed(std.crypto.hash.sha2.Sha256).initHasher(&output.interface, .init(.{}), &hash_buffer);
    const compression_buffer = try allocator.alloc(u8, std.compress.flate.max_window_len);
    var compressed = try std.compress.flate.Compress.init(&hashed.writer, compression_buffer, .gzip, .default);
    var archive = std.tar.Writer{ .underlying_writer = &compressed.writer };

    for (manifest.files) |entry| {
        const input = try std.Io.Dir.cwd().openFile(init.io, entry.source, .{});

        defer input.close(init.io);

        var input_buffer: [65536]u8 = undefined;
        var reader = input.reader(init.io, &input_buffer);

        try archive.writeFileStream(entry.destination, try reader.getSize(), &reader.interface, .{ .mode = 0o644, .mtime = 0 });
    }

    try archive.finishPedantically();
    try compressed.finish();
    try hashed.writer.flush();
    try output.interface.flush();

    const resources_digest = std.fmt.bytesToHex(hashed.hasher.finalResult(), .lower);
    var identity = std.crypto.hash.sha2.Sha256.init(.{});

    identity.update("zxc-toolchain-v1");
    identity.update(release.archive_sha256);
    identity.update(&resources_digest);

    const digest = std.fmt.bytesToHex(identity.finalResult(), .lower);
    const filename = std.fs.path.basename(release.archive);
    const is_zip = std.mem.endsWith(u8, filename, ".zip");
    const directory = filename[0 .. filename.len - @as(usize, if (is_zip) 4 else 7)];

    const repacked_digest: ?[64]u8 = if (!is_zip and @import("builtin").os.tag != .windows)
        tryRepackZst(init.io, allocator, zig_archive_path)

    else
        null;

    const index = try std.Io.Dir.cwd().readFileAlloc(init.io, args[2], allocator, .limited(16 * 1024 * 1024));

    try write(init.io, allocator, output_directory, "index.json", index);

    const resources: @import("genz").host.resources.Options = .{
        .digest = &digest,
        .resources_digest = &resources_digest,
        .zig_digest = if (repacked_digest) |*value| value else release.archive_sha256,
        .zig_version = official.version,
        .zig_host = release.host,
        .zig_directory = directory,
        .zig_format = if (is_zip) .zip else .xz,
    };

    try write(init.io, allocator, output_directory, "resources.json", try std.json.Stringify.valueAlloc(allocator, resources, .{}));
}

/// Attempts to repack a verified `.tar.xz` archive into `.tar.zst` at `archive_path`.
/// Returns the lowercase SHA-256 hex digest on success, or `null` to keep the original `.tar.xz`.
fn tryRepackZst(io: std.Io, allocator: std.mem.Allocator, archive_path: []const u8) ?[64]u8 {
    return repackZst(io, allocator, archive_path) catch null;
}

fn repackZst(io: std.Io, allocator: std.mem.Allocator, archive_path: []const u8) ![64]u8 {
    const cwd = std.Io.Dir.cwd();
    const zst_path = try std.fmt.allocPrint(allocator, "{s}.zst", .{archive_path});

    defer allocator.free(zst_path);
    errdefer cwd.deleteFile(io, zst_path) catch {};

    const input_file = try cwd.openFile(io, archive_path, .{});

    defer input_file.close(io);

    var input_buffer: [65536]u8 = undefined;
    var input_reader = input_file.reader(io, &input_buffer);
    var decompressed = try std.compress.xz.Decompress.init(&input_reader.interface, std.heap.smp_allocator, &.{});

    defer decompressed.deinit();

    var child = try std.process.spawn(io, .{
        .argv = &.{ "zstd", "-T0", "-12", "--force", "--no-progress", "-o", zst_path },
        .stdin = .pipe,
        .stdout = .ignore,
        .stderr = .ignore,
    });

    defer child.kill(io);

    const stdin = child.stdin orelse return error.MissingStdin;

    {
        errdefer {
            stdin.close(io);

            child.stdin = null;
        }

        var buffer: [65536]u8 = undefined;

        while (true) {
            const count = try decompressed.reader.readSliceShort(&buffer);

            if (count == 0) break;
            try stdin.writeStreamingAll(io, buffer[0..count]);
        }
    }

    stdin.close(io);

    child.stdin = null;

    const term = try child.wait(io);

    if (term != .exited or term.exited != 0) return error.ZstdCompressionFailed;

    const digest = try hashFileSha256(io, zst_path);

    try cwd.rename(zst_path, cwd, archive_path, io);

    return digest;
}

fn hashFileSha256(io: std.Io, path: []const u8) ![64]u8 {
    const file = try std.Io.Dir.cwd().openFile(io, path, .{});

    defer file.close(io);

    var io_buffer: [65536]u8 = undefined;
    var chunk: [65536]u8 = undefined;
    var reader = file.reader(io, &io_buffer);
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});

    while (true) {
        const count = try reader.interface.readSliceShort(&chunk);

        if (count == 0) break;

        hasher.update(chunk[0..count]);
    }

    return std.fmt.bytesToHex(hasher.finalResult(), .lower);
}

fn write(io: std.Io, allocator: std.mem.Allocator, directory: []const u8, name: []const u8, bytes: []const u8) !void {
    const file = try std.Io.Dir.cwd().createFile(io, try std.fs.path.join(allocator, &.{ directory, name }), .{});

    defer file.close(io);

    try file.writeStreamingAll(io, bytes);
}
