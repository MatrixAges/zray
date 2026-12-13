const std = @import("std");
const allocation_testing = @import("allocation_testing");
const application = @import("application");
const State = @import("zxc_state");

fn continuity(allocator: std.mem.Allocator) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var state = State{ .arena = &arena };

    defer state.deinit();

    try state.initialize();

    const initial = state.value_0;

    const Saved = struct {
        before_left: u64,
        before_right: u64,
        after_left: u64,
        after_right: u64,
        left_history: []const u64,
        right_history: []const u64,
    };

    var outputs: [3]Saved = undefined;
    const increments = [_]u64{ 1, 7, 2 };

    for (increments, &outputs) |increment, *saved| {
        var request = state.request();

        defer request.deinit();

        const output = try request.execute(increment);

        saved.* = .{
            .before_left = output.before_left.value,
            .before_right = output.before_right.value,
            .after_left = output.after_left.value,
            .after_right = output.after_right.value,
            .left_history = state.value_0.history,
            .right_history = state.value_1.history,
        };
    }

    var total: u64 = 0;

    for (increments, outputs, 0..) |increment, saved, index| {
        try std.testing.expectEqual(3 + total, saved.before_left);
        try std.testing.expectEqual(100 + total, saved.before_right);

        total += increment;

        try std.testing.expectEqual(3 + total, saved.after_left);
        try std.testing.expectEqual(100 + total, saved.after_right);
        try std.testing.expectEqualSlices(u64, &.{9 + @as(u64, @intCast(index))}, saved.left_history);
        try std.testing.expectEqualSlices(u64, &.{51 + @as(u64, @intCast(index))}, saved.right_history);
    }

    try std.testing.expectEqual(@as(u64, 3), initial.value);
    try std.testing.expectEqualSlices(u64, &.{8}, initial.history);
    try std.testing.expectEqual(@as(u64, 13), state.value_0.value);
    try std.testing.expectEqual(@as(u64, 110), state.value_1.value);
}

test "generated Request retains published values and outputs after request destruction" {
    try continuity(std.testing.allocator);
}

test "generated Request continuity releases all failed allocations" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, continuity, .{});
}

test "generated Request empty commit releases its independent arena" {
    var debug: std.heap.DebugAllocator(.{ .enable_memory_limit = true }) = .init;

    defer std.testing.expectEqual(.ok, debug.deinit()) catch @panic("leak");

    var arena = std.heap.ArenaAllocator.init(debug.allocator());

    defer arena.deinit();

    var state = State{ .arena = &arena };

    defer state.deinit();

    try state.initialize();

    const baseline = debug.total_requested_bytes;
    const original = state.value_0;

    {
        var request = state.request();

        defer request.deinit();

        const bytes = try request.arena.allocator().alloc(u8, 8192);

        @memset(bytes, 0x5a);

        try request.commit(.{ .store_0 = null, .store_1 = null });
        try std.testing.expect(debug.total_requested_bytes > baseline);
    }

    try std.testing.expectEqual(baseline, debug.total_requested_bytes);
    try std.testing.expectEqual(original, state.value_0);
}

test "generated Request commits multiple Objects atomically without leaks" {
    var debug: std.heap.DebugAllocator(.{ .enable_memory_limit = true }) = .init;

    defer std.testing.expectEqual(.ok, debug.deinit()) catch @panic("leak");

    {
        var arena = std.heap.ArenaAllocator.init(debug.allocator());

        defer arena.deinit();

        var state = State{ .arena = &arena };

        defer state.deinit();

        try state.initialize();

        const left = state.value_0;
        const right = state.value_1;

        {
            var request = state.request();

            defer request.deinit();

            var candidate_left = left;
            candidate_left.value = 77;
            candidate_left.history = try request.arena.allocator().dupe(u64, &.{770});
            var candidate_right = right;
            candidate_right.value = 88;
            candidate_right.history = try request.arena.allocator().dupe(u64, &.{880});

            try request.commit(.{ .store_0 = candidate_left, .store_1 = candidate_right });
            try std.testing.expectEqual(@as(u64, 77), request.store_0.value);
            try std.testing.expectEqual(@as(u64, 88), request.store_1.value);
        }

        try std.testing.expectEqual(@as(u64, 3), left.value);
        try std.testing.expectEqual(@as(u64, 100), right.value);
        try std.testing.expectEqual(@as(u64, 77), state.value_0.value);
        try std.testing.expectEqual(@as(u64, 88), state.value_1.value);
        try std.testing.expectEqualSlices(u64, &.{770}, state.value_0.history);
        try std.testing.expectEqualSlices(u64, &.{880}, state.value_1.history);
    }

    try std.testing.expectEqual(@as(usize, 0), debug.total_requested_bytes);
}

