const std = @import("std");
const options = @import("cache_identity_test_options");

fn resolveOptionPath(allocator: std.mem.Allocator, path: []const u8) ![]u8 {
    if (std.fs.path.isAbsolute(path)) return allocator.dupe(u8, path);

    return std.fs.path.resolve(allocator, &.{ options.base, path });
}

fn runCacheIdentity(allocator: std.mem.Allocator, tool_path: []const u8, out_dir: []const u8, extra_args: []const []const u8) !std.process.RunResult {
    var argv: std.ArrayList([]const u8) = .empty;

    defer argv.deinit(allocator);

    try argv.append(allocator, tool_path);
    try argv.append(allocator, out_dir);
    try argv.appendSlice(allocator, extra_args);

    return std.process.run(allocator, std.testing.io, .{
        .argv = argv.items,
        .timeout = .{ .duration = .{ .raw = .fromSeconds(30), .clock = .awake } },
    });
}

fn readDigest(allocator: std.mem.Allocator, path: []const u8) ![32]u8 {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, path, allocator, .limited(64));

    defer allocator.free(bytes);

    try std.testing.expectEqual(@as(usize, 32), bytes.len);

    return bytes[0..32].*;
}

fn formatExpectedAssembly(allocator: std.mem.Allocator, digest: [32]u8) ![]u8 {
    var bytes: std.Io.Writer.Allocating = .init(allocator);

    defer bytes.deinit();

    for (digest, 0..) |byte, index| {
        try bytes.writer.print("{s}{d}", .{ if (index == 0) "" else ", ", byte });
    }

    return std.fmt.allocPrint(allocator, ".section __TEXT,__const\n.globl _zxc_cache_identity\n_zxc_cache_identity:\n.byte {s}\n", .{bytes.written()});
}

test "cache_identity configures full std/src tree, std metadata, and pkgs/index.json without allowlist" {
    var has_std_modules = false;
    var has_std_interfaces = false;
    var has_std_src = false;
    var has_pkgs_index = false;

    for (options.inputs) |entry| {
        if (std.mem.eql(u8, entry, "file:std/modules.json")) has_std_modules = true;
        if (std.mem.eql(u8, entry, "directory:std/interfaces")) has_std_interfaces = true;
        if (std.mem.eql(u8, entry, "directory:std/src")) has_std_src = true;
        if (std.mem.eql(u8, entry, "file:pkgs/index.json")) has_pkgs_index = true;
        try std.testing.expect(!std.mem.startsWith(u8, entry, "directory:std/src/"));
    }

    try std.testing.expect(has_std_modules);
    try std.testing.expect(has_std_interfaces);
    try std.testing.expect(has_std_src);
    try std.testing.expect(has_pkgs_index);
}

test "cache_identity build step hashes full workspace including all std/src files and pkgs/index.json" {
    const allocator = std.testing.allocator;
    const digest_path = try resolveOptionPath(allocator, options.digest);
    const assembly_path = try resolveOptionPath(allocator, options.assembly);

    defer {
        allocator.free(digest_path);
        allocator.free(assembly_path);
    }

    const digest = try readDigest(allocator, digest_path);
    const assembly = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, assembly_path, allocator, .limited(4096));

    defer allocator.free(assembly);

    const expected_assembly = try formatExpectedAssembly(allocator, digest);

    defer allocator.free(expected_assembly);

    try std.testing.expectEqualStrings(expected_assembly, assembly);
}

