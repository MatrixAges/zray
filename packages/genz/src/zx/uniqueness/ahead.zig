const std = @import("std");
const Growth = @import("row_output.zig").Growth;
const Memo = @import("memo.zig");
const Slots = @import("slots.zig");
const Summaries = @import("summaries.zig");
const Bodies = @import("program/bodies.zig");
const compute = @import("program/visits.zig").Analysis;
const BodyRows = @import("memo.zig").BodyRows;
const Error = std.mem.Allocator.Error;
const Self = @This();
const default_backing = std.heap.page_allocator;

/// Body analyses run ahead of the worklist on background threads. The worklist visits one body at a time, and a visit
/// may weaken what later visits read, so background threads analyze the next bodies of the queue against the summaries
/// as they stand while the worklist goes on, and each result lists the summary levels it read. A visit uses the result
/// only if every level it read still holds: the analysis reads nothing else that changes, so it would read the same
/// levels and reach the same result again, which keeps every result and the order of the worklist those of visiting
/// one body at a time. A body that calls itself reads what its own visit changes, so it is never analyzed ahead.
pool: *Pool,
slots: Slots,
summaries: *Summaries,
bodies: *const Bodies,
/// Where each body's analysis ahead stands; a background thread owns the body while it runs.
states: []u32,
in_ring: []std.atomic.Value(bool),
recursive: []const bool,
/// Bodies whose summaries changed since their analysis ahead was requested, so that it is likely stale.
dirty: []bool,
/// A round publishes only one kind of result. It drains its workers before the table changes kind.
results: []Result,

memo_rows: BodyRows = undefined,

const Result = extern union {
    settled: Found(.settled),
    demanded: Found(.demanded),
    planned: Found(.planned),
};

pub fn init(allocator: std.mem.Allocator, pool: *Pool, slots: Slots, summaries: *Summaries, bodies: *const Bodies, recursive: []const bool) Error!Self {
    const count = bodies.units.len;
    const states = try allocator.alloc(u32, count);
    const dirty = try allocator.alloc(bool, count);
    const in_ring = try allocator.alloc(std.atomic.Value(bool), if (pool.count() == 0) 0 else count);

    Schedule.reset(states, dirty);

    @memset(in_ring, .init(false));

    return .{
        .pool = pool,
        .slots = slots,
        .summaries = summaries,
        .bodies = bodies,
        .states = states,
        .in_ring = in_ring,
        .recursive = recursive,
        .dirty = dirty,
        .results = try allocator.alloc(Result, if (pool.count() == 0) 0 else count),
    };
}

/// Starts analyzing ahead for the visits of `kind`.
pub fn begin(self: *Self, comptime kind: Memo.Kind) void {
    self.pool.serve(Self, Task(kind).run, self);
}

/// Waits for the analyses ahead still running and drops every result not visited, before the summaries change
/// outside the worklist.
pub fn finish(self: *Self) void {
    self.pool.drain();
    self.pool.forget();
    Schedule.reset(self.states, self.dirty);
    @memset(self.in_ring, .init(false));
}

pub fn Found(comptime kind: Memo.Kind) type {
    return *const compute.Output(kind, kind != .planned);
}

pub fn result(self: *const Self, comptime kind: Memo.Kind, index: usize) Found(kind) {
    return @field(self.results[index], @tagName(kind));
}

fn Task(comptime kind: Memo.Kind) type {
    return struct {
        fn run(self: *Self, worker: *Pool.Worker, index: u32) void {
            execute(self, worker, index) catch {
                _ = Schedule.transition(self.states, index, .Fail);
            };
        }
        fn execute(self: *Self, worker: *Pool.Worker, index: usize) Error!void {
            const claimed = Schedule.transition(self.states, index, .Claim);

            self.in_ring[index].store(false, .release);

            if (!claimed) return;

            var growth: Growth.Rows = undefined;

            var input: compute.Request = .{
                .bodies = self.bodies,
                .slots = self.slots,
                .summaries = self.summaries,
                .body = index,
                .growth = null,
                .prepare_scratch = &worker.prepare_scratch,
                .scratch = worker.scratch.allocator(),
                .lasting = worker.lasting.allocator(),
                .owner = worker.kept.allocator(),
            };

            if (kind == .demanded) {
                // A speculative demand can replace its own growth views before the foreground adopts them.
                const current = &self.bodies.units[index].growth;
                growth = current.*;
                input.growth = &growth;
            }

            const output = try input.owner.create(std.meta.Child(Found(kind)));

            output.* = try compute.run(kind, kind != .planned, input);

            @field(self.results[index], @tagName(kind)) = output;

            _ = Schedule.transition(self.states, index, .Complete);
        }
    };
}