test "generated State destruction releases committed request arenas" {
    var debug: std.heap.DebugAllocator(.{ .enable_memory_limit = true }) = .init;

    defer std.testing.expectEqual(.ok, debug.deinit()) catch @panic("leak");

    try continuity(debug.allocator());
    try std.testing.expectEqual(@as(usize, 0), debug.total_requested_bytes);
}

test "generated Request isolates two live State instances" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    var other_arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer other_arena.deinit();

    var state = State{ .arena = &arena };
    var other = State{ .arena = &other_arena };

    defer state.deinit();
    defer other.deinit();

    try state.initialize();
    try other.initialize();

    {
        var request = state.request();

        defer request.deinit();

        _ = try request.execute(7);
    }

    try std.testing.expectEqual(@as(u64, 10), state.value_0.value);
    try std.testing.expectEqual(@as(u64, 3), other.value_0.value);
    try std.testing.expectEqual(@as(u64, 100), other.value_1.value);
}

test "generated overlapping Request lifetimes observe current committed slots" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    var state = State{ .arena = &arena };

    defer state.deinit();

    try state.initialize();

    var first_after_value: u64 = 0;

    {
        var first = state.request();
        var second = state.request();

        defer first.deinit();
        defer second.deinit();

        const first_output = try first.execute(1);
        first_after_value = first_output.after_left.value;

        const next = try second.execute(2);

        try std.testing.expectEqual(@as(u64, 4), next.before_left.value);
        try std.testing.expectEqual(@as(u64, 101), next.before_right.value);
    }

    try std.testing.expectEqual(@as(u64, 4), first_after_value);
    try std.testing.expectEqual(@as(u64, 6), state.value_0.value);
    try std.testing.expectEqual(@as(u64, 103), state.value_1.value);
}

test "generated Request finite write sequence retains earliest snapshot" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    var state = State{ .arena = &arena };

    defer state.deinit();

    try state.initialize();

    const original = state.value_0;

    for (0..32) |index| {
        var request = state.request();

        defer request.deinit();

        const result = try request.execute(1);

        try std.testing.expectEqual(4 + @as(u64, @intCast(index)), result.after_left.value);
        try std.testing.expectEqualSlices(u64, &.{9 + @as(u64, @intCast(index))}, result.after_left.history);
    }

    try std.testing.expectEqual(@as(u64, 3), original.value);
    try std.testing.expectEqualSlices(u64, &.{8}, original.history);
    try std.testing.expectEqual(@as(u64, 35), state.value_0.value);
}

test "generated concurrent Request snapshots observe atomic multi-slice PublishedRoot commits" {
    var debug: std.heap.DebugAllocator(.{ .enable_memory_limit = true }) = .init;

    defer std.testing.expectEqual(.ok, debug.deinit()) catch @panic("leak");

    {
        var arena = std.heap.ArenaAllocator.init(debug.allocator());

        defer arena.deinit();

        var state = State{ .arena = &arena };

        defer state.deinit();

        try state.initialize();

        var done: std.atomic.Value(bool) = .init(false);

        const Reader = struct {
            fn entry(s: *State, stop: *std.atomic.Value(bool)) void {
                while (!stop.load(.acquire)) {
                    var req = s.request();

                    defer req.deinit();

                    const left = req.store_0.*;
                    const right = req.store_1.*;

                    if (left.value == 3 and right.value == 100) continue;
                    if (right.value != left.value * 10) @panic("torn multi-slice root snapshot");
                    if (left.history.len != 1 or left.history[0] != left.value) @panic("corrupted left slice snapshot");
                    if (right.history.len != 1 or right.history[0] != right.value) @panic("corrupted right slice snapshot");
                }
            }
        };

        const Writer = struct {
            fn entry(s: *State) void {
                var k: u64 = 10;

                while (k < 2010) : (k += 1) {
                    var req = s.request();

                    defer req.deinit();

                    const h0 = req.arena.allocator().dupe(u64, &.{k}) catch @panic("oom h0");
                    const h1 = req.arena.allocator().dupe(u64, &.{k * 10}) catch @panic("oom h1");

                    req.commit(.{
                        .store_0 = .{ .value = k, .history = h0 },
                        .store_1 = .{ .value = k * 10, .history = h1 },
                    }) catch @panic("writer multi-slice commit failed");
                }
            }
        };

        var reader = try std.Thread.spawn(.{}, Reader.entry, .{ &state, &done });
        var writer = try std.Thread.spawn(.{}, Writer.entry, .{&state});

        writer.join();
        done.store(true, .release);
        reader.join();
        state.releaseRetired();

        try std.testing.expectEqual(@as(u64, 2009), state.value_0.value);
        try std.testing.expectEqual(@as(u64, 20090), state.value_1.value);
        try std.testing.expectEqualSlices(u64, &.{2009}, state.value_0.history);
        try std.testing.expectEqualSlices(u64, &.{20090}, state.value_1.history);
    }

    try std.testing.expectEqual(@as(usize, 0), debug.total_requested_bytes);
}
