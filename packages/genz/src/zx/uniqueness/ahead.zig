const std = @import("std");
const Function = @import("function.zig");
const Level = @import("level.zig").Level;
const Growth = @import("row_output.zig").Growth;
const Memo = @import("memo.zig");
const Pool = @import("pool.zig");
const Slots = @import("slots.zig");
const Summaries = @import("summaries.zig");
const Bodies = @import("program/bodies.zig");
const generated = @import("genz_options").generated_analysis;
const compute = @import("program/visit/analysis.zig").Compute;
const Window = @import("work.zig").Round.Window;
const BodyRows = @import("memo.zig").BodyRows;
const Error = std.mem.Allocator.Error;
const Self = @This();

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
recursive: []const bool,
/// Bodies whose summaries changed since their analysis ahead was requested, so that it is likely stale.
dirty: []bool,
/// A round publishes only one kind of result. It drains its workers before the table changes kind.
results: []Result,
memo_rows: if (generated) BodyRows else void = if (generated) undefined else {},
const result_size = @max(@sizeOf(Settled), @sizeOf(Demanded), @sizeOf(Function.Plan));
const result_alignment = @max(@alignOf(Settled), @alignOf(Demanded), @alignOf(Function.Plan));

const Result = struct {
    // Intake binds this address before acquiring the worker's publication.
    bytes: [result_size]u8 align(result_alignment),
};

pub const Settled = struct { passed: []const Function.Contribution, output: []const Level, reads: []const Function.Read };
pub const Demanded = struct { marks: []const Function.Mark, grew: bool, growth: Growth.Rows, reads: []const Function.Read };

pub fn init(allocator: std.mem.Allocator, pool: *Pool, slots: Slots, summaries: *Summaries, bodies: *const Bodies, recursive: []const bool) Error!Self {
    const count = bodies.units.len;
    const states = try allocator.alloc(u32, count);
    const dirty = try allocator.alloc(bool, count);

    Schedule.reset(states, dirty);

    return .{
        .pool = pool,
        .slots = slots,
        .summaries = summaries,
        .bodies = bodies,
        .states = states,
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
}

/// Queues the bodies of `indices` that have no analysis ahead or one that a summary change made stale, skipping those
/// whose result the memo already holds.
pub fn requestSeed(self: *Self, comptime kind: Memo.Kind, memo: *Memo, indices: Window) Error!void {
    const workers = self.pool.count();

    if (workers == 0 or indices.first.len == 0) return;
    if (kind != .planned) return self.offer(kind, true, memo, indices, workers);

    switch (memo.persistent) {
        inline else => |persistent| try self.offer(kind, persistent, memo, indices, workers),
    }
}

fn offer(self: *Self, comptime kind: Memo.Kind, comptime persistent: bool, memo: *Memo, indices: Window, workers: usize) Error!void {
    var first: usize = 0;

    while (Schedule.scan(self.states, self.dirty, self.recursive, indices, first, workers)) |pos| {
        const index: usize = @intCast(indices.at(pos));

        first = pos + 1;

        if (kind != .planned or persistent) {
            if (try memo.holds(kind, self.summaries, self.bodies.state(self.summaries, index))) {
                _ = Schedule.transition(self.states, index, .Hold);

                continue;
            }
        }

        _ = Schedule.transition(self.states, index, .Queue);

        if (!self.pool.submit(@intCast(index))) {
            // An older ring entry can claim the new reservation before submit observes a full ring.
            _ = Schedule.transition(self.states, index, .Withdraw);

            return;
        }
    }
}

/// The result analyzed ahead for body `index` if every level it read still holds; waits while it is analyzed.
pub fn take(self: *Self, comptime kind: Memo.Kind, index: usize) Error!?Found(kind) {
    if (self.pool.count() == 0) return null;
    if (!try Schedule.take(self.states, self.dirty, index)) return null;

    const found = self.resultSlot(kind, index).*;

    if (kind != .planned and !Function.unchanged(self.summaries, found.reads)) return null;

    return found;
}

/// Where the calling thread builds the passes over a body it analyzes itself.
pub fn kept(self: *const Self) std.mem.Allocator {
    return self.pool.workers[0].lasting.allocator();
}

pub fn Found(comptime kind: Memo.Kind) type {
    return switch (kind) {
        .settled => Settled,
        .demanded => Demanded,
        .planned => Function.Plan,
    };
}

pub fn resultSlot(self: *const Self, comptime kind: Memo.Kind, index: usize) *const Found(kind) {
    return @ptrCast(&self.results[index].bytes);
}

fn Task(comptime kind: Memo.Kind) type {
    return struct {
        fn run(self: *Self, worker: *Pool.Worker, index: u32) void {
            execute(self, worker, index) catch {
                _ = Schedule.transition(self.states, index, .Fail);
            };
        }
        fn execute(self: *Self, worker: *Pool.Worker, index: usize) Error!void {
            if (!Schedule.transition(self.states, index, .Claim)) return;

            var growth: Growth.Store = undefined;

            var input: compute.Request = .{
                .bodies = self.bodies,
                .slots = self.slots,
                .summaries = self.summaries,
                .body = index,
                .growth = null,
                .scratch = worker.scratch.allocator(),
                .lasting = worker.lasting.allocator(),
                .owner = worker.kept.allocator(),
            };

            if (kind == .demanded) {
                // A speculative demand can replace its own growth views before the foreground adopts them.
                const current = &self.bodies.units[index].growth;
                growth = if (generated) current.* else try current.clone(input.scratch);
                input.growth = &growth;
            }

            const slot: *Found(kind) = @ptrCast(&self.results[index].bytes);

            slot.* = try analyze(kind != .planned, input);
            _ = Schedule.transition(self.states, index, .Complete);
        }

        fn analyze(comptime deferred: bool, input: compute.Request) Error!Found(kind) {
            const result = try compute.run(kind, deferred, input);
            const record = result.record;

            return switch (kind) {
                .settled => .{ .passed = record.passed, .output = record.output, .reads = result.reads },
                .demanded => .{
                    .marks = record.marks,
                    .grew = record.grew,
                    .growth = .{ .normalized = record.normalized, .renewed = record.renewed },
                    .reads = result.reads,
                },
                .planned => record.plan(),
            };
        }
    };
}

pub const Schedule = struct {
    const State = enum(u32) { idle, queued, running, waiting, ready, failed, held };
    pub const Event = enum { Queue, Hold, Withdraw, Claim, Complete, Fail };

    fn cells(words: []u32) []std.atomic.Value(State) {
        return @ptrCast(words);
    }
    pub fn scan(words: []u32, dirty: []bool, recursive: []const bool, indices: @import("work.zig").Round.Window, first: usize, workers: usize) ?usize {
        const end = @min(indices.first.len + indices.second.len, workers * 16);

        for (first..end) |pos| {
            const index = indices.at(pos);

            switch (cells(words)[index].load(.acquire)) {
                .idle => {},
                .ready, .held => if (!dirty[index]) continue,
                .queued => {
                    dirty[index] = false;

                    continue;
                },
                .running, .waiting, .failed => continue,
            }

            if (recursive[index]) continue;

            dirty[index] = false;

            return pos;
        }

        return null;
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
