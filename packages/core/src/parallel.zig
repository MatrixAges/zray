//! Lock-free Chase-Lev work-stealing thread pool shared by every parallel loop of the compiler.
//! Workers start on first use and sleep on a futex between loops, so a resident compiler starts them
//! once instead of once per loop. Loops may run concurrently or nested from different threads:
//! each worker owns a lock-free Chase-Lev deque (owner LIFO push/pop, thief FIFO steal) backed by
//! a lock-free MPMC injector ring for external submissions, with caller work-helping to prevent
//! deadlock under nested or saturated spreads.
const std = @import("std");
const cache_line = std.atomic.cache_line;
const max_workers = 64;
const local_deque_capacity = 256;
const injector_capacity = 1024;

/// Bounded lock-free Chase-Lev work-stealing deque (Lê et al. 2013 weak-memory-model ordering).
/// Single owner calls `pushBottom` / `popBottom` (LIFO); any number of thieves call `stealTop` (FIFO).
pub fn Deque(comptime T: type, comptime capacity: usize) type {
    comptime {
        std.debug.assert(capacity > 0 and (capacity & (capacity - 1)) == 0);
    }

    const mask: usize = capacity - 1;

    return struct {
        const Self = @This();

        pub const StealResult = union(enum) {
            item: T,
            empty,
            retry,
        };

        top: std.atomic.Value(isize) align(cache_line) = .init(0),
        bottom: std.atomic.Value(isize) align(cache_line) = .init(0),
        buffer: [capacity]T = undefined,
        /// Pushes an item onto the bottom of the deque. Owner thread only.
        /// Returns `false` if the deque is full.
        pub fn pushBottom(self: *Self, item: T) bool {
            const b = self.bottom.load(.monotonic);
            const t = self.top.load(.acquire);

            if (b - t >= @as(isize, capacity)) return false;

            self.buffer[@as(usize, @intCast(b)) & mask] = item;
            self.bottom.store(b + 1, .release);

            return true;
        }
        /// Pops an item from the bottom of the deque (LIFO). Owner thread only.
        pub fn popBottom(self: *Self) ?T {
            const b = self.bottom.load(.monotonic) - 1;

            // SeqCst store followed by SeqCst load prevents ARM64/weak-memory reordering
            // between decrementing `bottom` and reading `top` (Lê et al. 2013).
            self.bottom.store(b, .seq_cst);

            const t = self.top.load(.seq_cst);

            if (t <= b) {
                const item = self.buffer[@as(usize, @intCast(b)) & mask];

                if (t == b) {
                    const won = self.top.cmpxchgStrong(t, t + 1, .seq_cst, .monotonic) == null;

                    self.bottom.store(b + 1, .monotonic);

                    return if (won) item else null;
                }

                return item;
            }

            self.bottom.store(b + 1, .monotonic);

            return null;
        }
        /// Attempts to steal the oldest item from the top of the deque (FIFO). Safe from any thread.
        pub fn stealTop(self: *Self) StealResult {
            const t = self.top.load(.seq_cst);
            const b = self.bottom.load(.acquire);

            if (t < b) {
                const item = self.buffer[@as(usize, @intCast(t)) & mask];

                if (self.top.cmpxchgStrong(t, t + 1, .seq_cst, .monotonic) == null) {
                    return .{ .item = item };
                }

                return .retry;
            }

            return .empty;
        }
        /// Steals an item from the top of the deque, spinning past transient CAS contention.
        pub fn steal(self: *Self) ?T {
            while (true) {
                switch (self.stealTop()) {
                    .item => |item| return item,
                    .empty => return null,
                    .retry => std.atomic.spinLoopHint(),
                }
            }
        }
        /// Approximate number of items currently stored in the deque.
        pub fn len(self: *const Self) usize {
            const b = self.bottom.load(.monotonic);
            const t = self.top.load(.monotonic);

            return if (b > t) @intCast(b - t) else 0;
        }

        pub fn isEmpty(self: *const Self) bool {
            return self.len() == 0;
        }
    };
}

