const std = @import("std");
const zx = @import("zx");
const Summaries = @import("summaries.zig");
const TopologyPlan = @import("root.zig").TopologyPlan;
const Ahead = @import("ahead.zig");
const Memo = @import("memo.zig");
const opening = @import("generated_uniqueness_open_program");
const preparing = @import("generated_uniqueness_prepare_round");
const Queue = std.meta.Child(@FieldType(Dispatch.Advance, "state"));
const Self = @This();

pub const Cursor = struct {
    head: u64 = 0,
    count: u64 = 0,
    budget: u64 = 0,
    grew: bool = false,
};

allocator: std.mem.Allocator,
slots: []u64,
queued: []u8,

cursor: Cursor = .{},
pub fn open(owner: std.mem.Allocator, scratch: std.mem.Allocator, called: []const []const u32, exported: []const zx.ir.FunctionId) std.mem.Allocator.Error!struct { work: Self, reverse: TopologyPlan } {
    const input: std.meta.Child(opening.Input) = .{
        .callees = called,
        .exported = @ptrCast(exported),
    };

    const reverse = try invoke(opening, scratch, &input);
    const slots = try owner.alloc(u64, @intCast(reverse.queue_count));

    errdefer owner.free(slots);

    const queued = try owner.alloc(u8, @intCast(reverse.queue_count));

    return .{
        .work = .{ .allocator = owner, .slots = slots, .queued = queued },
        .reverse = .{ .callers = reverse.callers, .known = reverse.known },
    };
}

pub fn deinit(self: *Self) void {
    self.allocator.free(self.queued);
    self.allocator.free(self.slots);
}

const QueueCursor = std.meta.Child(@FieldType(Queue, "cursor"));

fn queue(self: *Self, cursor: *const QueueCursor) Queue {
    return .{
        .queued = self.queued,
        .cursor = cursor,
        .capacity = self.slots.len,
    };
}

fn queueCursor(self: *const Self) QueueCursor {
    return .{
        .head = self.cursor.head,
        .count = self.cursor.count,
        .budget = self.cursor.budget,
        .grew = self.cursor.grew,
    };
}

pub fn prepare(self: *Self, summaries: *const Summaries, active: []const bool, known: []const bool, phase: Round.Phase, exhausted: bool) std.mem.Allocator.Error!void {
    const storage = summaries.storage.?;
    const Facts = std.meta.Child(@FieldType(std.meta.Child(preparing.Input), "facts"));
    const layout = zx.columns.view(std.meta.Child(@FieldType(Facts, "layout")), storage.layout);

    const fill_view: std.meta.Child(@FieldType(std.meta.Child(preparing.Input), "queue")) = .{
        .capacity = self.slots.len,
        .active = active,
    };

    const facts: Facts = .{
        .layout = &layout,
        .active = active,
        .known = known,
    };

    const input: std.meta.Child(preparing.Input) = .{
        .queue = &fill_view,
        .facts = &facts,
        .phase = phase,
        .exhausted = exhausted,
    };

    var scratch_buf: [4096]u8 = undefined;
    var arena = std.heap.ArenaAllocator.init(self.allocator);

    defer arena.deinit();

    var fallback = std.heap.BufferFirstAllocator.init(&scratch_buf, arena.allocator());
    const prepared = try invoke(preparing, fallback.allocator(), &input);
    const count: usize = @intCast(prepared.cursor.count);

    @memcpy(self.queued, prepared.queued);
    @memcpy(self.slots[0..count], prepared.slots[0..count]);

    self.cursor = .{
        .head = prepared.cursor.head,
        .count = prepared.cursor.count,
        .budget = prepared.cursor.budget,
        .grew = prepared.cursor.grew,
    };

    if (prepared.guarantees) |guarantees| @memcpy(storage.guarantees, guarantees);
}

