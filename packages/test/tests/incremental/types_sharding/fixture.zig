const std = @import("std");
const shards = @import("type_shards").type_shards;
const Input = shards.Input;
const Files = @FieldType(Input, "head");
const File = std.meta.Elem(Files);
const Tree = struct { head: Files, functions: Files };
pub const count = 64;
const original_types = @embedFile("fixtures/types.zig");
const original_signatures = @embedFile("fixtures/signatures.zig");
const roots = [_][]const u8{ @embedFile("fixtures/first.zig"), @embedFile("fixtures/second.zig"), @embedFile("fixtures/third.zig") };
pub const Edit = enum { initial, unrelated, transitive, reordered, legacy };

pub fn create(allocator: std.mem.Allocator, edit: Edit, partitions: usize) !Tree {
    const types = switch (edit) {
        .initial, .legacy => original_types,
        .unrelated => try std.mem.replaceOwned(u8, allocator, original_types, "Unrelated = u64", "Unrelated = u32"),
        .transitive => try std.mem.replaceOwned(u8, allocator, original_types, "Weight = u32", "Weight = u16"),
        .reordered => try std.mem.replaceOwned(
            u8,
            allocator,
            original_types,
            "pub const Weight = u32;\npub const Unrelated = u64;",
            "pub const Unrelated = u64;\npub const Weight = u32;",
        ),
    };

    const functions = try allocator.alloc(File, partitions);

    for (functions, 0..) |*file, index| {
        file.* = .{
            .path = try std.fmt.allocPrint(allocator, "part_{d}/root.zig", .{index}),
            .source = if (index < roots.len) roots[index] else @embedFile("fixtures/stable.zig"),
        };
    }

    const head: Files = &.{ .{ .path = "types.zig", .source = types }, .{ .path = "signatures.zig", .source = original_signatures } };

    if (edit == .legacy) return .{ .head = try allocator.dupe(File, head), .functions = functions };

    const RawSource = @FieldType(Input, "types");
    const unrelated_src: []const u8 = if (edit == .unrelated) "pub const Unrelated = u32;" else "pub const Unrelated = u64;";
    const weight_src: []const u8 = if (edit == .transitive) "pub const Weight = u16;" else "pub const Weight = u32;";

    const structured_types: RawSource = .{
        .names = &.{ "CoincidentLayout", "Edge", "NativeValue", "Node", "Unrelated", "Weight", "layouts", "native" },
        .sources = &.{
            "pub const CoincidentLayout = struct { back: ?*const Node };",
            "pub const Edge = struct {\n    back: ?*const Node,\n};",
            "const NativeValue = struct { value: u16 };",
            "pub const Node = struct {\n    next: ?*const Edge,\n    weight: Weight,\n};",
            unrelated_src,
            weight_src,
            "pub const layouts = struct {\n    pub const sample = native.sample;\n};",
            "pub const native = struct {\n    pub const sample = struct {\n        pub const Value = NativeValue;\n    };\n};",
        },
        .exported = &.{ true, true, false, true, true, true, true, true },
        .dep_targets = &.{ 3, 3, 1, 5, 7, 2 },
        .dep_starts = &.{ 0, 1, 2, 2, 4, 4, 4, 5 },
        .dep_counts = &.{ 1, 1, 0, 2, 0, 0, 1, 1 },
    };

    const structured_signatures: RawSource = .{
        .names = &.{ "unused", "used", "zz_abi" },
        .sources = &.{
            "pub const unused = struct {\n    pub const call = fn (zz_abi.Unrelated) void;\n};",
            "pub const used = struct {\n    pub const call = fn (zz_abi.Node) u32;\n};",
            "const zz_abi = @import(\"zxc_abi\");",
        },
        .exported = &.{ true, true, false },
        .dep_targets = &.{ 2, 2 },
        .dep_starts = &.{ 0, 1, 2 },
        .dep_counts = &.{ 1, 1, 0 },
    };

    const published = try shards.executeIn(allocator, .{
        .types = structured_types,
        .signatures = structured_signatures,
        .head = head,
        .functions = functions,
        .partitions = @intCast(partitions),
    }) orelse return error.InvalidShardingResult;

    return .{ .head = published, .functions = functions };
}

