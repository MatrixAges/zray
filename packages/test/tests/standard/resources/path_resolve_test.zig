const std = @import("std");
const allocation_testing = @import("allocation_testing");
const standard = @import("standard");

fn checkPosixResolve(allocator: std.mem.Allocator) !void {
    const resolved = try standard.path_posix.resolve(allocator, &.{
        .cwd = "/workspace/project/sub",
        .paths = &.{ "../a/./b", "c/../d/" },
    });

    defer allocator.free(resolved);

    try std.testing.expectEqualStrings("/workspace/project/a/b/d", resolved);

    const root_only = try standard.path_posix.resolve(allocator, &.{
        .cwd = "/a/b",
        .paths = &.{"../../../.."},
    });

    defer allocator.free(root_only);

    try std.testing.expectEqualStrings("/", root_only);
}

fn checkWin32Resolve(allocator: std.mem.Allocator) !void {
    const resolved = try standard.path_win32.resolve(allocator, &.{
        .cwd = "C:\\work\\sub",
        .paths = &.{ "..\\a\\.\\b", "c\\..\\d\\" },
    });

    defer allocator.free(resolved);

    try std.testing.expectEqualStrings("C:\\work\\a\\b\\d", resolved);

    const unc = try standard.path_win32.resolve(allocator, &.{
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

    const resolved = try standard.path_posix.resolve(allocator, &.{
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
