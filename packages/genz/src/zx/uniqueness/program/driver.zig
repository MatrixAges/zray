const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Analysis = @import("../root.zig");
const Identity = @import("../identity.zig");
const Trace = @import("../trace.zig");
const Bodies = @import("bodies.zig");
const Storage = @import("../summaries.zig").Storage;
const Context = @import("../root.zig").Context;
const Result = Analysis.Result;
const program = zx.facade.Operation(@import("generated_genz_analysis_facade"), "UniquenessProgram", "uniqueness_program");
const ProgramRun = zx.facade.DerefOne(program.Input);
const ProgramInput = zx.facade.DerefField(ProgramRun, "source");
const Progress = zx.facade.DerefOptionalField(ProgramRun, "progress");
const Pending = zx.facade.DerefField(Progress, "pending");
const Request = zx.facade.DerefField(Pending, "request");
const Reply = zx.facade.DerefField(Progress, "reply");

pub const RoundKind = zx.facade.DerefOptionalField(Request, "kind");
const Cursor = zx.facade.DerefField(Reply, "cursor");
const Feedback = zx.facade.DerefOptionalField(Reply, "feedback");
const Replacements = zx.facade.DerefField(Reply, "replacements");
const Dispatch = zx.facade.DerefField(ProgramInput, "dispatch");
const Buffers = zx.facade.DerefField(Reply, "queue");
const Error = std.mem.Allocator.Error;
const Self = @This();

pub const Preparation = struct {
    program: *const ir.Program,
    basis: *const Analysis.Basis,
    return_allocations: []const bool,
};

ctx: *Context,
result: Result = .{ .functions = &.{}, .entry = .{ .flags = &.{} } },

active: union(enum) { none, round: Round, replay: Replay } = .none,
pub fn run(ctx: *Context, preparation: Preparation) Error!Result {
    const prepared = try Storage.prepare(ctx.temporary, .{
        .program = preparation.program,
        .basis = preparation.basis,
        .return_allocations = preparation.return_allocations,
        .persistent = ctx.memo.persistent,
        .trace_exports = if (ctx.memo.persistent and ctx.memo.record_trace) ctx.exported else null,
    });

    ctx.calls = prepared.calls;
    ctx.summaries.* = prepared.summaries;

    const identities = if (prepared.keys.program) |shared|
        try Identity.bodies(ctx.temporary, preparation.program, ctx.calls.active, shared[0..@sizeOf(Trace.Digest)], preparation.basis.contents)

    else
        &.{};

    ctx.bodies.* = try Bodies.init(ctx.temporary, preparation.program, ctx.calls.callees, identities);

    if (prepared.keys.trace) |key| {
        const previous = if (ctx.memo.trace) |*trace| trace else null;

        ctx.replay.* = try Trace.Replay.init(ctx.temporary, ctx.memo.arena.child_allocator, previous, key[0..@sizeOf(Trace.Digest)].*, identities, ctx.calls.callees);
    }

    var frame: Self = .{ .ctx = ctx };

    defer frame.close();

    const Graph = zx.facade.DerefField(ProgramInput, "graph");
    const layout = zx.columns.view(zx.facade.DerefField(Dispatch, "layout"), ctx.summaries.storage.?.layout);
    const graph_val: Graph = .{ .active = ctx.calls.active, .callees = ctx.calls.callees, .exported = @ptrCast(ctx.exported) };

    const dispatch_val: Dispatch = .{
        .active = ctx.calls.active,
        .recursive = ctx.calls.recursive,
        .persistent = ctx.memo.persistent,
        .outputs = @ptrCast(&ctx.summaries.output),
        .layout = zx.facade.ref(@FieldType(Dispatch, "layout"), &layout),
    };

    const input: ProgramInput = .{
        .following = ctx.replay.trace != null,
        .recording = ctx.replay.recording != null,
        .graph = zx.facade.ref(@FieldType(ProgramInput, "graph"), &graph_val),
        .dispatch = zx.facade.ref(@FieldType(ProgramInput, "dispatch"), &dispatch_val),
    };

    const commit = execute: {
        var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const temporary = memory.allocator();
        var step_arenas = [2]std.heap.ArenaAllocator{ .init(std.heap.page_allocator), .init(std.heap.page_allocator) };
        var batch_arenas = [2]std.heap.ArenaAllocator{ .init(std.heap.page_allocator), .init(std.heap.page_allocator) };

        defer for (&step_arenas) |*arena| arena.deinit();
        defer for (&batch_arenas) |*arena| arena.deinit();

        var scope: zx.memory.ArenaScope = .{ .active = temporary };
        var host: Host = .{ .frame = &frame, .temporary = temporary, .scope = &scope, .step_arenas = &step_arenas, .batch_arenas = &batch_arenas };
        var request: ProgramRun = .{ .source = zx.facade.ref(@FieldType(ProgramRun, "source"), &input), .progress = null };
        var outcome = try stepProgram(scope.allocator(), request);

        while (outcome.pending) |pending| {
            const reply = try host.respond(pending.request);
            const prog: Progress = .{ .pending = pending, .reply = zx.facade.ref(@FieldType(Progress, "reply"), &reply) };

            request.progress = zx.facade.ref(@FieldType(ProgramRun, "progress"), &prog);
            outcome = try stepProgram(scope.allocator(), request);
        }

        break :execute outcome.commit.?;
    };

    ctx.release();

    if (commit) try ctx.commit();

    return frame.result;
}

