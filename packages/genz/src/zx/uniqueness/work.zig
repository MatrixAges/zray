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
        if (!pool.hasSpace()) return;

        const do_probe = prefetch.probe and @field(memo, @tagName(kind)).values.items.len != 0;
        const body_rows = if (do_probe) ahead.memo_rows.view(RowsType) else undefined;
        const summary = if (do_probe) BodyRows.summaries(SummariesType, ahead.summaries) else undefined;
        const table_probe = if (do_probe) @field(memo, @tagName(kind)).probe(TableType) else undefined;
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

            if (!pool.hasSpace()) return;
            if (!Schedule.canOffer(ahead.states, ahead.dirty, index)) continue;

            if (do_probe) {
                probe_mem.fixed_buffer_allocator.reset();

                _ = probe_arena.reset(.retain_capacity);

                const input: ProbeInput = .{
                    .rows = zx.facade.ref(@FieldType(ProbeInput, "rows"), &body_rows),
                    .summaries = zx.facade.ref(@FieldType(ProbeInput, "summaries"), &summary),
                    .index = index,
                    .table = zx.facade.ref(@FieldType(ProbeInput, "table"), &table_probe),
                    .persistent = memo.persistent,
                    .kind = @fromBackingInt(@backingInt(kind)),
                };

                const found = probe_entry.executeCanonical(probe_mem.allocator(), input) catch |err| switch (@as(anyerror, err)) {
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