pub fn lookup(tree: Tree, path: []const u8) ?[]const u8 {
    for (tree.head) |file| {
        if (std.mem.eql(u8, file.path, path)) return file.source;
    }

    return null;
}

pub fn compare(allocator: std.mem.Allocator) !void {
    const initial = try create(allocator, .initial, count);
    const unrelated = try create(allocator, .unrelated, count);
    const transitive = try create(allocator, .transitive, count);
    const reordered = try create(allocator, .reordered, count);
    const unpartitioned = try create(allocator, .initial, 0);
    var matching: usize = 0;
    var removed: usize = 0;
    var cycles: usize = 0;

    for (initial.head) |file| {
        try std.testing.expectEqualStrings(file.source, lookup(reordered, file.path).?);

        if (std.mem.startsWith(u8, file.path, "types/")) {
            try std.testing.expect(std.mem.startsWith(u8, file.path, "types/abi_"));
            try std.testing.expect(std.mem.endsWith(u8, file.path, ".zig"));
            try std.testing.expectEqual(@as(usize, "types/abi_00_00000000.zig".len), file.path.len);

            const hash_start = "types/abi_00_".len;
            const hash_end = file.path.len - ".zig".len;

            for (file.path[hash_start..hash_end]) |ch| {
                const digit = ch >= '0' and ch <= '9';
                const lower = ch >= 'a' and ch <= 'z';

                try std.testing.expect(digit or lower);
            }

            try std.testing.expectEqualStrings(file.source, lookup(unpartitioned, file.path).?);

            if (lookup(unrelated, file.path)) |contents| {
                try std.testing.expectEqualStrings(file.source, contents);
            } else {
                removed += 1;
            }

            if (std.mem.indexOf(u8, file.source, "pub const Node = struct") != null) {
                cycles += 1;

                try std.testing.expect(std.mem.indexOf(u8, file.source, "pub const Edge = struct") != null);
            }
        }
    }

    for (0..count) |index| {
        const path = try std.fmt.allocPrint(allocator, "part_{d}_abi.zig", .{index});

        if (std.mem.eql(u8, lookup(initial, path).?, lookup(unrelated, path).?)) matching += 1;
    }

    try std.testing.expectEqual(@as(usize, count - 1), matching);
    try std.testing.expectEqual(@as(usize, 1), removed);
    try std.testing.expectEqual(@as(usize, 1), cycles);
    try std.testing.expect(!std.mem.eql(u8, lookup(initial, "part_0/abi.hash").?, lookup(transitive, "part_0/abi.hash").?));
    try std.testing.expectEqualStrings(lookup(initial, "part_1/abi.hash").?, lookup(transitive, "part_1/abi.hash").?);
    try std.testing.expect(std.mem.indexOf(u8, lookup(initial, "part_0/signatures.zig").?, "const unused") == null);
    try std.testing.expect(std.mem.indexOf(u8, lookup(initial, "part_0_abi.zig").?, "Unrelated") == null);
    try compareIsolated(allocator);
}

