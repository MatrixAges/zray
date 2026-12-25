const std = @import("std");
const Memo = @import("compiler").function_analysis.Uniqueness.Memo;

test "streamed memo matches save across sparse chunks" {
    var memo = Memo.init(std.testing.allocator, true);

    defer memo.deinit();

    for (0..513) |i| {
        try memo.planned.keys.append(std.testing.allocator, @bitCast(@as(u256, i)));
        try memo.planned.values.append(std.testing.allocator, .{ .flags = &.{}, .renewals = .{}, .transfers = &.{0x123456789abcdef0}, .used = i % 512 == 0 });
    }

    const saved = try memo.save(memo.arena.allocator());
    const measured = try memo.measure();
    var out = std.Io.Writer.fixed(try memo.arena.allocator().alloc(u8, @intCast(measured.total_bytes)));

    try memo.writePayload(&out, measured);
    try std.testing.expectEqual(measured.total_bytes, saved.len);
    try std.testing.expectEqualSlices(u8, saved, out.buffered());
}