/// Bounded lock-free MPMC ring buffer (Vyukov) used for external thread task injection.
fn Injector(comptime T: type, comptime capacity: usize) type {
    comptime {
        std.debug.assert(capacity > 0 and (capacity & (capacity - 1)) == 0);
    }

    const mask: usize = capacity - 1;

    const Slot = struct {
        sequence: std.atomic.Value(usize),
        data: T = undefined,
    };

    return struct {
        const Self = @This();

        slots: [capacity]Slot,
        enqueue_pos: std.atomic.Value(usize) align(cache_line) = .init(0),
        dequeue_pos: std.atomic.Value(usize) align(cache_line) = .init(0),
        pub fn init() Self {
            @setEvalBranchQuota(capacity * 4);

            var self: Self = .{ .slots = undefined };

            for (&self.slots, 0..) |*slot, i| {
                slot.* = .{ .sequence = .init(i) };
            }

            return self;
        }
        pub fn tryPush(self: *Self, item: T) bool {
            var pos = self.enqueue_pos.load(.monotonic);

            while (true) {
                const slot = &self.slots[pos & mask];
                const seq = slot.sequence.load(.acquire);
                const diff: isize = @as(isize, @bitCast(seq)) - @as(isize, @bitCast(pos));

                if (diff == 0) {
                    if (self.enqueue_pos.cmpxchgWeak(pos, pos +% 1, .monotonic, .monotonic)) |actual| {
                        pos = actual;
                    } else {
                        slot.data = item;

                        slot.sequence.store(pos +% 1, .release);

                        return true;
                    }
                } else if (diff < 0) {
                    return false;
                } else {
                    pos = self.enqueue_pos.load(.monotonic);
                }
            }
        }
        pub fn tryPop(self: *Self) ?T {
            var pos = self.dequeue_pos.load(.monotonic);

            while (true) {
                const slot = &self.slots[pos & mask];
                const seq = slot.sequence.load(.acquire);
                const diff: isize = @as(isize, @bitCast(seq)) - @as(isize, @bitCast(pos +% 1));

                if (diff == 0) {
                    if (self.dequeue_pos.cmpxchgWeak(pos, pos +% 1, .monotonic, .monotonic)) |actual| {
                        pos = actual;
                    } else {
                        const item = slot.data;

                        slot.sequence.store(pos +% capacity, .release);

                        return item;
                    }
                } else if (diff < 0) {
                    return null;
                } else {
                    pos = self.dequeue_pos.load(.monotonic);
                }
            }
        }
    };
}

/// One parallel job waiting for its tasks to complete; lives on its caller's stack until every
/// enqueued task has finished.
const Job = struct {
    context: *anyopaque,
    run: *const fn (*anyopaque, usize) void,
    finished: std.atomic.Value(u32) = .init(0),
};

const Task = struct {
    job: *Job,
    participant: usize,
};

const Worker = struct {
    deque: Deque(Task, local_deque_capacity) align(cache_line) = .{},
};

var workers: [max_workers]Worker = @splat(.{});
var injector: Injector(Task, injector_capacity) = .init();
var worker_count: std.atomic.Value(usize) = .init(0);
var signal: std.atomic.Value(u32) align(cache_line) = .init(0);
var state: std.atomic.Value(enum(u8) { idle, starting, started }) = .init(.idle);
threadlocal var current_worker_id: ?usize = null;

/// The most participants a spread can have: one per core (bounded by pool capacity).
pub fn width() usize {
    return @min(@max(std.Thread.getCpuCount() catch 1, 1), max_workers);
}

fn makeJob(comptime Context: type, context: *Context, comptime run: fn (*Context, usize) void) Job {
    return .{
        .context = context,
        .run = struct {
            fn erased(erased_context: *anyopaque, participant: usize) void {
                run(@ptrCast(@alignCast(erased_context)), participant);
            }
        }.erased,
    };
}

/// Calls `run(context, participant)` on up to `wanted` threads at once, the calling thread as
/// participant 0, and returns once every participant call has returned.
pub fn spread(comptime Context: type, context: *Context, comptime run: fn (*Context, usize) void, wanted: usize) void {
    const participants = @min(wanted, width());

    if (participants <= 1) return run(context, 0);

    start();

    var job = makeJob(Context, context, run);
    var enqueued: u32 = 0;

    for (1..participants) |participant| {
        if (submit(.{ .job = &job, .participant = participant })) {
            enqueued += 1;
        } else {
            run(context, participant);
        }
    }

    if (enqueued > 0) wake(enqueued);

    run(context, 0);
    waitForJob(&job, enqueued);
}

