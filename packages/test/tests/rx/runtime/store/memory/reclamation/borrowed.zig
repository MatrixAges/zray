const std = @import("std");
const allocation_testing = @import("allocation_testing");
const State = @import("zxc_state");
const Fixture = @import("fixture.zig");

fn run(allocator: std.mem.Allocator, count: usize) !void {
    try std.testing.expect(State.can_release_retired);

    var tracked = std.testing.FailingAllocator.init(allocator, .{});
    var fixture = try Fixture.init(tracked.allocator());

    defer fixture.deinit();

    const state = fixture.state;
    const initial = state.value_0;

    for (0..count) |index| {
        {
            var request = state.request();

            defer request.deinit();

            const result = try request.execute(1);

            try std.testing.expectEqualSlices(u64, &.{8}, result.after_left.history);
            try std.testing.expectEqual(@as(u64, @intCast(index + 4)), result.after_left.value);
        }

        try state.tryReleaseRetired();

        const alive = tracked.allocated_bytes - tracked.freed_bytes;

        try std.testing.expect(alive <= 65536);
    }

    try std.testing.expectEqualSlices(u64, &.{8}, initial.history);
    try std.testing.expectEqualSlices(u64, &.{8}, state.value_0.history);
}

test "borrowed structural sharing setter reclaims dead bytes with bounded memory" {
    try run(std.testing.allocator, 1024);
}

test "borrowed structural sharing setter allocation failures" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, run, .{@as(usize, 8)});
}

test "borrowed structural sharing retained regions are freed on State destruction" {
    var debug: std.heap.DebugAllocator(.{ .enable_memory_limit = true }) = .init;

    defer std.testing.expectEqual(.ok, debug.deinit()) catch @panic("leak");

    try run(debug.allocator(), 256);
    try std.testing.expectEqual(@as(usize, 0), debug.total_requested_bytes);
}

test "borrowed structural sharing multi-threaded concurrent readers and writers zero-leak stress" {
    var debug: std.heap.DebugAllocator(.{ .thread_safe = true, .enable_memory_limit = true }) = .init;

    defer std.testing.expectEqual(.ok, debug.deinit()) catch @panic("leak");

    {
        var fixture = try Fixture.init(debug.allocator());

        defer fixture.deinit();

        const state = fixture.state;
        var done: std.atomic.Value(bool) = .init(false);

        const Reader = struct {
            fn entry(s: *State, stop: *std.atomic.Value(bool)) void {
                var last_value: u64 = 0;

                while (!stop.load(.acquire)) {
                    var req = s.request();

                    defer req.deinit();

                    const snap = req.store_0.*;

                    if (snap.value < last_value) @panic("non-monotonic snapshot");

                    last_value = snap.value;

                    if (snap.history.len != 1 or snap.history[0] != 8) @panic("corrupted borrowed history");
                }
            }
        };

        const Writer = struct {
            fn entry(s: *State) void {
                for (0..512) |_| {
                    var req = s.request();

                    defer req.deinit();

                    _ = req.execute(1) catch @panic("writer execute failed");
                }
            }
        };

        var readers: [4]std.Thread = undefined;

        for (&readers) |*t| t.* = try std.Thread.spawn(.{}, Reader.entry, .{ state, &done });

        var writer = try std.Thread.spawn(.{}, Writer.entry, .{state});

        writer.join();
        done.store(true, .release);

        for (&readers) |*t| t.join();

        state.releaseRetired();

        try std.testing.expectEqual(@as(u64, 3 + 512), state.value_0.value);
        try std.testing.expectEqualSlices(u64, &.{8}, state.value_0.history);
    }

    try std.testing.expectEqual(@as(usize, 0), debug.total_requested_bytes);
}
