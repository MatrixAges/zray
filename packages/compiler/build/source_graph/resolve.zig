const std = @import("std");
const scan = @import("scan.zig");

pub fn find(allocator: std.mem.Allocator, graph: anytype, from: []const u8, ref: scan.Reference) !?[]const u8 {
    if (try lookup(allocator, graph, from, ref.path, ref.kind)) |path| return path;
    if (ref.kind != .call) return null;

    const last = std.fs.path.basenamePosix(ref.path);
    const dot = std.mem.findScalarLast(u8, last, '.') orelse return null;

    if (dot == 0 or dot + 1 == last.len) return null;

    return lookup(allocator, graph, from, ref.path[0 .. ref.path.len - last.len + dot], .call);
}

fn lookup(allocator: std.mem.Allocator, graph: anytype, from: []const u8, path: []const u8, kind: scan.Kind) !?[]const u8 {
    if (kind != .template) {
        if (graph.aliases.get(path)) |entry| return graph.files.getKey(entry);
    }

    const dirname = std.fs.path.dirnamePosix(from) orelse "";

    if (std.mem.startsWith(u8, path, "@/")) return candidate(allocator, graph, path[2..], kind);

    const relative = try std.fs.path.resolvePosix(allocator, &.{ dirname, path });

    defer allocator.free(relative);

    if (try candidate(allocator, graph, relative, kind)) |key| return key;
    if (std.mem.startsWith(u8, path, ".") or kind == .template) return null;

    return candidate(allocator, graph, path, kind);
}

fn candidate(allocator: std.mem.Allocator, graph: anytype, path: []const u8, kind: scan.Kind) !?[]const u8 {
    if (graph.files.getKey(path)) |key| return key;

    const suffixes: []const []const u8 = switch (kind) {
        .template => &.{".tpl"},
        .module => &.{ ".rx", "/index.rx", ".zx", "/index.zx" },
        .source, .call => &.{ ".zx", "/index.zx", ".d.zx", ".rx", "/index.rx" },
    };

    for (suffixes) |suffix| {
        const key = try std.mem.concat(allocator, u8, &.{ path, suffix });

        defer allocator.free(key);

        if (graph.files.getKey(key)) |found| return found;
    }

    return null;
}