pub const Schedule = struct {
    const State = enum(u32) { idle, queued, running, waiting, ready, failed, held };
    pub const Event = enum { Queue, Hold, Withdraw, Claim, Complete, Fail };

    fn cells(words: []u32) []std.atomic.Value(State) {
        return @ptrCast(words);
    }
    pub fn isRunningOrWaiting(words: []const u32, index: usize) bool {
        const status = @as(*const std.atomic.Value(State), @ptrCast(&words[index])).load(.acquire);

        return status == .running or status == .waiting;
    }
    pub fn canOffer(words: []u32, dirty: []bool, index: usize) bool {
        const status = cells(words)[index].load(.acquire);

        const offered = switch (status) {
            .idle => true,
            .ready, .held => dirty[index],
            .queued, .running, .waiting, .failed => false,
        };

        if (offered or status == .queued) dirty[index] = false;

        return offered;
    }

    pub fn transition(words: []u32, index: usize, event: Event) bool {
        const state = &cells(words)[index];

        switch (event) {
            .Claim => return state.cmpxchgStrong(.queued, .running, .acquire, .monotonic) == null,
            .Withdraw => return state.cmpxchgStrong(.queued, .idle, .acquire, .monotonic) == null,
            .Queue, .Hold => state.store(if (event == .Queue) .queued else .held, .release),
            .Complete, .Fail => {
                if (state.swap(if (event == .Complete) .ready else .failed, .release) == .waiting)
                    std.Io.Threaded.global_single_threaded.io().futexWake(State, &state.raw, 1);
            },
        }

        return true;
    }
    pub fn take(words: []u32, dirty: []bool, index: usize) std.mem.Allocator.Error!bool {
        const state = &cells(words)[index];

        dirty[index] = false;

        defer state.store(.idle, .release);

        while (true) {
            switch (state.load(.acquire)) {
                .idle, .held => return false,
                .queued => if (state.cmpxchgStrong(.queued, .idle, .acquire, .monotonic) == null) return false,
                .running => _ = state.cmpxchgStrong(.running, .waiting, .acquire, .monotonic),
                .waiting => std.Io.Threaded.global_single_threaded.io().futexWaitUncancelable(State, &state.raw, .waiting),
                .ready => return true,
                .failed => return error.OutOfMemory,
            }
        }
    }

    pub fn reset(words: []u32, dirty: []bool) void {
        @memset(cells(words), .init(.idle));
        @memset(dirty, false);
    }
};