fn stepProgram(allocator: std.mem.Allocator, input: ProgramRun) Error!program.ValueOutput {
    return program.executeCanonical(allocator, input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        else => unreachable,
    };
}

const Host = struct {
    frame: *Self,
    temporary: std.mem.Allocator,
    scope: *zx.memory.ArenaScope,
    step_arenas: *[2]std.heap.ArenaAllocator,
    batch_arenas: *[2]std.heap.ArenaAllocator,
    step_slot: u1 = 0,
    current_kind: ?RoundKind = null,
    const empty_queue: Buffers = .{ .queued = &.{}, .slots = &.{} };
    const empty_cursor: Cursor = .{ .body = 0, .visit = 0, .phase = .Start };
    const empty_repl: Replacements = .{ .visits = &.{}, .rows = &.{} };

    fn emptyReply() Reply {
        return .{
            .workers = 0,
            .queue = zx.facade.ref(@FieldType(Reply, "queue"), &empty_queue),
            .following = false,
            .feedback = null,
            .feedbacks = null,
            .cursor = zx.facade.ref(@FieldType(Reply, "cursor"), &empty_cursor),
            .replacements = zx.facade.ref(@FieldType(Reply, "replacements"), &empty_repl),
            .recovered = null,
        };
    }
    fn respond(host: *Host, effect: anytype) Error!Reply {
        const frame = host.frame;
        const ctx = frame.ctx;
        var next = emptyReply();

        switch (effect.step) {
            .OpenRounds => {
                var ahead = try ctx.prepareWorkers();

                ahead.memo_rows.init(ctx.bodies);

                const memory = ctx.roundMemory();
                const count = ctx.calls.active.len;

                ctx.rounds = .{
                    .ahead = ahead,
                    .queue = .{ .queued = try memory.alloc(u8, count), .slots = try memory.alloc(u64, count) },
                    .settled = try Analysis.Work.Round.Revisions.init(memory, count),
                    .demanded = try Analysis.Work.Round.Revisions.init(memory, count),
                    .demand_guarantees = try memory.dupe(u8, ctx.summaries.storage.?.guarantees),
                };

                if (ctx.replay.trace == null and ctx.memo.settled.values.items.len == 0) {
                    const active = try host.temporary.alloc(usize, count);
                    var active_len: usize = 0;

                    for (ctx.calls.active, 0..) |is_active, idx| {
                        if (is_active) {
                            active[active_len] = idx;
                            active_len += 1;
                        }
                    }

                    if (active_len != 0) {
                        const Pool = @import("../ahead.zig").Pool;

                        const PrebuildCtx = struct {
                            ctx: *Context,
                            active: []const usize,
                            failed: std.atomic.Value(bool) = .init(false),
                            fn run(self: *@This(), worker: *Pool.Worker, i: u32) void {
                                if (self.failed.load(.monotonic)) return;

                                const body_idx = self.active[i];

                                _ = self.ctx.bodies.units[body_idx].facts(worker.lasting.allocator(), &worker.prepare_scratch, Bodies.View.at(self.ctx.bodies.program, body_idx), self.ctx.slots, self.ctx.summaries) catch {
                                    self.failed.store(true, .release);
                                };
                            }
                        };

                        var pctx: PrebuildCtx = .{ .ctx = ctx, .active = active[0..active_len] };

                        ctx.rounds.?.ahead.pool.runBatch(PrebuildCtx, PrebuildCtx.run, &pctx, @intCast(active_len));

                        if (pctx.failed.load(.acquire)) return error.OutOfMemory;
                    }
                }

                return next;
            },
            .BeginRound => {
                frame.active = .{ .round = .{
                    .arena = .init(std.heap.page_allocator),
                    .work_scratch = .init(std.heap.page_allocator),
                    .reuse_scratch = .init(std.heap.page_allocator),
                } };

                const rounds = &ctx.rounds.?;
                host.current_kind = effect.kind;

                try frame.active.round.open(ctx, effect.kind.?, effect.initial.?);

                const queue = try host.temporary.create(Buffers);
                queue.* = .{ .queued = rounds.queue.queued, .slots = rounds.queue.slots };
                next.queue = zx.facade.ref(@FieldType(Reply, "queue"), queue);
                next.workers = rounds.ahead.pool.count();
                next.following = ctx.replay.trace != null;
                host.step_slot = 0;
                _ = host.step_arenas[0].reset(.{ .retain_with_limit = 128 << 10 });
                _ = host.step_arenas[1].reset(.{ .retain_with_limit = 128 << 10 });
                _ = host.batch_arenas[0].reset(.{ .retain_with_limit = 64 << 10 });
                _ = host.batch_arenas[1].reset(.{ .retain_with_limit = 64 << 10 });
                host.scope.active = host.step_arenas[0].allocator();
            },
            .VisitBody => {
                const round = &frame.active.round;
                const rounds = &ctx.rounds.?;

                if (rounds.ahead.pool.keptBytes() >= 64 << 20) rounds.ahead.finish();

                switch (effect.kind.?) {
                    inline else => |kind| {
                        const memo_kind = comptime Round.memoKind(kind);

                        try Analysis.Work.Dispatch.publish(memo_kind, effect.dispatch.?, &round.columns, rounds.queue, &rounds.ahead, ctx.memo, ctx.preloaded[@intFromEnum(memo_kind)]);
                    },
                }

                const body = effect.body orelse return next;
                const visit = try round.visit(ctx, effect.kind.?, @intCast(body));
                host.step_slot ^= 1;
                _ = host.step_arenas[host.step_slot].reset(.{ .retain_with_limit = 512 << 10 });
                host.scope.active = host.step_arenas[host.step_slot].allocator();

                if (visit) |result| {
                    // Dispatch consumes the receipt before another visit resets the arena.
                    const feedback = try round.arena.allocator().create(Feedback);

                    feedback.* = .{
                        .body = result.body,
                        .changed = result.changed,
                        .levels = std.mem.sliceAsBytes(result.levels),
                        .grew = result.grew,
                        .plan = result.plan,
                    };

                    next.feedback = zx.facade.ref(@FieldType(Reply, "feedback"), feedback);
                }

                next.following = ctx.replay.trace != null;
            },
            .VisitBatch => {
                const round = &frame.active.round;
                const rounds = &ctx.rounds.?;

                if (rounds.ahead.pool.keptBytes() >= 64 << 20) rounds.ahead.finish();

                if (effect.batch_updates) |batch_updates| {
                    Analysis.Summaries.Updates.commit(&.{}, round.columns.outputs, batch_updates, round.columns.revisions);
                }

                if (effect.queued_bodies) |queued| {
                    for (queued) |b| rounds.queue.queued[b] = 1;
                }

                if (effect.dequeued_bodies) |dequeued| {
                    for (dequeued) |b| rounds.queue.queued[b] = 0;
                }

                if (effect.plan_writes) |writes| {
                    const target = round.columns.plans.?;

                    for (writes) |plan| {
                        const row = if (plan.entry) target.entry else &target.functions[plan.index];

                        @memcpy(std.mem.asBytes(row), plan.fields);
                    }
                }

                const bodies = effect.bodies orelse return next;

                if (bodies.len == 0) return next;

                host.step_slot ^= 1;
                _ = host.step_arenas[host.step_slot].reset(.{ .retain_with_limit = 128 << 10 });
                _ = host.batch_arenas[host.step_slot].reset(.{ .retain_with_limit = 64 << 10 });
                host.scope.active = host.step_arenas[host.step_slot].allocator();
                const batch_arena = &host.batch_arenas[host.step_slot];
                const batch_alloc = batch_arena.allocator();
                const batch_out = try round.visitBatch(ctx, effect.kind.?, batch_arena, bodies);

                switch (batch_out) {
                    .plans => |plans| {
                        const feedbacks = try batch_alloc.alloc(Feedback, plans.len);

                        for (plans, 0..) |item, idx| {
                            const stored = try batch_alloc.create(Round.Function.Plan);
                            stored.* = item.plan;

                            feedbacks[idx] = .{
                                .body = item.body,
                                .changed = &.{},
                                .levels = &.{},
                                .grew = false,
                                .plan = std.mem.asBytes(stored),
                            };
                        }

                        next.feedbacks = feedbacks;
                    },
                    .items => |items| {
                        const feedbacks = try batch_alloc.alloc(Feedback, items.len);

                        for (items, 0..) |item, idx| {
                            feedbacks[idx] = .{
                                .body = item.body,
                                .changed = item.changed,
                                .levels = std.mem.sliceAsBytes(item.levels),
                                .grew = item.grew,
                                .plan = item.plan,
                            };
                        }

                        next.feedbacks = feedbacks;
                    },
                }

                next.following = ctx.replay.trace != null;
            },
            .FinishRound => {
                if (effect.publish.?) frame.result = frame.active.round.plans.result();

                var lasting_bytes: usize = 0;

                if (ctx.rounds) |*r| {
                    for (r.ahead.pool.workers) |*w| lasting_bytes += w.lasting.queryCapacity();
                }

                if (host.current_kind) |kind| switch (kind) {
                    .Settle => zx.profile.markNote("05c1_settle_done", lasting_bytes / (1024 * 1024)),
                    .Demand => zx.profile.markNote("05c2_demand_done", lasting_bytes / (1024 * 1024)),
                    .Plan => zx.profile.markNote("05c3_plan_done", lasting_bytes / (1024 * 1024)),
                };

                host.current_kind = null;

                frame.close();

                host.scope.active = host.temporary;
                _ = host.step_arenas[0].reset(.free_all);
                _ = host.step_arenas[1].reset(.free_all);
                _ = host.batch_arenas[0].reset(.free_all);
                _ = host.batch_arenas[1].reset(.free_all);

                return next;
            },
            .ScanReplay, .RecoverVisit, .PublishReplay => {
                switch (effect.step) {
                    .ScanReplay => {
                        const cursor: Cursor = zx.facade.val(effect.cursor.?);

                        if (cursor.phase == .Start) frame.active = .{ .replay = .{
                            .scratch = .init(ctx.workspace),
                            .prepare_scratch = .init(ctx.workspace),
                        } };

                        const scan = try frame.active.replay.advance(ctx, &cursor, effect.recovered);
                        const position = try host.temporary.create(Cursor);
                        position.* = zx.columns.view(Cursor, scan.cursor);
                        next.cursor = zx.facade.ref(@FieldType(Reply, "cursor"), position);

                        if (scan.replacements.rows.len != 0 and position.phase != .Reject) {
                            const replacements = try host.temporary.create(Replacements);

                            replacements.* = .{
                                .visits = try host.temporary.dupe(u32, scan.replacements.visits),
                                .rows = try host.temporary.dupe(u32, scan.replacements.rows),
                            };

                            next.replacements = zx.facade.ref(@FieldType(Reply, "replacements"), replacements);
                        }

                        if (position.phase == .Reject) frame.close();
                    },
                    .RecoverVisit => next.recovered = switch (effect.kind.?) {
                        inline else => |kind| try frame.active.replay.recover(Round.memoKind(kind), ctx, @intCast(effect.body.?)),
                    },
                    .PublishReplay => {
                        frame.result = try Replay.Publication.apply(ctx, zx.facade.val(effect.replacements.?));

                        frame.close();

                        return next;
                    },
                    else => unreachable,
                }
            },
        }

        return next;
    }
};

