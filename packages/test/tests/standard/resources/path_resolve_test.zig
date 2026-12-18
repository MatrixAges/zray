const std = @import("std");
const allocation_testing = @import("allocation_testing");
const path_internal = @import("path_internal");

const PathApi = struct {
    pub const Parts = struct {
        root: []const u8,
        dir: []const u8,
        base: []const u8,
        ext: []const u8,
        name: []const u8,
    };
    pub const resolve = struct {
        pub const Input = struct {
            cwd: []const u8,
            paths: []const []const u8,
        };
    };
    pub const relative = struct {
        pub const Input = struct {
            cwd: []const u8,
            from: []const u8,
            to: []const u8,
        };
    };
};

const PathPosix = path_internal.Module(false, PathApi);
const PathWin32 = path_internal.Module(true, PathApi);

fn checkPosixResolve(allocator: std.mem.Allocator) !void {
    const resolved = try PathPosix.resolve(allocator, .{
        .cwd = "/workspace/project/sub",
        .paths = &.{ "../a/./b", "c/../d/" },
    });

    defer allocator.free(resolved);

    try std.testing.expectEqualStrings("/workspace/project/a/b/d", resolved);

    const root_only = try PathPosix.resolve(allocator, .{
        .cwd = "/a/b",
        .paths = &.{"../../../.."},
    });

    defer allocator.free(root_only);

    try std.testing.expectEqualStrings("/", root_only);
}

fn checkWin32Resolve(allocator: std.mem.Allocator) !void {
    const resolved = try PathWin32.resolve(allocator, .{
        .cwd = "C:\\work\\sub",
        .paths = &.{ "..\\a\\.\\b", "c\\..\\d\\" },
    });

    defer allocator.free(resolved);

    try std.testing.expectEqualStrings("C:\\work\\a\\b\\d", resolved);

    const unc = try PathWin32.resolve(allocator, .{
        .cwd = "C:\\work",
        .paths = &.{ "//server//share/a/b", ".." },
    });

    defer allocator.free(unc);

    try std.testing.expectEqualStrings("\\\\server\\share\\a", unc);
}

fn checkDeepSegmentsOverflow(allocator: std.mem.Allocator) !void {
    // Exceeds the 64-segment stack capacity to exercise heap overflow and pop fallback.
    var parts: [80][]const u8 = undefined;

    for (&parts) |*slot| slot.* = "d";

    const resolved = try PathPosix.resolve(allocator, .{
        .cwd = "/root",
        .paths = &parts,
    });

    defer allocator.free(resolved);

    try std.testing.expect(std.mem.startsWith(u8, resolved, "/root/d/d/"));
    try std.testing.expectEqual(@as(usize, "/root".len + 80 * 2), resolved.len);
}

test "path resolve handles POSIX Win32 UNC and >64 segment overflow across allocation failures" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkPosixResolve, .{});
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkWin32Resolve, .{});
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkDeepSegmentsOverflow, .{});
}

test "dual-platform internal path operations handle POSIX and Win32 styles" {
    const allocator = std.testing.allocator;

    try std.testing.expect(PathPosix.isAbsolute("/a/b"));
    try std.testing.expect(!PathPosix.isAbsolute("C:\\a\\b"));
    try std.testing.expect(PathWin32.isAbsolute("C:\\a\\b"));
    try std.testing.expect(PathWin32.isAbsolute("\\\\server\\share\\a"));
    try std.testing.expectEqualStrings("file.txt", PathPosix.basename("/a/b/file.txt"));
    try std.testing.expectEqualStrings("file.txt", PathWin32.basename("C:\\a\\b\\file.txt"));
    try std.testing.expectEqualStrings(".txt", PathWin32.extname("C:\\a\\file.txt"));
    try std.testing.expectEqualStrings("/a/b", PathPosix.dirname("/a/b/file.txt"));
    try std.testing.expectEqualStrings("C:\\a\\b", PathWin32.dirname("C:\\a\\b\\file.txt"));

    const p_parts = try PathPosix.parse(allocator, "/a/b/file.tar.gz");
    const p_fmt = try PathPosix.format(allocator, p_parts);

    defer allocator.free(p_fmt);

    try std.testing.expectEqualStrings("file.tar", p_parts.name);
    try std.testing.expectEqualStrings("/a/b/file.tar.gz", p_fmt);

    const w_parts = try PathWin32.parse(allocator, "C:\\a\\b\\file.txt");
    const w_fmt = try PathWin32.format(allocator, w_parts);

    defer allocator.free(w_fmt);

    try std.testing.expectEqualStrings("C:\\", w_parts.root);
    try std.testing.expectEqualStrings("C:\\a\\b\\file.txt", w_fmt);

    const p_rel = try PathPosix.relative(allocator, .{
        .cwd = "/work/base",
        .from = "a/b",
        .to = "a/c/d",
    });

    defer allocator.free(p_rel);

    try std.testing.expectEqualStrings("../c/d", p_rel);

    const w_rel = try PathWin32.relative(allocator, .{
        .cwd = "C:\\work",
        .from = "C:\\AΣ",
        .to = "C:\\aς\\leaf",
    });

    defer allocator.free(w_rel);

    try std.testing.expectEqualStrings("leaf", w_rel);

    const p_norm = try PathPosix.normalize(allocator, "/a//b/../c/");

    defer allocator.free(p_norm);

    try std.testing.expectEqualStrings("/a/c/", p_norm);

    const w_join = try PathWin32.join(allocator, &.{ "C:\\a", "b", "..", "c.txt" });

    defer allocator.free(w_join);

    try std.testing.expectEqualStrings("C:\\a\\c.txt", w_join);
}
