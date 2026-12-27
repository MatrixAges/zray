const std = @import("std");
const scan = @import("scan.zig");

pub fn find(allocator: std.mem.Allocator, graph: anytype, from: []const u8, ref: scan.Reference) !?[]const u8 {
    return findWithLocalPrefixes(allocator, graph, from, ref, &.{});
}

pub fn findWithLocalPrefixes(allocator: std.mem.Allocator, graph: anytype, from: []const u8, ref: scan.Reference, local_prefixes: []const scan.LocalPrefix) !?[]const u8 {
    const effective = (try expandLocal(allocator, ref.path, local_prefixes)) orelse ref.path;

    defer if (effective.ptr != ref.path.ptr) allocator.free(effective);

    if (try lookup(allocator, graph, from, effective, ref.kind)) |path| return path;
    if (ref.kind != .call) return null;

    const last = std.fs.path.basenamePosix(effective);
    const dot = std.mem.findScalarLast(u8, last, '.') orelse return null;

    if (dot == 0 or dot + 1 == last.len) return null;

    return lookup(allocator, graph, from, effective[0 .. effective.len - last.len + dot], .call);
}

fn expandLocal(allocator: std.mem.Allocator, path: []const u8, local_prefixes: []const scan.LocalPrefix) !?[]const u8 {
    if (local_prefixes.len == 0 or path.len < 3 or path[0] != '@') return null;

    const slash = std.mem.indexOfScalar(u8, path, '/') orelse return null;

    if (slash < 2 or slash + 1 >= path.len) return null;

    const name = path[1..slash];
    const tail = path[slash + 1 ..];

    for (local_prefixes) |p| {
        if (!std.mem.eql(u8, p.name, name)) continue;

        const target = std.mem.trimEnd(u8, p.target, "/");

        if (target.len == 0 or std.mem.eql(u8, target, ".")) return try allocator.dupe(u8, tail);

        return try std.fmt.allocPrint(allocator, "{s}/{s}", .{ target, tail });
    }

    return null;
}

fn lookup(allocator: std.mem.Allocator, graph: anytype, from: []const u8, path: []const u8, kind: scan.Kind) !?[]const u8 {
    if (kind != .template) {
        if (graph.aliases.get(path)) |entry| return graph.files.getKey(entry);
    }

    if (std.mem.startsWith(u8, path, "@/")) {
        return rootRelative(allocator, graph, from, path[2..], kind);
    }

    if (path.len >= 2 and path[0] == '@' and path[1] != '/') {
        return lookupNamedPrefix(allocator, graph, from, path, kind);
    }

    if (path.len >= 3 and path[0] == '.' and path[1] == '.' and path[2] >= '0' and path[2] <= '9') {
        return lookupNumericParent(allocator, graph, from, path, kind);
    }

    if (path.len >= 1 and path[0] == '^') {
        return lookupAncestorAnchor(allocator, graph, from, path, kind);
    }

    const dirname = std.fs.path.dirnamePosix(from) orelse "";
    const relative = try std.fs.path.resolvePosix(allocator, &.{ dirname, path });

    defer allocator.free(relative);

    if (try candidate(allocator, graph, relative, kind)) |key| return key;
    if (std.mem.startsWith(u8, path, ".") or kind == .template) return null;

    return candidate(allocator, graph, path, kind);
}

