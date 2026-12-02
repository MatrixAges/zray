const std = @import("std");
const allocation_testing = @import("allocation_testing");
const application = @import("application");
const State = @import("zxc_state");
const Input = std.meta.Child(application.Input);
const defaults: Input = .{ .loop = false, .count = 0, .publish_first = false, .snapshot = false, .repeat = false, .index = 0 };

test "prepared Store edits execute in source order and replace only row descriptors" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    var state: State = .{ .arena = &arena };

    defer state.deinit();

    try state.initialize();

    var reader = state.request();

    defer reader.deinit();

    var input = defaults;

    input.snapshot = true;

    const before = (try reader.execute(&input)).table.?;
    const original = state.value_0;
    var writer = state.request();

    defer writer.deinit();

    try std.testing.expectEqual(@as(u64, 11), (try writer.execute(&defaults)).result);

    const after = state.value_0;

    try std.testing.expectEqualSlices(u64, &.{ 44, 66 }, after.first);
    try std.testing.expectEqualSlices(u64, &.{77}, after.second);
    try std.testing.expectEqualSlices(bool, &.{true}, after.rows[0]);
    try std.testing.expectEqual(original.rows[1].ptr, after.rows[0].ptr);
    try std.testing.expectEqual(original.rows[1].ptr, after.rows[1].ptr);
    try std.testing.expectEqual(original.buffer.ptr, after.buffer.ptr);
    try std.testing.expectEqualSlices(u64, &.{11}, before.first);
    try std.testing.expectEqualSlices(u64, &.{22}, before.second);
    try std.testing.expectEqualSlices(bool, &.{false}, before.rows[0]);
}

test "a failed second column edit preserves a successful preceding publication" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    var state: State = .{ .arena = &arena };

    defer state.deinit();

    try state.initialize();

    var request = state.request();

    defer request.deinit();

    var input = defaults;

    input.publish_first = true;
    input.index = 1;

    try std.testing.expectError(error.IndexOutOfBounds, request.execute(&input));
    try std.testing.expectEqualSlices(u64, &.{ 11, 7 }, state.value_0.first);
    try std.testing.expectEqualSlices(u64, &.{22}, state.value_0.second);
    try std.testing.expectEqualSlices(bool, &.{false}, state.value_0.rows[0]);

    const previous = state.value_0;
    const region = state.retained;

    input.publish_first = false;

    try std.testing.expectError(error.IndexOutOfBounds, request.execute(&input));
    try std.testing.expectEqual(previous, state.value_0);
    try std.testing.expectEqual(region, state.retained);

    _ = try request.execute(&defaults);

    try std.testing.expectEqualSlices(u64, &.{ 44, 7, 66 }, state.value_0.first);
}

test "sequential prepared commits reuse every claimed column in one execution" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    var state: State = .{ .arena = &arena };

    defer state.deinit();

    try state.initialize();

    var request = state.request();

    defer request.deinit();

    var input = defaults;

    input.repeat = true;

    try std.testing.expectEqual(@as(u64, 44), (try request.execute(&input)).result);
    try std.testing.expectEqualSlices(u64, &.{ 44, 66, 66 }, state.value_0.first);
    try std.testing.expectEqualSlices(u64, &.{77}, state.value_0.second);
    try std.testing.expectEqualSlices(bool, &.{true}, state.value_0.rows[0]);
}

test "a buffered Store loop keeps a live snapshot and handles zero iterations and growth" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    var state: State = .{ .arena = &arena };

    defer state.deinit();

    try state.initialize();

    var reader = state.request();

    defer reader.deinit();

    var input = defaults;

    input.snapshot = true;

    const before = (try reader.execute(&input)).table.?;
    var writer = state.request();

    defer writer.deinit();

    input.snapshot = false;
    input.loop = true;
    const initial = state.value_0;

    try std.testing.expectEqual(@as(u64, 0), (try writer.execute(&input)).result);
    try std.testing.expectEqual(initial.buffer.ptr, state.value_0.buffer.ptr);
    try std.testing.expectEqual(initial.buffer.len, state.value_0.buffer.len);

    input.count = 128;

    try std.testing.expectEqual(@as(u64, 257), (try writer.execute(&input)).result);
    try std.testing.expectEqual(@as(usize, 129), state.value_0.buffer.len);

    for (state.value_0.buffer, 0..) |entry, index| {
        try std.testing.expectEqual(@as(u64, @intCast(2 * index + 1)), entry.value);
    }

    try std.testing.expectEqual(@as(usize, 1), before.buffer.len);
    try std.testing.expectEqual(@as(u64, 1), before.buffer[0].value);
}

fn allocationFailure(allocator: std.mem.Allocator) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var state: State = .{ .arena = &arena };

    defer state.deinit();

    try state.initialize();

    const before = state.value_0;
    const region = state.retained;
    var request = state.request();

    defer request.deinit();

    const outcome = request.execute(&defaults);

    if (state.value_0 == before) {
        try std.testing.expectEqual(region, state.retained);
        try std.testing.expectEqualSlices(u64, &.{11}, before.first);
        try std.testing.expectEqualSlices(u64, &.{22}, before.second);
        try std.testing.expectEqualSlices(bool, &.{false}, before.rows[0]);
    } else {
        try std.testing.expectEqualSlices(u64, &.{ 44, 66 }, state.value_0.first);
        try std.testing.expectEqualSlices(u64, &.{77}, state.value_0.second);
        try std.testing.expectEqualSlices(bool, &.{true}, state.value_0.rows[0]);
    }

    _ = try outcome;
}

test "allocation failures never leave a partially published Store edit" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, allocationFailure, .{});
}