pub fn advance(self: *Self, comptime kind: Memo.Kind, phase: Round.Phase, frame: *Round.Frame, previous: ?Round.Feedback, following: bool, ahead: *Ahead, memo: *Memo) std.mem.Allocator.Error!Round.Claim {
    const Input = Dispatch.Advance;
    const Feedback = std.meta.Child(@typeInfo(@FieldType(Input, "previous")).optional.child);
    const Plan = std.meta.Child(@typeInfo(@FieldType(Feedback, "plan")).optional.child);
    const fields = if (previous) |value| value.plan else null;

    const plan: Plan = if (fields) |bytes| planned: {
        const target = frame.plans.?;

        break :planned .{
            .count = target.functions.len,
            .body = previous.?.body,
            .fields = bytes,
        };
    } else undefined;

    const feedback: Feedback = if (previous) |value| .{
        .body = value.body,
        .changed = value.changed,
        .levels = std.mem.sliceAsBytes(value.levels),
        .grew = value.grew,
        .plan = if (fields != null) &plan else null,
    } else undefined;

    const cursor = self.queueCursor();
    const queue_view = self.queue(&cursor);

    const input: Input = .{
        .state = &queue_view,
        .slots = self.slots,
        .phase = phase,
        .following = following,
        .outputs = @ptrCast(&frame.outputs),
        .active = frame.active,
        .callers = if (previous) |value| frame.callers[value.body] else &.{},
        .previous = if (previous != null) &feedback else null,
    };

    return Dispatch.run(ahead, memo, kind, &input, self, frame);
}

inline fn invoke(comptime entry: type, allocator: std.mem.Allocator, input: entry.Input) std.mem.Allocator.Error!@typeInfo(@typeInfo(@TypeOf(entry.executeValue)).@"fn".return_type.?).error_union.payload {
    return zx.columns.invoke(entry.executeValue, allocator, input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        else => std.debug.panic("ownership queue failed: {s}", .{@errorName(err)}),
    };
}