fn rootRelative(allocator: std.mem.Allocator, graph: anytype, from: []const u8, tail: []const u8, kind: scan.Kind) !?[]const u8 {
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

fn lookupNamedPrefix(allocator: std.mem.Allocator, graph: anytype, from: []const u8, path: []const u8, kind: scan.Kind) !?[]const u8 {
    const GraphType = if (@typeInfo(@TypeOf(graph)) == .pointer) std.meta.Child(@TypeOf(graph)) else @TypeOf(graph);

    if (!@hasField(GraphType, "path_prefixes")) return null;

    const slash = std.mem.indexOfScalar(u8, path, '/') orelse return null;

    if (slash < 2 or slash + 1 >= path.len) return null;

    const key = path[0..slash];
    const tail = path[slash + 1 ..];

    for (key[1..]) |c| {
        const valid = (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '_' or c == '-';

        if (!valid) return null;
    }

    for (graph.path_prefixes) |p| {
        if (!std.mem.eql(u8, p.name, key)) continue;

        const target = std.mem.trimEnd(u8, p.target, "/");

        const joined = if (target.len == 0 or std.mem.eql(u8, target, "."))
            try allocator.dupe(u8, tail)
        else
            try std.fmt.allocPrint(allocator, "{s}/{s}", .{ target, tail });

        defer allocator.free(joined);

        return rootRelative(allocator, graph, from, joined, kind);
    }

    return null;
}

fn relativeDirSegments(allocator: std.mem.Allocator, graph: anytype, from: []const u8) ![]const []const u8 {
    const prefix = aliasPrefix(graph.prefixes, from);
    const rel_from = if (prefix.len != 0 and std.mem.startsWith(u8, from, prefix)) from[prefix.len..] else from;
    const rel_dir = std.fs.path.dirnamePosix(rel_from) orelse "";
    var segs: std.ArrayList([]const u8) = .empty;
    var iter = std.mem.splitScalar(u8, rel_dir, '/');

    while (iter.next()) |seg| {
        if (seg.len != 0 and !std.mem.eql(u8, seg, ".")) try segs.append(allocator, seg);
    }

    return segs.toOwnedSlice(allocator);
}

fn lookupNumericParent(allocator: std.mem.Allocator, graph: anytype, from: []const u8, path: []const u8, kind: scan.Kind) !?[]const u8 {
    const slash = std.mem.indexOfScalar(u8, path, '/') orelse return null;
    const digits = path[2..slash];

    if (digits.len == 0 or digits[0] == '0') return null;

    var level: usize = 0;

    for (digits) |c| {
        if (c < '0' or c > '9') return null;

        level = level * 10 + (c - '0');

        if (level > 64) return null;
    }

    if (level == 0) return null;

    const tail = path[slash + 1 ..];

    if (tail.len == 0 or tail[0] == '/' or std.mem.indexOfScalar(u8, tail, '\\') != null or std.mem.indexOf(u8, tail, "//") != null) return null;

    var seg_iter = std.mem.splitScalar(u8, tail, '/');

    while (seg_iter.next()) |seg| {
        if (std.mem.eql(u8, seg, ".") or std.mem.eql(u8, seg, "..")) return null;
    }

    const dir_segs = try relativeDirSegments(allocator, graph, from);

    defer allocator.free(dir_segs);

    if (level > dir_segs.len) return null;

    const keep = dir_segs[0 .. dir_segs.len - level];

    const joined = if (keep.len == 0)
        try allocator.dupe(u8, tail)

    else blk: {
        const head = try std.mem.join(allocator, "/", keep);

        defer allocator.free(head);

        break :blk try std.fmt.allocPrint(allocator, "{s}/{s}", .{ head, tail });
    };

    defer allocator.free(joined);

    return rootRelative(allocator, graph, from, joined, kind);
}

fn lookupAncestorAnchor(allocator: std.mem.Allocator, graph: anytype, from: []const u8, path: []const u8, kind: scan.Kind) !?[]const u8 {
    const body = path[1..];

    if (body.len == 0 or std.mem.indexOfScalar(u8, body, '\\') != null) return null;

    var segs: std.ArrayList([]const u8) = .empty;

    defer segs.deinit(allocator);

    var seg_iter = std.mem.splitScalar(u8, body, '/');

    while (seg_iter.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, ".") or std.mem.eql(u8, seg, "..")) return null;
        try segs.append(allocator, seg);
    }

    if (segs.items.len < 2) return null;

    const dir_segs = try relativeDirSegments(allocator, graph, from);

    defer allocator.free(dir_segs);

    var k: usize = @min(segs.items.len - 1, dir_segs.len);

    while (k > 0) : (k -= 1) {
        var count: usize = 0;
        var end_idx: usize = 0;
        var start: usize = 0;

        while (start + k <= dir_segs.len) : (start += 1) {
            var eq = true;

            for (0..k) |offset| {
                if (!std.mem.eql(u8, dir_segs[start + offset], segs.items[offset])) {
                    eq = false;

                    break;
                }
            }

            if (eq) {
                count += 1;
                end_idx = start + k;
            }
        }

        if (count == 0) continue;
        if (count >= 2) return null;

        const prefix_part = try std.mem.join(allocator, "/", dir_segs[0..end_idx]);

        defer allocator.free(prefix_part);

        const suffix_part = try std.mem.join(allocator, "/", segs.items[k..]);

        defer allocator.free(suffix_part);

        const joined = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ prefix_part, suffix_part });

        defer allocator.free(joined);

        return rootRelative(allocator, graph, from, joined, kind);
    }

    return null;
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