test "cache_identity digest changes on edits to previously unhashed std/src files, new stdlib modules, and pkgs/index.json" {
    const allocator = std.testing.allocator;
    const tool_path = try resolveOptionPath(allocator, options.tool);

    defer allocator.free(tool_path);

    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    const root_path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(root_path);

    try tmp.dir.createDirPath(std.testing.io, "std/src/bytes");
    try tmp.dir.createDirPath(std.testing.io, "std/src/json");
    try tmp.dir.createDirPath(std.testing.io, "pkgs");
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "std/src/bytes/slice.zx", .data = "export const version = 1\n" });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "std/src/json/parser.zx", .data = "export const version = 1\n" });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "std/src/root.zig", .data = "pub const version: u32 = 1;\n" });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "pkgs/index.json", .data = "{\"packages\":[]}\n" });

    const std_src_path = try std.fs.path.join(allocator, &.{ root_path, "std", "src" });
    const pkgs_index_path = try std.fs.path.join(allocator, &.{ root_path, "pkgs", "index.json" });
    const out_path = try std.fs.path.join(allocator, &.{ root_path, "out" });
    const digest_path = try std.fs.path.join(allocator, &.{ out_path, "digest.bin" });
    const assembly_path = try std.fs.path.join(allocator, &.{ out_path, "cache_identity.s" });

    defer {
        allocator.free(std_src_path);
        allocator.free(pkgs_index_path);
        allocator.free(out_path);
        allocator.free(digest_path);
        allocator.free(assembly_path);
    }

    const args = [_][]const u8{
        "directory", "std/src",         std_src_path,
        "file",      "pkgs/index.json", pkgs_index_path,
    };

    // Baseline digest
    {
        const res = try runCacheIdentity(allocator, tool_path, out_path, &args);

        defer {
            allocator.free(res.stdout);
            allocator.free(res.stderr);
        }

        try std.testing.expect(res.term == .exited and res.term.exited == 0);
    }
    const baseline = try readDigest(allocator, digest_path);
    // Deterministic repeat run
    {
        const res = try runCacheIdentity(allocator, tool_path, out_path, &args);

        defer {
            allocator.free(res.stdout);
            allocator.free(res.stderr);
        }

        try std.testing.expect(res.term == .exited and res.term.exited == 0);
    }

    try std.testing.expectEqualSlices(u8, &baseline, &(try readDigest(allocator, digest_path)));

    // 1. Edit previously unhashed stdlib module (std/src/json/parser.zx)
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "std/src/json/parser.zx", .data = "export const version = 2\n" });

    {
        const res = try runCacheIdentity(allocator, tool_path, out_path, &args);

        defer {
            allocator.free(res.stdout);
            allocator.free(res.stderr);
        }

        try std.testing.expect(res.term == .exited and res.term.exited == 0);
    }

    const after_json_edit = try readDigest(allocator, digest_path);

    try std.testing.expect(!std.mem.eql(u8, &baseline, &after_json_edit));

    // 2. Edit previously unhashed root stdlib file (std/src/root.zig)
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "std/src/root.zig", .data = "pub const version: u32 = 2;\n" });

    {
        const res = try runCacheIdentity(allocator, tool_path, out_path, &args);

        defer {
            allocator.free(res.stdout);
            allocator.free(res.stderr);
        }

        try std.testing.expect(res.term == .exited and res.term.exited == 0);
    }

    const after_root_edit = try readDigest(allocator, digest_path);

    try std.testing.expect(!std.mem.eql(u8, &after_json_edit, &after_root_edit));

    // 3. Add a brand new stdlib module under std/src/
    try tmp.dir.createDirPath(std.testing.io, "std/src/new_module");
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "std/src/new_module/index.zx", .data = "export const ok = true\n" });

    {
        const res = try runCacheIdentity(allocator, tool_path, out_path, &args);

        defer {
            allocator.free(res.stdout);
            allocator.free(res.stderr);
        }

        try std.testing.expect(res.term == .exited and res.term.exited == 0);
    }

    const after_new_module = try readDigest(allocator, digest_path);

    try std.testing.expect(!std.mem.eql(u8, &after_root_edit, &after_new_module));

    // 4. Edit packages/pkgs/index.json
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "pkgs/index.json", .data = "{\"packages\":[\"demo\"]}\n" });

    {
        const res = try runCacheIdentity(allocator, tool_path, out_path, &args);

        defer {
            allocator.free(res.stdout);
            allocator.free(res.stderr);
        }

        try std.testing.expect(res.term == .exited and res.term.exited == 0);
    }

    const after_index_edit = try readDigest(allocator, digest_path);

    try std.testing.expect(!std.mem.eql(u8, &after_new_module, &after_index_edit));

    const assembly = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, assembly_path, allocator, .limited(4096));

    defer allocator.free(assembly);

    const expected_assembly = try formatExpectedAssembly(allocator, after_index_edit);

    defer allocator.free(expected_assembly);

    try std.testing.expectEqualStrings(expected_assembly, assembly);
}

test "cache_identity rejects non-regular files in directory inputs" {
    const allocator = std.testing.allocator;
    const tool_path = try resolveOptionPath(allocator, options.tool);

    defer allocator.free(tool_path);

    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    const root_path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(root_path);

    try tmp.dir.createDirPath(std.testing.io, "tree");
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "tree/regular.zx", .data = "export const a = 1\n" });
    try tmp.dir.symLink(std.testing.io, "regular.zx", "tree/link.zx", .{});

    const tree_path = try std.fs.path.join(allocator, &.{ root_path, "tree" });
    const out_path = try std.fs.path.join(allocator, &.{ root_path, "out" });

    defer {
        allocator.free(tree_path);
        allocator.free(out_path);
    }

    const res = try runCacheIdentity(allocator, tool_path, out_path, &.{ "directory", "std/src", tree_path });

    defer {
        allocator.free(res.stdout);
        allocator.free(res.stderr);
    }

    try std.testing.expect(res.term != .exited or res.term.exited != 0);
    try std.testing.expect(std.mem.indexOf(u8, res.stderr, "UnsupportedSourceFile") != null);
}