fn close(self: *Self) void {
    switch (self.active) {
        .none => {},
        .round => |*round| round.close(self.ctx),
        .replay => |*replay| {
            replay.prepare_scratch.deinit();
            replay.scratch.deinit();
        },
    }

    self.active = .none;
}

const Round = struct {
    const Memo = @import("../memo.zig");
    const Function = @import("../function.zig");
    const Work = @import("../work.zig");
    const WorkRound = Work.Round;
    const PlanWriter = @import("../root.zig").PlanWriter;
    const visits = @import("visits.zig");

    arena: std.heap.ArenaAllocator,
    work_scratch: std.heap.ArenaAllocator,
    reuse_scratch: std.heap.ArenaAllocator,
    started: bool = false,
    plans: PlanWriter = undefined,
    columns: WorkRound.Frame = undefined,
    plan: Function.Plan = undefined,
    pub fn open(self: *Round, ctx: *Context, kind: RoundKind, initial: anytype) Error!void {
        const rounds = &ctx.rounds.?;
        const ahead = &rounds.ahead;
        const count: usize = @intCast(initial.cursor.count);

        @memcpy(rounds.queue.queued, initial.queued);
        @memcpy(rounds.queue.slots[0..count], initial.slots[0..count]);

        // Settle propagates caller->callee input guarantees and callee->caller outputs; top-down order reduces re-visits.
        if (kind == .Settle and ctx.replay.trace == null) std.mem.reverse(u64, rounds.queue.slots[0..count]);

        if (initial.guarantees) |guarantees| {
            _ = try reviseRevisions(ctx, rounds.settled, guarantees, true);

            @memcpy(ctx.summaries.storage.?.guarantees, guarantees);
        }

        if (initial.plans) |layout| self.plans = try PlanWriter.fromLayout(ctx.allocator, layout);

        switch (kind) {
            inline else => |phase| ahead.begin(memoKind(phase)),
        }

        self.started = true;

        self.columns = .{
            .outputs = ctx.summaries.output,
            .dirty = ahead.dirty,
            .revisions = switch (kind) {
                .Settle => rounds.settled,
                .Demand => demand: {
                    if (try reviseRevisions(ctx, rounds.demanded, rounds.demand_guarantees, false))
                        @memcpy(rounds.demand_guarantees, ctx.summaries.storage.?.guarantees);

                    break :demand rounds.demanded;
                },
                .Plan => null,
            },
            .plans = if (kind == .Plan) self.plans.target() else null,
        };

        if (ctx.replay.trace == null and kind != .Plan) {
            const revs = self.columns.revisions.?;
            const queued = rounds.queue.queued;
            const callees = ctx.calls.callees;

            switch (kind) {
                .Settle => for (queued, 0..) |*slot, b| {
                    if (slot.* != 0 and revs.unchanged(.settled, callees[b], b)) slot.* = 0;
                },
                .Demand => for (queued, 0..) |*slot, b| {
                    if (slot.* != 0 and revs.unchanged(.demanded, callees[b], b)) slot.* = 0;
                },
                .Plan => unreachable,
            }
        }
    }
    fn reviseRevisions(ctx: *Context, state: *WorkRound.Revisions, other: []const u8, settled: bool) Error!bool {
        var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);

        defer scratch.deinit();

        const allocator = scratch.allocator();
        const input_lengths = try allocator.alloc(u64, ctx.summaries.input.len);
        const output_lengths = try allocator.alloc(u64, ctx.summaries.output.len);

        for (ctx.summaries.input, input_lengths) |row, *len| len.* = row.len;
        for (ctx.summaries.output, output_lengths) |row, *len| len.* = row.len;

        const revise_fn = @import("generated_genz_exports").uniqueness_cold_revise;
        const ReviseInput = @typeInfo(@TypeOf(revise_fn)).@"fn".param_types[1].?;

        const revise_input: zx.facade.DerefOne(ReviseInput) = .{
            .current = ctx.summaries.storage.?.guarantees,
            .other = other,
            .input_lengths = input_lengths,
            .output_lengths = output_lengths,
            .settled = settled,
            .epoch = state.epoch,
            .inputs = state.inputs,
            .outputs = state.outputs,
            .visited = state.visited,
            .callees = ctx.calls.callees,
        };

        const result = revise_fn(allocator, zx.facade.ref(ReviseInput, &revise_input)) catch |err| return switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
            else => unreachable,
        };

        if (!result.changed) return false;

        state.epoch = @intCast(result.epoch);

        @memcpy(state.inputs, result.inputs);
        @memcpy(state.outputs, result.outputs);
        @memcpy(state.visited, result.visited);

        return true;
    }
    pub fn close(self: *Round, ctx: *Context) void {
        if (self.started) ctx.rounds.?.ahead.finish();

        self.arena.deinit();
        self.work_scratch.deinit();
        self.reuse_scratch.deinit();
    }

    pub fn visit(self: *Round, ctx: *Context, kind: RoundKind, body: usize) Error!?WorkRound.Feedback {
        const cache = ctx.memo;

        return switch (kind) {
            inline .Settle, .Demand => |phase| feedback: {
                const revisions = self.columns.revisions;
                const revision = if (revisions) |state| state.epoch else 0;

                if (revisions) |state| {
                    if (state.unchanged(memoKind(phase), ctx.calls.callees[body], body)) break :feedback null;
                }

                const result = try visits.foreground(memoKind(phase), ctx, cache, &self.arena, body, revisions);

                // Keep the pre-visit revision so a visit which changes its own inputs still reruns.
                if (revisions) |state| {
                    state.visited[body] = if (result.grew) 0 else revision;

                    if (result.grew) ctx.rounds.?.settled.visited[body] = 0;
                }

                break :feedback result;
            },
            .Plan => planned: {
                self.plan = try visits.foreground(.planned, ctx, cache, &self.arena, body, null);

                break :planned .{ .body = body, .changed = &.{}, .plan = std.mem.asBytes(&self.plan) };
            },
        };
    }
    pub fn visitBatch(self: *Round, ctx: *Context, kind: RoundKind, batch_arena: *std.heap.ArenaAllocator, bodies: []const u64) Error!visits.BatchResult {
        return switch (kind) {
            inline else => |phase| visits.batch(memoKind(phase), ctx, ctx.memo, batch_arena, &self.work_scratch, &self.reuse_scratch, bodies, self.columns.revisions),
        };
    }
    fn memoKind(comptime kind: RoundKind) Memo.Kind {
        return switch (kind) {
            .Settle => .settled,
            .Demand => .demanded,
            .Plan => .planned,
        };
    }
};

