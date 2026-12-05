const std = @import("std");
const zx = @import("zx");
const parallel = zx.parallel;

test "chase-lev deque: single-thread LIFO pushBottom and popBottom" {
    var deque: parallel.Deque(usize, 8) = .{};

    try std.testing.expect(deque.isEmpty());
    try std.testing.expectEqual(@as(?usize, null), deque.popBottom());

    for (0..8) |i| {
        try std.testing.expect(deque.pushBottom(i));
    }

    try std.testing.expectEqual(@as(usize, 8), deque.len());
    try std.testing.expect(!deque.pushBottom(99));

    var expected: usize = 8;

    while (expected > 0) {
        expected -= 1;

        try std.testing.expectEqual(@as(?usize, expected), deque.popBottom());
    }

    try std.testing.expect(deque.isEmpty());
    try std.testing.expectEqual(@as(?usize, null), deque.popBottom());
}

test "chase-lev deque: single-thread FIFO stealTop and wrap-around" {
    var deque: parallel.Deque(usize, 4) = .{};

    for (0..4) |i| {
        try std.testing.expect(deque.pushBottom(i + 10));
    }

    try std.testing.expectEqual(@as(?usize, 10), deque.steal());
    try std.testing.expectEqual(@as(?usize, 11), deque.steal());
    try std.testing.expectEqual(@as(?usize, 13), deque.popBottom());
    // Push again across wrap-around boundary.
    try std.testing.expect(deque.pushBottom(20));
    try std.testing.expect(deque.pushBottom(21));
    try std.testing.expect(deque.pushBottom(22));
    try std.testing.expect(!deque.pushBottom(23));
    try std.testing.expectEqual(@as(?usize, 12), deque.steal());
    try std.testing.expectEqual(@as(?usize, 20), deque.steal());
    try std.testing.expectEqual(@as(?usize, 21), deque.steal());
    try std.testing.expectEqual(@as(?usize, 22), deque.steal());
    try std.testing.expectEqual(@as(?usize, null), deque.steal());
}

test "chase-lev deque: concurrent owner and multiple thieves execute every item exactly once" {
    const total_items: usize = 4096;
    const thief_count: usize = 4;

    const State = struct {
        deque: parallel.Deque(usize, 64) = .{},
        counts: [total_items]std.atomic.Value(u32) = @splat(.init(0)),
        done_pushing: std.atomic.Value(bool) = .init(false),
        consumed: std.atomic.Value(usize) = .init(0),
    };

    var state: State = .{};

    const thiefFn = struct {
        fn run(s: *State) void {
            while (true) {
                switch (s.deque.stealTop()) {
                    .item => |idx| {
                        _ = s.counts[idx].fetchAdd(1, .monotonic);
                        _ = s.consumed.fetchAdd(1, .release);
                    },
                    .retry => std.atomic.spinLoopHint(),
                    .empty => {
                        if (s.done_pushing.load(.acquire) and s.deque.isEmpty()) break;

                        std.Thread.yield() catch {};
                    },
                }
            }
        }
    }.run;

    var threads: [thief_count]std.Thread = undefined;

    for (&threads) |*t| {
        t.* = try std.Thread.spawn(.{}, thiefFn, .{&state});
    }

    // Owner pushes all items, intermittently popping from bottom to exercise last-element CAS races.
    var next_item: usize = 0;

    while (next_item < total_items) {
        if (state.deque.pushBottom(next_item)) {
            next_item += 1;

            if ((next_item & 3) == 0) {
                if (state.deque.popBottom()) |idx| {
                    _ = state.counts[idx].fetchAdd(1, .monotonic);
                    _ = state.consumed.fetchAdd(1, .release);
                }
            }
        } else {
            if (state.deque.popBottom()) |idx| {
                _ = state.counts[idx].fetchAdd(1, .monotonic);
                _ = state.consumed.fetchAdd(1, .release);
            } else {
                std.Thread.yield() catch {};
            }
        }
    }

    state.done_pushing.store(true, .release);

    while (state.deque.popBottom()) |idx| {
        _ = state.counts[idx].fetchAdd(1, .monotonic);
        _ = state.consumed.fetchAdd(1, .release);
    }

    for (threads) |t| t.join();
    try std.testing.expectEqual(total_items, state.consumed.load(.acquire));

    for (0..total_items) |i| {
        try std.testing.expectEqual(@as(u32, 1), state.counts[i].load(.monotonic));
    }
}

test "parallel.spread and parallel.runTasks execute all work cleanly including nested spreads" {
    const item_count: usize = 2048;

    const TaskContext = struct {
        seen: [item_count]std.atomic.Value(u32) = @splat(.init(0)),
        fn run(self: *@This(), idx: usize) void {
            _ = self.seen[idx].fetchAdd(1, .monotonic);
        }
    };

    var task_ctx: TaskContext = .{};

    parallel.runTasks(TaskContext, &task_ctx, TaskContext.run, item_count);

    for (0..item_count) |i| {
        try std.testing.expectEqual(@as(u32, 1), task_ctx.seen[i].load(.monotonic));
    }

    // Exercise parallel.spread with nested spread inside participants.
    const SpreadContext = struct {
        cursor: std.atomic.Value(usize) = .init(0),
        total: std.atomic.Value(usize) = .init(0),
        fn run(self: *@This(), _: usize) void {
            while (true) {
                const idx = self.cursor.fetchAdd(1, .monotonic);

                if (idx >= 64) break;

                const Inner = struct {
                    sum: std.atomic.Value(usize) = .init(0),
                    fn step(inner: *@This(), _: usize) void {
                        _ = inner.sum.fetchAdd(1, .monotonic);
                    }
                };

                var inner: Inner = .{};
                const inner_workers: usize = 2;

                parallel.spread(Inner, &inner, Inner.step, inner_workers);

                // At least participant 0 runs; accumulate total work.
                _ = self.total.fetchAdd(if (inner.sum.load(.acquire) >= 1) 1 else 0, .monotonic);
            }
        }
    };

    var spread_ctx: SpreadContext = .{};

    parallel.spread(SpreadContext, &spread_ctx, SpreadContext.run, @min(parallel.width(), 4));

    try std.testing.expectEqual(@as(usize, 64), spread_ctx.total.load(.acquire));
}