pub const Pool = struct {
    /// Background threads that analyze the bodies the calling thread requests while it walks the worklist on its own. A
    /// request waits in a bounded ring; when the ring is full the request is dropped, as the calling thread analyzes any
    /// body without a result itself.
    workers: []Worker,
    threads: []std.Thread,
    started: usize = 0,
    ring: Ring,
    job: Job = undefined,
    batch_ctx: *anyopaque = undefined,
    batch_fn: *const fn (*anyopaque, *Worker, u32) void = undefined,
    batch_cursor: std.atomic.Value(u32) = .init(0),
    batch_end: std.atomic.Value(u32) = .init(0),
    batch_completed: std.atomic.Value(u32) = .init(0),
    batch_workers: std.atomic.Value(u32) = .init(0),
    /// The first worker belongs to the calling thread. Facts in lasting survive every round.
    pub const Worker = struct {
        lasting: std.heap.ArenaAllocator,
        prepare_scratch: std.heap.ArenaAllocator,
        scratch: std.heap.ArenaAllocator,
        kept: std.heap.ArenaAllocator,
        kept_bytes: std.atomic.Value(usize) = .init(0),
    };

    const Job = struct { context: *anyopaque, run: *const fn (*anyopaque, *Worker, u32) void };

    pub fn init(allocator: std.mem.Allocator, concurrent: bool) std.mem.Allocator.Error!Pool {
        const cores = if (concurrent) std.math.clamp(std.Thread.getCpuCount() catch 1, 1, Ring.max_threads) else 1;
        const workers = try allocator.alloc(Worker, cores);
        const ring = try Ring.init(allocator);

        for (workers) |*worker| worker.* = .{
            .lasting = .init(default_backing),
            .prepare_scratch = .init(default_backing),
            .scratch = .init(default_backing),
            .kept = .init(default_backing),
        };

        return .{ .workers = workers, .threads = try allocator.alloc(std.Thread, cores - 1), .ring = ring };
    }

    pub fn deinit(self: *Pool) void {
        self.drain();
        self.ring.stop();

        for (self.threads[0..self.started]) |thread| thread.join();

        for (self.workers) |*worker| {
            worker.lasting.deinit();
            worker.prepare_scratch.deinit();
            worker.scratch.deinit();
            worker.kept.deinit();
        }
    }

    /// Background threads, the calling thread aside.
    pub fn count(self: *const Pool) usize {
        return self.threads.len;
    }
    pub fn hasSpace(self: *const Pool) bool {
        return self.threads.len != 0 and self.ring.hasSpace();
    }
    /// Runs `run(context, worker, index)` for every later request; only while no request is pending.
    pub fn serve(self: *Pool, comptime Context: type, comptime run: fn (*Context, *Worker, u32) void, context: *Context) void {
        self.job = .{ .context = context, .run = struct {
            fn erased(erased_context: *anyopaque, worker: *Worker, index: u32) void {
                run(@ptrCast(@alignCast(erased_context)), worker, index);
            }
        }.erased };
    }
    /// Queues body `index` for a background thread; false when the ring is full.
    pub fn submit(self: *Pool, index: u32) bool {
        if (self.threads.len == 0) return false;
        if (self.started < self.threads.len) self.start();
        if (self.started == 0) return false;

        const position = self.ring.reserve() orelse return false;

        self.ring.publish(position, index);

        return true;
    }

    /// Drops every request no worker took and waits for the workers that hold one.
    pub fn drain(self: *Pool) void {
        self.ring.drain();
    }

    /// Frees every result kept so far; only once drained.
    pub fn forget(self: *Pool) void {
        for (self.workers) |*worker| {
            _ = worker.kept.reset(.free_all);
            _ = worker.scratch.reset(.free_all);
            _ = worker.prepare_scratch.reset(.free_all);

            worker.kept_bytes.store(0, .release);
        }
    }
    pub fn keptBytes(self: *const Pool) usize {
        var total: usize = 0;

        for (self.workers[1..]) |*worker| total += worker.kept_bytes.load(.acquire);

        return total;
    }
    pub fn runBatch(self: *Pool, comptime Context: type, comptime run_item: fn (*Context, *Worker, u32) void, context: *Context, total: u32) void {
        if (total == 0) return;

        self.drain();

        if (self.threads.len == 0 or total == 1) {
            var idx: u32 = 0;

            while (idx < total) : (idx += 1) {
                run_item(context, &self.workers[0], idx);

                _ = self.workers[0].scratch.reset(.{ .retain_with_limit = 512 << 10 });
            }

            return;
        }

        if (self.started < self.threads.len) self.start();

        self.batch_ctx = context;

        self.batch_fn = struct {
            fn erased(erased_context: *anyopaque, worker: *Worker, index: u32) void {
                run_item(@ptrCast(@alignCast(erased_context)), worker, index);
            }
        }.erased;

        self.batch_completed.store(0, .seq_cst);
        self.batch_cursor.store(0, .seq_cst);
        self.batch_end.store(total, .seq_cst);

        if (self.started > 0) {
            const wake_count = @min(total - 1, @as(u32, @intCast(self.started)));

            _ = self.ring.signal.fetchAdd(1, .seq_cst);

            Ring.io().futexWake(u32, &self.ring.signal.raw, wake_count);
        }

        self.drainBatchWorker(&self.workers[0]);

        while (self.batch_completed.load(.acquire) < total) {
            std.atomic.spinLoopHint();
        }

        self.batch_end.store(0, .seq_cst);

        while (self.batch_workers.load(.seq_cst) != 0) {
            std.atomic.spinLoopHint();
        }
    }
    fn drainBatchWorker(self: *Pool, worker: *Worker) void {
        const end = self.batch_end.load(.acquire);

        if (end == 0) return;

        while (true) {
            const idx = self.batch_cursor.fetchAdd(1, .monotonic);

            if (idx >= end) break;

            self.batch_fn(self.batch_ctx, worker, idx);

            _ = worker.scratch.reset(.{ .retain_with_limit = 512 << 10 });
            _ = self.batch_completed.fetchAdd(1, .release);
        }
    }
    fn start(self: *Pool) void {
        while (self.started < self.threads.len) : (self.started += 1) {
            self.threads[self.started] = std.Thread.spawn(.{}, work, .{ self, &self.workers[self.started + 1] }) catch return;
        }
    }
    fn work(self: *Pool, worker: *Worker) void {
        while (true) {
            if (self.batch_end.load(.acquire) > self.batch_cursor.load(.monotonic)) {
                _ = self.batch_workers.fetchAdd(1, .seq_cst);

                if (self.batch_end.load(.seq_cst) != 0) self.drainBatchWorker(worker);

                _ = self.batch_workers.fetchSub(1, .seq_cst);

                continue;
            }

            if (self.ring.tryPop()) |index| {
                self.job.run(self.job.context, worker, index);

                _ = worker.scratch.reset(.{ .retain_with_limit = 512 << 10 });

                worker.kept_bytes.store(worker.kept.queryCapacity(), .release);
                self.ring.complete();

                continue;
            }

            if (self.ring.stopping.load(.seq_cst)) return;

            var idle: usize = 0;
            var found_work = false;

            while (idle < Ring.spins) : (idle += 1) {
                if (self.batch_end.load(.acquire) > self.batch_cursor.load(.monotonic) or
                    self.ring.head.load(.seq_cst) != self.ring.tail.load(.seq_cst) or
                    self.ring.stopping.load(.seq_cst))
                {
                    found_work = true;

                    break;
                }

                std.atomic.spinLoopHint();
            }

            if (found_work) continue;

            _ = self.ring.sleepers.fetchAdd(1, .seq_cst);
            const seen = self.ring.signal.load(.seq_cst);

            if (self.ring.head.load(.seq_cst) == self.ring.tail.load(.seq_cst) and
                self.batch_cursor.load(.seq_cst) >= self.batch_end.load(.seq_cst) and
                !self.ring.stopping.load(.seq_cst))
            {
                Ring.io().futexWaitUncancelable(u32, &self.ring.signal.raw, seen);
            }

            _ = self.ring.sleepers.fetchSub(1, .seq_cst);
        }
    }
    const Ring = struct {
        pub const max_threads = 10;
        const capacity = 256;
        const spins = 2000;

        ring: []std.atomic.Value(u32),
        tail: std.atomic.Value(u32) = .init(0),
        head: std.atomic.Value(u32) = .init(0),
        busy: std.atomic.Value(u32) = .init(0),
        sleepers: std.atomic.Value(u32) = .init(0),
        signal: std.atomic.Value(u32) = .init(0),
        stopping: std.atomic.Value(bool) = .init(false),
        pub fn init(allocator: std.mem.Allocator) std.mem.Allocator.Error!Ring {
            return .{ .ring = try allocator.alloc(std.atomic.Value(u32), capacity) };
        }
        pub fn reserve(self: *Ring) ?u32 {
            const tail = self.tail.load(.monotonic);

            return if (tail -% self.head.load(.seq_cst) < capacity) tail else null;
        }
        pub fn hasSpace(self: *const Ring) bool {
            return self.tail.load(.monotonic) -% self.head.load(.seq_cst) < capacity;
        }

        pub fn publish(self: *Ring, tail: u32, index: u32) void {
            self.ring[tail % capacity].store(index, .monotonic);
            self.tail.store(tail +% 1, .seq_cst);
            self.wake(false);
        }
        pub fn drain(self: *Ring) void {
            const tail = self.tail.load(.monotonic);
            var head = self.head.load(.seq_cst);

            while (head != tail) head = self.head.cmpxchgWeak(head, tail, .seq_cst, .seq_cst) orelse break;
            while (self.busy.load(.seq_cst) != 0) std.atomic.spinLoopHint();
        }
        pub fn complete(self: *Ring) void {
            _ = self.busy.fetchSub(1, .seq_cst);
        }
        pub fn stop(self: *Ring) void {
            self.stopping.store(true, .seq_cst);
            self.wake(true);
        }
        fn wake(self: *Ring, all: bool) void {
            if (self.sleepers.load(.seq_cst) == 0) return;

            _ = self.signal.fetchAdd(1, .seq_cst);

            io().futexWake(u32, &self.signal.raw, if (all) std.math.maxInt(u32) else 1);
        }
        pub fn tryPop(self: *Ring) ?u32 {
            if (self.head.load(.seq_cst) == self.tail.load(.seq_cst)) return null;

            _ = self.busy.fetchAdd(1, .seq_cst);

            const head = self.head.load(.seq_cst);

            if (head != self.tail.load(.seq_cst)) {
                const index = self.ring[head % capacity].load(.monotonic);

                if (self.head.cmpxchgWeak(head, head +% 1, .seq_cst, .monotonic) == null) return index;
            }

            self.complete();

            return null;
        }
        fn io() std.Io {
            return std.Io.Threaded.global_single_threaded.io();
        }
    };
};
