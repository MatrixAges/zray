const std = @import("std");
const zx = @import("zx");
const Ahead = @import("ahead.zig");
const Memo = @import("memo.zig");
const Error = std.mem.Allocator.Error;
pub const Buffers = struct { queued: []u8, slots: []u64 };

pub const Dispatch = struct {
    const updates = @import("summaries.zig").Updates;
    const BodyRows = Memo.BodyRows;
    const Schedule = Ahead.Schedule;
    const probe_entry = zx.facade.Operation(@import("generated_genz_analysis_facade"), "UniquenessMemoProbe", "uniqueness_memo_probe");
    const ProbeInput = std.meta.Child(probe_entry.Input);
    const RowsType = std.meta.Child(@FieldType(ProbeInput, "rows"));
    const SummariesType = std.meta.Child(@FieldType(ProbeInput, "summaries"));
    const TableType = std.meta.Child(@FieldType(ProbeInput, "table"));

    pub fn publish(comptime kind: Memo.Kind, chosen: anytype, frame: *const Round.Frame, queue: Buffers, ahead: *Ahead, memo: *Memo) Error!void {
        updates.commit(&.{}, frame.outputs, chosen.updates, frame.revisions);

        for (chosen.dirty) |index| frame.dirty[index] = true;

        for (chosen.additions) |addition| {
            queue.slots[addition.slot] = addition.body;
            queue.queued[addition.body] = 1;
        }

        if (chosen.dequeued) |index| queue.queued[index] = 0;

        if (chosen.plan) |plan| {
            const target = frame.plans.?;
            const row = if (plan.entry) target.entry else &target.functions[plan.index];

            @memcpy(std.mem.asBytes(row), plan.fields);
        }

        const prefetch = chosen.prefetch orelse return;
        const pool = ahead.pool;

        if (pool.count() == 0) return;

        const body_rows = if (prefetch.probe) ahead.memo_rows.view(RowsType) else undefined;
        const summary = if (prefetch.probe) BodyRows.summaries(SummariesType, ahead.summaries) else undefined;
        const table_probe = if (prefetch.probe) @field(memo, @tagName(kind)).probe(TableType) else undefined;
        var probe_buf: [16384]u8 = undefined;
        var probe_arena = std.heap.ArenaAllocator.init(memo.arena.child_allocator);

        defer probe_arena.deinit();

        var probe_mem = std.heap.BufferFirstAllocator.init(&probe_buf, probe_arena.allocator());

        for (prefetch.bodies) |body| {
            const index: usize = @intCast(body);
            const in_ring = &ahead.in_ring[index];

            // A foreground visit can withdraw the request before the worker takes its slot.
            if (in_ring.load(.acquire)) continue;

            if (frame.revisions) |state| {
                if (state.unchanged(kind, ahead.bodies.callees[index], index)) continue;
            }

            if (!Schedule.canOffer(ahead.states, ahead.dirty, index)) continue;

            if (prefetch.probe) {
                probe_mem.fixed_buffer_allocator.reset();

                _ = probe_arena.reset(.retain_capacity);

                const input: ProbeInput = .{
                    .rows = &body_rows,
                    .summaries = &summary,
                    .index = index,
                    .table = &table_probe,
                    .persistent = memo.persistent,
                    .kind = @fromBackingInt(@backingInt(kind)),
                };

                const found = probe_entry.executeIn(probe_mem.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => std.debug.panic("ownership work probe failed: {s}", .{@errorName(err)}),
                };

                if (found.row != null) {
                    _ = Schedule.transition(ahead.states, index, .Hold);

                    continue;
                }
            }

            in_ring.store(true, .release);

            _ = Schedule.transition(ahead.states, index, .Queue);

            if (!pool.submit(@intCast(index))) {
                _ = Schedule.transition(ahead.states, index, .Withdraw);

                in_ring.store(false, .release);

                return;
            }
        }
    }
};

pub const Round = struct {
    const Plan = @import("root.zig").Plan;
    const Level = @import("summaries.zig").Level;
    pub const Phase = enum { Start, Replay, Settle, Demand, Plan, Commit, Done };
    pub const Outcome = struct { exhausted: bool = false, grew: bool = false };
    pub const Visit = union(enum) { done, exhausted, body: usize };

    pub const Settlement = struct {
        active: []const bool,
        outputs: [][]Level,
        changed: []const u64,
        callers: []const u64,
        body: usize,
        levels: []const Level,
    };
    pub const Frame = struct {
        outputs: [][]Level,
        dirty: []bool,
        revisions: ?*Revisions,
        plans: ?PlanTarget = null,
    };
    pub const Revisions = struct {
        inputs: []usize,
        outputs: []usize,
        visited: []usize,
        epoch: usize = 1,
        pub fn init(allocator: std.mem.Allocator, count: usize) Error!*Revisions {
            const state = try allocator.create(Revisions);
            const rows = try allocator.alloc(usize, count * 3);

            @memset(rows, 0);

            state.* = .{
                .inputs = rows[0..count],
                .outputs = rows[count..][0..count],
                .visited = rows[count * 2 ..],
            };

            return state;
        }
        pub fn unchanged(self: *Revisions, comptime kind: Memo.Kind, callees: []const u32, body: usize) bool {
            const previous = self.visited[body];

            if (previous == 0) return false;
            if (previous == self.epoch) return true;

            // Settle reads guarantees flowing out of calls. Demand reads wants flowing into calls.
            const own = if (kind == .demanded) self.outputs else self.inputs;
            const called = if (kind == .demanded) self.inputs else self.outputs;

            if (own[body] > previous) return false;

            for (callees) |callee| {
                if (called[callee] > previous) return false;
            }

            self.visited[body] = self.epoch;

            return true;
        }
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

    pub const Claim = struct { visit: Visit, grew: bool };
};
