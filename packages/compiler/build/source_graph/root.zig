const std = @import("std");
const scan = @import("scan.zig");
const resolve = @import("resolve.zig");
const manifest = @import("../generation_manifest.zig");
pub const Input = struct { relative: []const u8, path: std.Build.LazyPath, absolute: []const u8 };
const Files = std.StringHashMapUnmanaged(File);
const File = struct { input: Input, source: ?[]const u8 = null };

pub const Graph = struct {
    files: Files = .empty,
    aliases: std.StringHashMapUnmanaged([]const u8) = .empty,
    prefixes: []const []const u8 = &.{},
    path_prefixes: []const manifest.Prefix = &.{},
    pub fn index(b: *std.Build, roots: []const manifest.Root, tracked: []const []const Input) !Graph {
        return indexWithPrefixes(b, roots, tracked, &.{});
    }
    pub fn indexWithPrefixes(b: *std.Build, roots: []const manifest.Root, tracked: []const []const Input, path_prefixes: []const manifest.Prefix) !Graph {
        var graph: Graph = .{ .path_prefixes = path_prefixes };
        var prefixes: std.ArrayList([]const u8) = .empty;

        for (roots, tracked) |root, inputs| {
            const trimmed = std.mem.trimEnd(u8, root.alias_root orelse root.prefix, "/\\");

            if (trimmed.len != 0) {
                const normalized = try std.mem.concat(b.allocator, u8, &.{ trimmed, "/" });

                std.mem.replaceScalar(u8, normalized, std.fs.path.sep, '/');

                try prefixes.append(b.allocator, normalized);
            }

            for (inputs) |input| {
                const key = try std.mem.concat(b.allocator, u8, &.{ root.prefix, input.relative });

                std.mem.replaceScalar(u8, key, std.fs.path.sep, '/');

                try graph.files.put(b.allocator, key, .{ .input = input });
            }
        }

        graph.prefixes = try prefixes.toOwnedSlice(b.allocator);

        return graph;
    }
    pub fn add(graph: *Graph, b: *std.Build, run: *std.Build.Step.Run, entries: []const @import("../entries.zig").Entry) !void {
        var queue: std.StringArrayHashMapUnmanaged(void) = .empty;

        defer queue.deinit(b.allocator);

        for (entries) |entry| try queue.put(b.allocator, entry.path, {});

        var row: usize = 0;

        while (row < queue.count()) : (row += 1) {
            const path = queue.keys()[row];
            const file = graph.files.getPtr(path) orelse std.debug.panic("missing bootstrap entry: {s}", .{path});

            run.addFileInput(file.input.path);

            const source = file.source orelse try scan.read(b, file.input.absolute, file.input.path);

            file.source = source;
            const local_prefixes = try scan.scanLocalPrefixes(b.allocator, source);
            var scanner = scan.Scanner{ .remaining = source };

            while (scanner.next()) |ref| if (try resolve.findWithLocalPrefixes(b.allocator, graph, path, ref, local_prefixes)) |key| try queue.put(b.allocator, key, {});
        }
    }
};