fn compareIsolated(allocator: std.mem.Allocator) !void {
    const RawSource = @FieldType(Input, "types");

    const head: Files = &.{
        .{
            .path = "root.zig",
            .source =
            \\const abi = @import("zxc_abi");
            \\const sigs = @import("zxc_signatures");
            \\export fn entry(node: abi.Node, call: *const sigs.used.call) u32 {
            \\    return call(node);
            \\}
            ,
        },
        .{ .path = "types.zig", .source = "" },
        .{
            .path = "signatures.zig",
            .source =
            \\pub const used = struct {
            \\    pub const call = fn (zz_abi.Node) u32;
            \\};
            \\const zz_abi = @import("zxc_abi");
            ,
        },
    };

    const functions: Files = &.{.{
        .path = "part_0/root.zig",
        .source =
        \\const abi = @import("zxc_abi");
        \\export fn part(value: abi.PartOnly) u64 {
        \\    return @bitSizeOf(@TypeOf(value));
        \\}
        ,
    }};

    const structured_types: RawSource = .{
        .names = &.{ "DeadUnused", "Node", "PartOnly", "layouts", "native" },
        .sources = &.{
            "pub const DeadUnused = struct { x: u64 };",
            "pub const Node = struct { count: u32 };",
            "pub const PartOnly = struct { tag: u16 };",
            "pub const layouts = struct {};",
            "pub const native = struct {};",
        },
        .exported = &.{ true, true, true, true, true },
        .dep_targets = &.{},
        .dep_starts = &.{ 0, 0, 0, 0, 0 },
        .dep_counts = &.{ 0, 0, 0, 0, 0 },
    };

    const structured_signatures: RawSource = .{
        .names = &.{ "used", "zz_abi" },
        .sources = &.{
            "pub const used = struct {\n    pub const call = fn (zz_abi.Node) u32;\n};",
            "const zz_abi = @import(\"zxc_abi\");",
        },
        .exported = &.{ true, false },
        .dep_targets = &.{1},
        .dep_starts = &.{ 0, 1 },
        .dep_counts = &.{ 1, 0 },
    };

    const published = try shards.executeIn(allocator, .{
        .types = structured_types,
        .signatures = structured_signatures,
        .head = head,
        .functions = functions,
        .partitions = 1,
    }) orelse return error.InvalidShardingResult;

    const tree: Tree = .{ .head = published, .functions = functions };
    const root_facade = lookup(tree, "types.zig").?;

    try std.testing.expect(std.mem.indexOf(u8, root_facade, "Node") != null);
    try std.testing.expect(std.mem.indexOf(u8, root_facade, "PartOnly") == null);
    try std.testing.expect(std.mem.indexOf(u8, root_facade, "DeadUnused") == null);

    var root_shard_hits: usize = 0;
    var part_shard_hits: usize = 0;

    for (published) |file| {
        try std.testing.expect(std.mem.indexOf(u8, file.source, "DeadUnused") == null);

        if (std.mem.startsWith(u8, file.path, "types/abi_00_")) {
            root_shard_hits += 1;

            try std.testing.expect(std.mem.indexOf(u8, file.source, "pub const Node") != null);
            try std.testing.expect(std.mem.indexOf(u8, file.source, "PartOnly") == null);
        } else if (std.mem.startsWith(u8, file.path, "types/abi_")) {
            if (std.mem.indexOf(u8, file.source, "pub const PartOnly") != null) {
                part_shard_hits += 1;
            }
        }
    }

    try std.testing.expectEqual(@as(usize, 1), root_shard_hits);
    try std.testing.expectEqual(@as(usize, 1), part_shard_hits);
}

pub fn write(io: std.Io, allocator: std.mem.Allocator, path: []const u8, tree: Tree) !void {
    const cwd = std.Io.Dir.cwd();
    var destination = try cwd.createDirPathOpen(io, path, .{});

    defer destination.close(io);

    var manifest: std.Io.Writer.Allocating = .init(allocator);

    defer manifest.deinit();

    for ([_]Files{ tree.head, tree.functions }) |section| {
        for (section) |file| {
            if (std.fs.path.dirname(file.path)) |parent| try destination.createDirPath(io, parent);
            try destination.writeFile(io, .{ .sub_path = file.path, .data = file.source });
            try manifest.writer.print("{x:0>16} {s}\n", .{ std.hash.Wyhash.hash(0, file.source), file.path });
        }
    }

    try destination.writeFile(io, .{ .sub_path = ".zxc-files", .data = manifest.written() });
}