/// Executes `run(context, task_index)` for every `task_index` in `0..task_count` exactly once
/// across the work-stealing pool, returning once all tasks have completed.
pub fn runTasks(comptime Context: type, context: *Context, comptime run: fn (*Context, usize) void, task_count: usize) void {
    if (task_count == 0) return;

    if (task_count == 1 or width() <= 1) {
        for (0..task_count) |index| run(context, index);

        return;
    }

    start();

    var job = makeJob(Context, context, run);
    var enqueued: u32 = 0;

    // Submit tasks 1..task_count to the work-stealing pool; execute overflow inline on caller.
    for (1..task_count) |index| {
        if (submit(.{ .job = &job, .participant = index })) {
            enqueued += 1;
        } else {
            run(context, index);
        }
    }

    if (enqueued > 0) wake(@min(enqueued, @as(u32, @intCast(width()))));

    run(context, 0);
    waitForJob(&job, enqueued);
}

fn submit(task: Task) bool {
    if (current_worker_id) |id| {
        if (workers[id].deque.pushBottom(task)) return true;
    }

    return injector.tryPush(task);
}

fn waitForJob(job: *Job, expected: u32) void {
    if (expected == 0) return;

    const id = current_worker_id;
    var steal_cursor: usize = if (id) |w| w +% 1 else 0;

    while (true) {
        const done = job.finished.load(.acquire);

        if (done == expected) return;

        // Help execute pending work to prevent nested-spread deadlock and eliminate tail latency.
        if (takeTask(id, &steal_cursor)) |task| {
            executeTask(task);

            continue;
        }

        const refreshed = job.finished.load(.acquire);

        if (refreshed == expected) return;

        io().futexWaitUncancelable(u32, &job.finished.raw, refreshed);
    }
}

fn start() void {
    if (state.load(.acquire) == .started) return;

    if (state.cmpxchgStrong(.idle, .starting, .acquire, .monotonic) == null) {
        const target = width() -| 1;
        var spawned: usize = 0;

        for (0..target) |id| {
            const thread = std.Thread.spawn(.{}, work, .{id}) catch break;

            thread.detach();

            spawned += 1;
        }

        worker_count.store(spawned, .release);
        state.store(.started, .release);

        return;
    }

    while (state.load(.acquire) == .starting) std.atomic.spinLoopHint();
}

fn wake(count: usize) void {
    _ = signal.fetchAdd(1, .seq_cst);

    io().futexWake(u32, &signal.raw, @intCast(@min(count, std.math.maxInt(u32))));
}

fn executeTask(task: Task) void {
    task.job.run(task.job.context, task.participant);

    _ = task.job.finished.fetchAdd(1, .release);

    io().futexWake(u32, &task.job.finished.raw, 1);
}

fn takeTask(self_id: ?usize, steal_cursor: *usize) ?Task {
    // 1. Local LIFO pop for best cache locality.
    if (self_id) |id| {
        if (workers[id].deque.popBottom()) |task| return task;
    }

    // 2. Global lock-free injector ring.
    if (injector.tryPop()) |task| {
        // Pull one extra task into local deque when running on a worker so siblings can steal.
        if (self_id) |id| {
            if (workers[id].deque.len() < local_deque_capacity) {
                if (injector.tryPop()) |extra| {
                    const pushed = workers[id].deque.pushBottom(extra);

                    std.debug.assert(pushed);
                }
            }
        }

        return task;
    }

    // 3. FIFO work-stealing from sibling worker deques.
    const count = worker_count.load(.acquire);

    if (count == 0) return null;

    const start_idx = steal_cursor.* % count;

    for (0..count) |offset| {
        const victim = (start_idx + offset) % count;

        if (self_id != null and victim == self_id.?) continue;

        switch (workers[victim].deque.stealTop()) {
            .item => |task| {
                steal_cursor.* = (victim + 1) % count;

                return task;
            },
            .retry => {
                // Retry once immediately on contention before moving to the next victim.
                if (workers[victim].deque.steal()) |task| {
                    steal_cursor.* = (victim + 1) % count;

                    return task;
                }
            },
            .empty => {},
        }
    }

    steal_cursor.* = (start_idx + 1) % count;

    return null;
}

fn work(id: usize) void {
    current_worker_id = id;

    var steal_cursor: usize = id +% 1;

    while (true) {
        if (takeTask(id, &steal_cursor)) |task| {
            executeTask(task);

            continue;
        }

        // Snapshot signal BEFORE final scan to prevent lost wakeups.
        const seen = signal.load(.seq_cst);

        if (takeTask(id, &steal_cursor)) |task| {
            executeTask(task);

            continue;
        }

        if (signal.load(.acquire) == seen) {
            io().futexWaitUncancelable(u32, &signal.raw, seen);
        }
    }
}

/// Waiting needs no event loop: the futex of the threaded implementation blocks the calling thread itself.
fn io() std.Io {
    return std.Io.Threaded.global_single_threaded.io();
}