const Replay = struct {
    const compute = @import("visits.zig").Analysis;
    const Memo = @import("../memo.zig");
    const Growth = @import("../row_output.zig").Growth;

    scratch: std.heap.ArenaAllocator,
    prepare_scratch: std.heap.ArenaAllocator,
    growth: Growth.Rows = undefined,
    pub fn advance(self: *Replay, ctx: *Context, cursor: *const Cursor, recovered: ?u32) Error!Scan.scanning.ValueOutput {
        if (!self.scratch.reset(.{ .retain_with_limit = 4 << 20 })) return error.OutOfMemory;

        const result = try Scan.advance(ctx, &ctx.memo.trace.?, self.scratch.allocator(), cursor, recovered);

        self.growth = if (result.restored) |restored| zx.columns.view(Growth.Rows, restored.growth) else .{};

        return result;
    }
    pub fn recover(self: *Replay, comptime kind: Memo.Kind, ctx: *Context, body: usize) Error!u32 {
        const result = try compute.run(kind, false, .{
            .bodies = ctx.bodies,
            .slots = ctx.slots,
            .summaries = ctx.summaries,
            .body = body,
            .growth = &self.growth,
            .prepare_scratch = &self.prepare_scratch,
            .scratch = self.scratch.allocator(),
            .lasting = ctx.roundMemory(),
            .owner = ctx.memo.arena.allocator(),
            .restored_growth = kind == .demanded,
            .memo = ctx.memo,
        });

        return result.row.?;
    }
    const Publication = struct {
        const Function = @import("../function.zig");
        const Reads = Trace.OrderedRows.Binding("planned");
        const publishing = zx.facade.Operation(@import("generated_genz_analysis_facade"), "UniquenessShortcutPublish", "uniqueness_shortcut_publish");
        const Input = zx.facade.DerefOne(publishing.Input);

        pub fn apply(ctx: *Context, replacements: Replacements) Error!Result {
            const trace = &ctx.memo.trace.?;
            const replay = ctx.replay;
            const plans = ctx.memo.planned.values.items;
            const allocator = ctx.allocator;
            var recorded: Reads = undefined;
            var replacement: Reads = undefined;
            const View = zx.facade.DerefField(Input, "recorded");
            const rec_v = recorded.bind(View, &.{"value"}, trace.planned.entries.items);
            const rep_v = replacement.bind(View, &.{}, plans);

            const input: Input = .{
                .planned = trace.planned.starts,
                .order = trace.planned.order,
                .changed = replay.changed,
                .recorded = zx.facade.ref(@FieldType(Input, "recorded"), &rec_v),
                .replacements = zx.facade.ref(@FieldType(Input, "replacements"), &rep_v),
                .replacement_rows = replacements.rows,
            };

            const result = publishing.executeCanonical(allocator, input) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.Overflow => return error.OutOfMemory,
                else => unreachable,
            };

            const functions = try allocator.alloc(Function.Plan, result.functions.len);

            for (functions, result.functions) |*target, plan| target.* = Function.Plan.fromColumns(plan);

            for (replacements.visits, replacements.rows) |visit, row| {
                trace.planned.entries.items[visit].value = plans[row];
            }

            @memcpy(trace.identities, replay.identities);

            return .{ .functions = functions, .entry = Function.Plan.fromColumns(result.entry) };
        }
    };
    const Scan = struct {
        const updates = @import("../summaries.zig").Updates;
        const scanning = zx.facade.Operation(@import("generated_genz_analysis_facade"), "UniquenessShortcutScan", "uniqueness_shortcut_scan");
        const Input = zx.facade.DerefOne(scanning.Input);
        const ReplayIn = zx.facade.DerefField(Input, "replay");
        const Tables = zx.facade.DerefField(Input, "tables");
        const Recovery = zx.facade.DerefField(Input, "recovery");
        const Settlement = zx.facade.DerefField(Tables, "settled");
        const Demand = zx.facade.DerefField(Tables, "demanded");
        const Index = zx.facade.DerefField(Settlement, "index");
        const Views = Trace.OrderedRows;

        pub fn advance(ctx: *Context, trace: *const Trace, scratch: std.mem.Allocator, cursor: *const Cursor, recovered: ?u32) Error!scanning.ValueOutput {
            var settled: zx.memory.ListColumn = undefined;
            var demanded: zx.memory.ListColumn = undefined;
            var planned: zx.memory.ListColumn = undefined;
            var previous_settled: Views.Binding("settled") = undefined;
            var current_settled: Views.Binding("settled") = undefined;
            var previous_demanded: Views.Binding("demanded") = undefined;
            var current_demanded: Views.Binding("demanded") = undefined;
            const storage = ctx.summaries.storage.?;

            const replay_val: ReplayIn = .{
                .active = ctx.calls.active,
                .settled = trace.settled.starts,
                .demanded = trace.demanded.starts,
                .planned = trace.planned.starts,
                .changed = ctx.replay.changed,
                .demand_count = storage.demands.len,
                .cursor = zx.columns.pointer(@FieldType(ReplayIn, "cursor"), cursor),
            };

            const s_idx = bindIndex(&settled, &ctx.memo.settled, trace.settled);
            const s_tr = previous_settled.bind(zx.facade.DerefField(Settlement, "trace"), &.{"value"}, trace.settled.entries.items);
            const s_me = current_settled.bind(zx.facade.DerefField(Settlement, "memo"), &.{}, ctx.memo.settled.values.items);

            const s_val: Settlement = .{
                .index = zx.facade.ref(@FieldType(Settlement, "index"), &s_idx),
                .trace = zx.facade.ref(@FieldType(Settlement, "trace"), &s_tr),
                .memo = zx.facade.ref(@FieldType(Settlement, "memo"), &s_me),
            };

            const d_idx = bindIndex(&demanded, &ctx.memo.demanded, trace.demanded);
            const d_tr = previous_demanded.bind(zx.facade.DerefField(Demand, "trace"), &.{"value"}, trace.demanded.entries.items);
            const d_me = current_demanded.bind(zx.facade.DerefField(Demand, "memo"), &.{}, ctx.memo.demanded.values.items);

            const d_val: Demand = .{
                .index = zx.facade.ref(@FieldType(Demand, "index"), &d_idx),
                .trace = zx.facade.ref(@FieldType(Demand, "trace"), &d_tr),
                .memo = zx.facade.ref(@FieldType(Demand, "memo"), &d_me),
            };

            const p_idx = bindIndex(&planned, &ctx.memo.planned, trace.planned);

            const tables_val: Tables = .{
                .settled = zx.facade.ref(@FieldType(Tables, "settled"), &s_val),
                .demanded = zx.facade.ref(@FieldType(Tables, "demanded"), &d_val),
                .planned = zx.facade.ref(@FieldType(Tables, "planned"), &p_idx),
                .identities = std.mem.sliceAsBytes(ctx.bodies.identities),
            };

            const rec_val: Recovery = .{
                .callees = ctx.bodies.callees,
                .layout = zx.columns.pointer(@FieldType(Recovery, "layout"), storage.layout),
            };

            const input: Input = .{
                .replay = zx.facade.ref(@FieldType(Input, "replay"), &replay_val),
                .tables = zx.facade.ref(@FieldType(Input, "tables"), &tables_val),
                .recovery = zx.facade.ref(@FieldType(Input, "recovery"), &rec_val),
                .recovered = recovered,
            };

            const result = scanning.executeCanonical(scratch, input) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
                else => std.debug.panic("ownership replay scan failed: {s}", .{@errorName(err)}),
            };

            if (result.cleared) |cleared| @memcpy(storage.demands, cleared);
            if (result.digest) |digest| @memcpy(&ctx.memo.key, digest);

            for (result.hits) |hit| switch (hit.phase) {
                .Settled => ctx.memo.settled.values.items[hit.row].used = true,
                .Demanded => ctx.memo.demanded.values.items[hit.row].used = true,
                .Planned => ctx.memo.planned.values.items[hit.row].used = true,
                else => unreachable,
            };

            if (result.restored) |restored| {
                const summaries = ctx.summaries;

                updates.commit(summaries.input, summaries.output, restored.facts, null);
                updates.commit(summaries.inputs, summaries.outputs, restored.wants, null);
            }

            return result;
        }
        fn bindIndex(states: *zx.memory.ListColumn, table: anytype, visits: anytype) Index {
            states.* = zx.memory.borrowSliceColumn(&.{"state"}, visits.entries.items);

            return .{
                .keys = std.mem.sliceAsBytes(table.keys.items),
                .buckets = table.buckets,
                .states = zx.columns.pointer(@FieldType(Index, "states"), @as(*const zx.memory.ListColumn, states)),
                .order = visits.order,
            };
        }
    };
};
