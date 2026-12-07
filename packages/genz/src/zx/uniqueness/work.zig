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
    const ProbeInput = zx.facade.DerefOne(probe_entry.Input);
    const RowsType = zx.facade.DerefField(ProbeInput, "rows");
    const SummariesType = zx.facade.DerefField(ProbeInput, "summaries");
    const TableType = zx.facade.DerefField(ProbeInput, "table");

    pub fn publish(comptime kind: Memo.Kind, chosen: anytype, frame: *const Round.Frame, queue: Buffers, ahead: *Ahead, memo: *Memo, preloaded: bool) Error!void {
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
        if (!pool.hasSpace()) return;
        if (prefetch.bodies.len == 0) return;

        // Only probe when the memo started this run with pre-existing persistent entries for `kind`.
        if (prefetch.probe and preloaded and memo.persistent) {
            var probe_ctx: ProbeContext = undefined;

            probe_ctx.initInPlace(kind, ahead, memo);
            defer probe_ctx.deinit();

            return submitBodies(kind, prefetch.bodies, frame, ahead, true, &probe_ctx);
        }

        return submitBodies(kind, prefetch.bodies, frame, ahead, memo.persistent, null);
    }
    const ProbeContext = struct {
        body_rows: RowsType,
        summary: SummariesType,
        table_probe: TableType,
        arena: std.heap.ArenaAllocator,
        buffer: [16384]u8 = undefined,
        mem: std.heap.BufferFirstAllocator = undefined,
        fn initInPlace(self: *ProbeContext, comptime kind: Memo.Kind, ahead: *Ahead, memo: *Memo) void {
            self.body_rows = ahead.memo_rows.view(RowsType);
            self.summary = BodyRows.summaries(SummariesType, ahead.summaries);
            self.table_probe = @field(memo, @tagName(kind)).probe(TableType);
            self.arena = std.heap.ArenaAllocator.init(memo.arena.child_allocator);
            self.mem = std.heap.BufferFirstAllocator.init(&self.buffer, self.arena.allocator());
        }
        fn deinit(self: *ProbeContext) void {
            self.arena.deinit();
        }
        fn isCached(self: *ProbeContext, comptime kind: Memo.Kind, persistent: bool, index: usize) Error!bool {
            self.mem.fixed_buffer_allocator.reset();

            _ = self.arena.reset(.retain_capacity);

            const input: ProbeInput = .{
                .rows = zx.facade.ref(@FieldType(ProbeInput, "rows"), &self.body_rows),
                .summaries = zx.facade.ref(@FieldType(ProbeInput, "summaries"), &self.summary),
                .index = index,
                .table = zx.facade.ref(@FieldType(ProbeInput, "table"), &self.table_probe),
                .persistent = persistent,
                .kind = @fromBackingInt(@backingInt(kind)),
            };

            const found = probe_entry.executeCanonical(self.mem.allocator(), input) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory => return error.OutOfMemory,
                else => std.debug.panic("ownership work probe failed: {s}", .{@errorName(err)}),
            };

            return found.row != null;
        }
    };
    fn submitBodies(comptime kind: Memo.Kind, bodies: []const u64, frame: *const Round.Frame, ahead: *Ahead, persistent: bool, probe_ctx: ?*ProbeContext) Error!void {
        const pool = ahead.pool;

        for (bodies) |body| {
            const index: usize = @intCast(body);
            const in_ring = &ahead.in_ring[index];

            // A foreground visit can withdraw the request before the worker takes its slot.
            if (in_ring.load(.acquire)) continue;
            if (!pool.hasSpace()) return;

            if (frame.revisions) |state| {
                if (state.unchanged(kind, ahead.bodies.callees[index], index)) continue;
            }

            if (!Schedule.canOffer(ahead.states, ahead.dirty, index)) continue;

            if (probe_ctx) |probe| {
                if (try probe.isCached(kind, persistent, index)) {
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

            var storage: [256]u8 = undefined;
            var fixed = std.heap.FixedBufferAllocator.init(&storage);
            const unchanged_fn = @import("generated_genz_exports").uniqueness_revisions_unchanged;
            const UnchangedInput = @typeInfo(@TypeOf(unchanged_fn)).@"fn".param_types[1].?;

            const unchanged_input: zx.facade.DerefOne(UnchangedInput) = .{
                .demanded = kind == .demanded,
                .inputs = self.inputs,
                .outputs = self.outputs,
                .visited = self.visited,
                .epoch = self.epoch,
                .callees = callees,
                .body = body,
            };

            const ok = unchanged_fn(fixed.allocator(), zx.facade.ref(UnchangedInput, &unchanged_input)) catch unreachable;

            if (ok) self.visited[body] = self.epoch;

            return ok;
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
};