const Dispatch = struct {
    const updates = @import("summaries.zig").Updates;
    const BodyRows = @import("memo.zig").BodyRows;
    const Schedule = @import("ahead.zig").Schedule;
    const entry = @import("generated_uniqueness_work_dispatch");
    const probe_entry = @import("generated_uniqueness_memo_probe");
    const ProbeInput = std.meta.Child(probe_entry.Input);
    const RowsType = std.meta.Child(@FieldType(ProbeInput, "rows"));
    const SummariesType = std.meta.Child(@FieldType(ProbeInput, "summaries"));
    const TableType = std.meta.Child(@FieldType(ProbeInput, "table"));
    pub const Advance = std.meta.Child(entry.Input);

    pub fn run(ahead: *Ahead, memo: *Memo, comptime kind: Memo.Kind, request: *const Advance, work: *Self, frame: *const Round.Frame) std.mem.Allocator.Error!Round.Claim {
        var scratch_buf: [4096]u8 = undefined;
        var scratch = std.heap.ArenaAllocator.init(memo.arena.child_allocator);

        defer scratch.deinit();

        var fallback = std.heap.BufferFirstAllocator.init(&scratch_buf, scratch.allocator());
        const allocator = fallback.allocator();

        const chosen = zx.columns.invoke(entry.executeValue, allocator, request) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => std.debug.panic("ownership work dispatch failed: {s}", .{@errorName(err)}),
        };

        updates.commit(&.{}, frame.outputs, chosen.updates);

        for (chosen.dirty) |index| frame.dirty[index] = true;

        for (chosen.additions) |update| {
            work.slots[update.slot] = update.body;
            work.queued[update.body] = 1;
        }

        if (chosen.plan) |plan| {
            const target = frame.plans.?;
            const row = if (plan.entry) target.entry else &target.functions[plan.index];

            @memcpy(std.mem.asBytes(row), plan.fields);
        }

        if (chosen.dequeued) |index| work.queued[index] = 0;

        work.cursor = .{
            .head = chosen.cursor.head,
            .count = chosen.cursor.count,
            .budget = chosen.cursor.budget,
            .grew = chosen.cursor.grew,
        };

        const claim: Round.Claim = .{
            .visit = if (chosen.body) |body| .{ .body = @intCast(body) } else if (chosen.exhausted) .exhausted else .done,
            .pending = .{
                .first = work.slots[@as(usize, @intCast(chosen.pending_start))..][0..@intCast(chosen.pending_first)],
                .second = work.slots[0..@intCast(chosen.pending_second)],
            },
            .grew = chosen.grew,
            .prefetch = chosen.prefetch,
        };

        const pool = ahead.pool;
        const workers = pool.count();

        if (!claim.prefetch or workers == 0 or claim.pending.first.len == 0) return claim;

        const use_memo = !request.following and (kind != .planned or memo.persistent);
        var views: BodyRows.Views(RowsType) = undefined;
        const body_rows = if (use_memo) ahead.memo_rows.view(RowsType, &views) else undefined;
        const summary = if (use_memo) BodyRows.summaries(SummariesType, ahead.summaries) else undefined;
        const table_probe = if (use_memo) @field(memo, @tagName(kind)).probe(TableType) else undefined;
        var first: usize = 0;
        var probe_scratch = std.heap.ArenaAllocator.init(memo.arena.child_allocator);

        defer probe_scratch.deinit();

        while (Schedule.scan(ahead.states, ahead.dirty, ahead.recursive, claim.pending, first, workers)) |pos| {
            const index: usize = @intCast(claim.pending.at(pos));

            first = pos + 1;

            if (use_memo) {
                _ = probe_scratch.reset(.retain_capacity);

                const input: ProbeInput = .{
                    .rows = &body_rows,
                    .summaries = &summary,
                    .index = index,
                    .table = &table_probe,
                    .kind = @fromBackingInt(@backingInt(kind)),
                };

                const found = probe_entry.executeIn(probe_scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => std.debug.panic("ownership work probe failed: {s}", .{@errorName(err)}),
                };

                try memo.encoding.capture(found.state);

                @memcpy(&memo.key, found.digest);

                if (found.row != null) {
                    _ = Schedule.transition(ahead.states, index, .Hold);

                    continue;
                }
            }

            _ = Schedule.transition(ahead.states, index, .Queue);

            if (!pool.submit(@intCast(index))) {
                _ = Schedule.transition(ahead.states, index, .Withdraw);

                return claim;
            }
        }

        return claim;
    }
};

pub const Round = struct {
    const Plan = @import("root.zig").Plan;
    const Level = @import("summaries.zig").Level;

    pub const Phase = if (@import("genz_options").generated_analysis)
        @FieldType(@import("std").meta.Child(@import("generated_uniqueness_prepare_round").Input), "phase")
    else
        enum { Start, Replay, Settle, Demand, Plan, Commit, Done };

    pub const Outcome = struct { exhausted: bool = false, grew: bool = false };
    pub const Visit = union(enum) { done, exhausted, body: usize };

    pub const Window = struct {
        first: []const u64,
        second: []const u64 = &.{},
        pub fn at(self: Window, position: usize) u64 {
            return if (position < self.first.len) self.first[position] else self.second[position - self.first.len];
        }
    };
    pub const Settlement = struct {
        active: []const bool,
        outputs: [][]Level,
        dirty: []bool,
        changed: []const u64,
        callers: []const u64,
        body: usize,
        levels: []const Level,
    };
    pub const Frame = struct {
        active: []const bool,
        outputs: [][]Level,
        dirty: []bool,
        callers: []const []const u64,
        plans: ?PlanTarget = null,
    };
    pub const PlanTarget = struct {
        functions: []Plan,
        entry: *Plan,
    };
    pub const Feedback = struct {
        body: usize,
        changed: []const u64,
        levels: []const Level = &.{},
        grew: bool = false,
        plan: ?[]const u8 = null,
    };

    pub const Claim = struct { visit: Visit, pending: Window, grew: bool, prefetch: bool };
};
