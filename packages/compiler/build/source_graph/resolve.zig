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

    if (std.mem.startsWith(u8, path, "@/")) {
        const tail = path[2..];

        if (tail.len == 0 or tail[0] == '/' or std.mem.indexOfScalar(u8, tail, '\\') != null) return null;

        const normalized = try std.fs.path.resolvePosix(allocator, &.{ "", tail });

        defer allocator.free(normalized);

        if (std.mem.eql(u8, normalized, ".") or std.mem.eql(u8, normalized, "..") or std.mem.startsWith(u8, normalized, "../")) return null;

        const prefix = aliasPrefix(graph.prefixes, from);

        if (prefix.len == 0) return candidate(allocator, graph, normalized, kind);

        const target = try std.mem.concat(allocator, u8, &.{ prefix, normalized });

        defer allocator.free(target);

        return candidate(allocator, graph, target, kind);
    }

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

fn aliasPrefix(prefixes: []const []const u8, from: []const u8) []const u8 {
    var best: []const u8 = "";

    for (prefixes) |prefix| {
        if (prefix.len > best.len and std.mem.startsWith(u8, from, prefix)) best = prefix;
    }

    return best;
}
