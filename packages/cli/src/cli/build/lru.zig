const std = @import("std");

pub const default_max_entries: usize = 16;
pub const digest_hex_len: usize = 64;
const magic = "ZXCLRU01";
const manifest_name = "lru_manifest.bin";

pub fn isHexDigest(name: []const u8) bool {
    if (name.len != digest_hex_len) return false;

    for (name) |c| {
        const is_digit = c >= '0' and c <= '9';
        const is_lower_hex = c >= 'a' and c <= 'f';

        if (!is_digit and !is_lower_hex) return false;
    }

    return true;
}

pub fn extractBuildDigest(argv: []const []const u8) ?[]const u8 {
    const prefix_posix = ".zxc/build/";
    const prefix_win = ".zxc\\build\\";

    for (argv) |arg| {
        const rest = if (std.mem.indexOf(u8, arg, prefix_posix)) |pos|
            arg[pos + prefix_posix.len ..]

        else if (std.mem.indexOf(u8, arg, prefix_win)) |pos|
            arg[pos + prefix_win.len ..]
        else
            continue;

        const end = std.mem.indexOfAny(u8, rest, "/\\") orelse rest.len;
        const candidate = rest[0..end];

        if (isHexDigest(candidate)) return candidate;
    }

    return null;
}

pub fn recordAndPrune(
    io: std.Io,
    allocator: std.mem.Allocator,
    build_root: []const u8,
    active_digest: []const u8,
    max_entries: usize,
) void {
    if (!isHexDigest(active_digest)) return;
    if (max_entries == 0) return;

    recordAndPruneImpl(io, allocator, build_root, active_digest, max_entries) catch {};
}

fn recordAndPruneImpl(
    io: std.Io,
    allocator: std.mem.Allocator,
    build_root: []const u8,
    active_digest: []const u8,
    max_entries: usize,
) !void {
    const cap = @min(max_entries, 64);
    var entries: [64][digest_hex_len]u8 = undefined;
    var count: usize = 0;

    @memcpy(&entries[0], active_digest);

    count = 1;

    var dir = std.Io.Dir.cwd().openDir(io, build_root, .{ .iterate = true }) catch return;

    defer dir.close(io);

    // Load existing manifest if present.
    if (dir.readFileAlloc(io, manifest_name, allocator, .limited(magic.len + 4 + 64 * digest_hex_len))) |data| {
        defer allocator.free(data);

        if (data.len >= magic.len + 4 and std.mem.eql(u8, data[0..magic.len], magic)) {
            const stored = std.mem.readInt(u32, data[magic.len..][0..4], .little);
            const expected_len = magic.len + 4 + @as(usize, stored) * digest_hex_len;

            if (data.len >= expected_len) {
                var idx: usize = 0;

                while (idx < stored and count < cap) : (idx += 1) {
                    const offset = magic.len + 4 + idx * digest_hex_len;
                    const entry = data[offset .. offset + digest_hex_len];

                    if (!isHexDigest(entry)) continue;
                    if (containsDigest(entries[0..count], entry)) continue;

                    @memcpy(&entries[count], entry);

                    count += 1;
                }
            }
        }
    } else |_| {}

    // Persist updated manifest atomically (best-effort).
    var out_buf: [magic.len + 4 + 64 * digest_hex_len]u8 = undefined;

    @memcpy(out_buf[0..magic.len], magic);
    std.mem.writeInt(u32, out_buf[magic.len..][0..4], @intCast(count), .little);

    for (0..count) |i| {
        const offset = magic.len + 4 + i * digest_hex_len;

        @memcpy(out_buf[offset .. offset + digest_hex_len], &entries[i]);
    }

    const payload = out_buf[0 .. magic.len + 4 + count * digest_hex_len];
    const tmp_name = "lru_manifest.bin.tmp";

    if (dir.writeFile(io, .{ .sub_path = tmp_name, .data = payload })) |_| {
        dir.rename(tmp_name, dir, manifest_name, io) catch {
            dir.writeFile(io, .{ .sub_path = manifest_name, .data = payload }) catch {};
            dir.deleteFile(io, tmp_name) catch {};
        };
    } else |_| {
        dir.writeFile(io, .{ .sub_path = manifest_name, .data = payload }) catch {};
    }

    // Prune stale hex-digest build directories beyond the kept LRU set.
    var stale: std.ArrayList([]u8) = .empty;

    defer {
        for (stale.items) |name| allocator.free(name);

        stale.deinit(allocator);
    }

    var it = dir.iterate();

    while (it.next(io) catch null) |entry| {
        if (entry.kind != .directory) continue;
        if (!isHexDigest(entry.name)) continue;
        if (containsDigest(entries[0..count], entry.name)) continue;
        try stale.append(allocator, try allocator.dupe(u8, entry.name));
    }

    for (stale.items) |name| {
        dir.deleteTree(io, name) catch {};
    }
}

fn containsDigest(haystack: []const [digest_hex_len]u8, needle: []const u8) bool {
    for (haystack) |*item| {
        if (std.mem.eql(u8, item, needle)) return true;
    }

    return false;
}
