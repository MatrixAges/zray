const std = @import("std");
const program = @import("program");

fn runCase(input: struct { base: u32, items: []const u32, use_add: bool, present: bool }, expected: struct { total: u32, last_id: ?u32, tag: u32, kind_tag: u32, list_sum: u32 }) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const raw = try program.execute(&arena, &.{
        .base = input.base,
        .items = input.items,
        .use_add = input.use_add,
        .present = input.present,
    });

    const out = if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;

    try std.testing.expectEqual(expected.total, out.total);
    try std.testing.expectEqual(expected.last_id, out.last_id);
    try std.testing.expectEqual(expected.tag, out.tag);
    try std.testing.expectEqual(expected.kind_tag, out.kind_tag);
    try std.testing.expectEqual(expected.list_sum, out.list_sum);
}

test "unboxed single-scalar wrappers execute with present optional and empty list" {
    try runCase(.{ .base = 5, .items = &.{}, .use_add = false, .present = true }, .{ .total = 9, .last_id = 8, .tag = 15, .kind_tag = 2, .list_sum = 0 });
}

test "unboxed single-scalar wrappers execute with null optional and populated list" {
    try runCase(.{ .base = 10, .items = &.{ 3, 5, 7 }, .use_add = true, .present = false }, .{ .total = 14, .last_id = null, .tag = 20, .kind_tag = 3, .list_sum = 18 });
}

test "unboxed single-scalar wrappers preserve zero base values" {
    try runCase(.{ .base = 0, .items = &.{0}, .use_add = false, .present = false }, .{ .total = 4, .last_id = null, .tag = 10, .kind_tag = 2, .list_sum = 1 });
}
