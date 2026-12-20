const std = @import("std");
const allocation_testing = @import("allocation_testing");
const string = @import("string_zx");

fn expectSubSlice(parent: []const u8, child: []const u8) !void {
    const parent_start = @intFromPtr(parent.ptr);
    const parent_end = parent_start + parent.len;
    const child_start = @intFromPtr(child.ptr);
    const child_end = child_start + child.len;

    try std.testing.expect(child_start >= parent_start);
    try std.testing.expect(child_end <= parent_end);
}

test "string trim family returns zero-copy UTF-8-safe sub-slices" {
    const input = " \t\r\n你好 🌿\x0b\x0c ";
    const trimmed = string.trim(input);
    const started = string.trimStart(input);
    const ended = string.trimEnd(input);

    try std.testing.expectEqualStrings("你好 🌿", trimmed);
    try std.testing.expectEqualStrings("你好 🌿\x0b\x0c ", started);
    try std.testing.expectEqualStrings(" \t\r\n你好 🌿", ended);
    try expectSubSlice(input, trimmed);
    try expectSubSlice(input, started);
    try expectSubSlice(input, ended);
    try std.testing.expectEqualStrings("", string.trim(" \t\r\n"));
    try std.testing.expectEqualStrings("", string.trim(""));
}

test "string startsWith endsWith and indexOf handle ASCII UTF-8 and boundaries" {
    const input = "prefix-你好-suffix";

    try std.testing.expect(string.startsWith(input, ""));
    try std.testing.expect(string.startsWith(input, "prefix-"));
    try std.testing.expect(!string.startsWith(input, "suffix"));
    try std.testing.expect(string.endsWith(input, ""));
    try std.testing.expect(string.endsWith(input, "-suffix"));
    try std.testing.expect(!string.endsWith(input, "prefix"));
    try std.testing.expectEqual(@as(?u64, 0), string.indexOf(input, ""));
    try std.testing.expectEqual(@as(?u64, 7), string.indexOf(input, "你好"));
    try std.testing.expectEqual(@as(?u64, null), string.indexOf(input, "missing"));
}

test "string split and lines borrow input slices and release allocations on OOM" {
    try std.testing.expectError(error.EmptyPattern, string.split(std.testing.allocator, "a,b", ""));
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkSplitAndLines, .{});
}

fn checkSplitAndLines(allocator: std.mem.Allocator) !void {
    const csv = "alpha,,你好,";
    const parts = try string.split(allocator, csv, ",");

    defer allocator.free(parts);

    try std.testing.expectEqual(@as(usize, 4), parts.len);
    try std.testing.expectEqualStrings("alpha", parts[0]);
    try std.testing.expectEqualStrings("", parts[1]);
    try std.testing.expectEqualStrings("你好", parts[2]);
    try std.testing.expectEqualStrings("", parts[3]);
    for (parts) |part| try expectSubSlice(csv, part);

    const single = try string.split(allocator, "unchanged", "::");

    defer allocator.free(single);

    try std.testing.expectEqual(@as(usize, 1), single.len);
    try std.testing.expect(string.sameStorage("unchanged", single[0]));

    const text = "first\r\nsecond\nthird\rfourth\r\n";
    const result = try string.lines(allocator, text);

    defer allocator.free(result);

    try std.testing.expectEqual(@as(usize, 4), result.len);
    try std.testing.expectEqualStrings("first", result[0]);
    try std.testing.expectEqualStrings("second", result[1]);
    try std.testing.expectEqualStrings("third\rfourth", result[2]);
    try std.testing.expectEqualStrings("", result[3]);
    for (result) |line| try expectSubSlice(text, line);
}
