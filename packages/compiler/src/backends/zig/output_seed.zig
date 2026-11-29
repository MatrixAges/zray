const std = @import("std");
const zx = @import("zx");
const model = @import("output.zig");

pub fn readManifest(allocator: std.mem.Allocator, text: []const u8) !model.ManifestEntries {
    const count = std.mem.countScalar(u8, text, '\n') + 1;
    const paths = try allocator.alloc([]const u8, count);
    const hashes = try allocator.alloc(u64, count);
    var lines = std.mem.splitScalar(u8, text, '\n');
    var length: usize = 0;

    while (lines.next()) |line| {
        if (line.len < 18) continue;

        paths[length] = line[17..];
        hashes[length] = try std.fmt.parseInt(u64, line[0..16], 16);
        length += 1;
    }

    return .{ .paths = paths[0..length], .hashes = hashes[0..length] };
}

pub fn writeManifest(out: *std.Io.Writer, paths: []const []const u8, hashes: []const u64) !void {
    for (paths, hashes) |path, hash| try out.print("{x:0>16} {s}\n", .{ hash, path });
}

pub fn changes(allocator: std.mem.Allocator, input: model.Input) std.mem.Allocator.Error!model.Selection {
    var aligned = input.present and input.paths.len == input.previous_paths.len;
    var by_path: ?zx.bytes.Map(u64) = null;
    var selected: std.ArrayList(u32) = try .initCapacity(allocator, input.paths.len);

    for (input.paths, input.hashes, 0..) |path, hash, position| {
        if (input.present) {
            const before = if (position < input.previous_paths.len and zx.bytes.equal(input.previous_paths[position], path)) input.previous_hashes[position] else found: {
                aligned = false;

                if (by_path == null) {
                    var index: zx.bytes.Map(u64) = .empty;

                    try index.ensureTotalCapacity(allocator, @intCast(input.previous_paths.len));
                    for (input.previous_paths, input.previous_hashes) |previous_path, value| index.putAssumeCapacity(previous_path, value);

                    by_path = index;
                }

                break :found by_path.?.get(path);
            };

            if (before == hash) continue;
        }

        selected.appendAssumeCapacity(@intCast(position));
    }

    return .{ .changed = selected.items, .aligned = aligned };
}

pub fn wanted(allocator: std.mem.Allocator, paths: []const []const u8) std.mem.Allocator.Error!zx.bytes.Map(void) {
    var index: zx.bytes.Map(void) = .empty;

    try index.ensureTotalCapacity(allocator, @intCast(paths.len));
    for (paths) |path| index.putAssumeCapacity(path, {});

    return index;
}

pub fn parents(allocator: std.mem.Allocator, paths: []const []const u8, changed: []const u32) std.mem.Allocator.Error![]const []const u8 {
    var index: zx.bytes.Map(void) = .empty;
    var result: std.ArrayList([]const u8) = .empty;

    defer index.deinit(allocator);

    for (changed) |row| {
        const parent = std.fs.path.dirname(paths[row]) orelse continue;

        if (!(try index.getOrPut(allocator, parent)).found_existing) try result.append(allocator, parent);
    }

    return result.items;
}
