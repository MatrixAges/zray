const std = @import("std");
const State = @import("zxc_state");

test "generated Request reuses an exclusive column and detaches when its capacity is full" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    var state = State{ .arena = &arena };

    defer state.deinit();

    try state.initialize();

    const snapshot = state.value_0;
    var request = state.request();

    defer request.deinit();

    const report = try request.execute(0);

    try std.testing.expectEqual(null, @TypeOf(request).zx.storeClaim(&request));
    try std.testing.expect(report.before != report.first);
    try std.testing.expectEqual(report.first, report.after_write);
    try std.testing.expectEqual(report.first, report.after_append);
    try std.testing.expectEqual(report.first, report.full);
    try std.testing.expect(report.full != report.after_growth);
    try std.testing.expect(report.after_growth != report.after_snapshot);
    try std.testing.expectEqual(@as(u64, 13), report.snapshot_value);
    try std.testing.expectEqual(report.untouched_before, report.untouched_after);
    try std.testing.expectEqual(@as(u64, 11), report.old_first);
    try std.testing.expectEqual(@as(u64, 12), report.old_second);
    try std.testing.expectEqual(@as(u64, 2), report.previous_length);
    try std.testing.expectEqual(report.full_length + 1, state.value_0.items.len);
    try std.testing.expectEqualSlices(u64, &.{ 11, 12 }, snapshot.items);
    try std.testing.expectEqualSlices(u64, &.{ 14, 12 }, state.value_0.items[0..2]);
    for (state.value_0.items[2..]) |value| try std.testing.expectEqual(@as(u64, 13), value);
}
