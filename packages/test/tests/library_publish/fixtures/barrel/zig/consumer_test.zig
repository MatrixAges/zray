const std = @import("std");
const barrel = @import("barrel");
const math = @import("math");

test "named-only multi-symbol barrel exposes types, constants, and functions without default entry" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const allocator = arena.allocator();

    try std.testing.expect(!@hasDecl(barrel, "execute"));
    try std.testing.expect(!@hasDecl(barrel, "Input"));
    try std.testing.expect(!@hasDecl(math, "execute"));
    try std.testing.expect(!@hasDecl(math, "Input"));
    try std.testing.expectEqual(@as(u32, 10), barrel.default_bias);
    try std.testing.expectEqual(@as(u32, 10), barrel.@"zx.constants".default_bias);
    try std.testing.expectEqual(@as(u32, 10), math.default_bias);
    try std.testing.expectEqual(@as(u32, 10), math.@"zx.constants".default_bias);

    const pair: std.meta.Child(barrel.Pair) = .{ .left = 4, .right = 9 };

    try std.testing.expectEqual(@as(u32, 13), try barrel.add(allocator, &pair));
    try std.testing.expectEqual(@as(u32, 13), try math.add(allocator, &pair));
    try std.testing.expectEqual(@as(u32, 42), try barrel.scale(allocator, &.{ .@"0" = 6, .@"1" = 7 }));
    try std.testing.expectEqual(@as(u32, 42), try barrel.increment(allocator, 41));
    try std.testing.expectEqual(false, try barrel.negate(allocator, true));
    try std.testing.expectEqual(true, try barrel.negate(allocator, false));
}

test "named-only barrel exposes value-ABI entry when generated" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const allocator = arena.allocator();

    try std.testing.expect(@hasDecl(barrel, "appendBias"));
    try std.testing.expect(@hasDecl(barrel, "appendBiasValue"));
    try std.testing.expect(@hasDecl(math, "appendBiasValue"));

    const batch: std.meta.Child(barrel.Batch) = .{ .items = &.{ 1, 2 }, .bias = 7 };
    const appended = try barrel.appendBias(allocator, &batch);

    try std.testing.expectEqualSlices(u32, &.{ 1, 2, 7 }, appended.items);
    try std.testing.expectEqual(@as(u32, 7), appended.bias);

    const State = @typeInfo(@TypeOf(barrel.appendBiasValue)).@"fn".param_types[1].?;
    const List = @FieldType(State, "items");
    const items = List.fromSlice(&.{ 3, 4 }, 0);

    try std.testing.expectEqual(@as(usize, 0), items.cap);

    const value_out = try barrel.appendBiasValue(allocator, .{
        .items = items,
        .bias = 9,
        .zx_origin = null,
    });

    try std.testing.expectEqualSlices(u32, &.{ 3, 4, 9 }, value_out.items.view());
    try std.testing.expect(value_out.items.cap >= value_out.items.len);
    try std.testing.expectEqual(@as(u32, 9), value_out.bias);
}
