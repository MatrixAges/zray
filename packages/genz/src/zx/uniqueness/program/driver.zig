const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Analysis = @import("../root.zig");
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
const Feedback = std.meta.Elem(zx.facade.DerefOptionalField(Reply, "feedbacks"));
const RevisionsView = zx.facade.DerefField(Reply, "settled_revs");
const Dispatch = zx.facade.DerefField(ProgramInput, "dispatch");
const Buffers = zx.facade.DerefField(Reply, "queue");
const Error = @import("../root.zig").Error;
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
        try Analysis.Basis.bodyHashes(ctx.temporary, preparation.program, ctx.calls.active, shared[0..@sizeOf(Trace.Digest)], preparation.basis.contents)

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

    var shortcut_state: ShortcutState = .{};

    const input: ProgramInput = .{
        .following = ctx.replay.trace != null,
        .recording = ctx.replay.recording != null,
        .graph = zx.facade.ref(@FieldType(ProgramInput, "graph"), &graph_val),
        .dispatch = zx.facade.ref(@FieldType(ProgramInput, "dispatch"), &dispatch_val),
        .shortcut = if (ctx.replay.trace) |trace| blk: {
            shortcut_state.bindAll(ctx, trace);

            break :blk zx.facade.ref(@FieldType(ProgramInput, "shortcut"), &shortcut_state.config_val);
        } else null,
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

        var host: Host = .{
            .frame = &frame,
            .temporary = temporary,
            .scope = &scope,
            .step_arenas = &step_arenas,
            .batch_arenas = &batch_arenas,
            .shortcut = if (ctx.replay.trace != null) &shortcut_state else null,
        };

        var request: ProgramRun = .{ .source = zx.facade.ref(@FieldType(ProgramRun, "source"), &input), .progress = null };
        var outcome = try stepProgram(scope.allocator(), request);

        while (outcome.pending) |pending| {
            const reply = try host.respond(pending.request);
            const prog: Progress = .{ .pending = pending, .reply = zx.facade.ref(@FieldType(Progress, "reply"), &reply) };

            request.progress = zx.facade.ref(@FieldType(ProgramRun, "progress"), &prog);
            outcome = try stepProgram(scope.allocator(), request);
        }

        if (outcome.shortcut_plans) |plans| {
            if (outcome.shortcut_digest) |digest| @memcpy(&ctx.memo.key, digest);
            if (outcome.shortcut_hits) |hits| Replay.markHits(ctx.memo, hits);

            frame.result = try Replay.copyPlans(ctx.allocator, plans);
            const trace = &ctx.memo.trace.?;

            if (outcome.shortcut_replacements) |replacements| {
                const planned = ctx.memo.planned.values.items;

                for (replacements.visits, replacements.rows) |visit, row| {
                    trace.planned.entries.items[visit].value = planned[row];
                }
            }

            @memcpy(trace.identities, ctx.replay.identities);
        }

        break :execute outcome.commit.?;
    };

    ctx.release();

    if (commit) try ctx.commit();

    return frame.result;
}

fn stepProgram(allocator: std.mem.Allocator, input: ProgramRun) Error!program.ValueOutput {
    return program.executeCanonical(allocator, input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => error.OutOfMemory,
        error.IntegerOverflow, error.Overflow, error.TableFull => error.InternalOverflow,
        else => unreachable,
    };
}

const Host = struct {
    frame: *Self,
    temporary: std.mem.Allocator,
    scope: *zx.memory.ArenaScope,
    step_arenas: *[2]std.heap.ArenaAllocator,
    batch_arenas: *[2]std.heap.ArenaAllocator,
    shortcut: ?*ShortcutState = null,
    step_slot: u1 = 0,
    current_kind: ?RoundKind = null,
    settled_revs_view: RevisionsView = .{ .epoch = 1, .inputs = &.{}, .outputs = &.{}, .visited = &.{} },
    demanded_revs_view: RevisionsView = .{ .epoch = 1, .inputs = &.{}, .outputs = &.{}, .visited = &.{} },
    const empty_queue: Buffers = .{ .queued = &.{} };

    fn emptyReply(host: *Host) Reply {
        var reply: Reply = .{
            .queue = zx.facade.ref(@FieldType(Reply, "queue"), &empty_queue),
            .following = false,
            .settled_revs = undefined,
            .demanded_revs = undefined,
            .current_guarantees = host.frame.ctx.summaries.storage.?.guarantees,
            .demand_guarantees = &.{},
            .feedbacks = null,
            .recovered = null,
            .shortcut_tables = null,
            .replacement_plans = null,
        };

        host.syncRevs(&reply);

        return reply;
    }
    fn syncRevs(host: *Host, reply: *Reply) void {
        const ctx = host.frame.ctx;
        reply.current_guarantees = ctx.summaries.storage.?.guarantees;

        if (ctx.rounds) |*rounds| {
            host.settled_revs_view = .{ .epoch = rounds.settled.epoch, .inputs = rounds.settled.inputs, .outputs = rounds.settled.outputs, .visited = rounds.settled.visited };
            host.demanded_revs_view = .{ .epoch = rounds.demanded.epoch, .inputs = rounds.demanded.inputs, .outputs = rounds.demanded.outputs, .visited = rounds.demanded.visited };
            reply.demand_guarantees = rounds.demand_guarantees;
        }

        reply.settled_revs = zx.facade.ref(@FieldType(Reply, "settled_revs"), &host.settled_revs_view);
        reply.demanded_revs = zx.facade.ref(@FieldType(Reply, "demanded_revs"), &host.demanded_revs_view);
    }

    fn respond(host: *Host, effect: anytype) Error!Reply {
        const frame = host.frame;
        const ctx = frame.ctx;
        var next = host.emptyReply();

        switch (effect.step) {
            .OpenRounds => {
                if (effect.cleared) |cleared| {
                    const demands = ctx.summaries.storage.?.demands;

                    if (demands.ptr != cleared.ptr) @memcpy(demands, cleared);
                }

                if (effect.hits) |hits| Replay.markHits(ctx.memo, hits);
                if (frame.active == .replay) frame.close();
                try ctx.prepareWorkers();

                var memo_rows: Analysis.Memo.BodyRows = undefined;

                memo_rows.init(ctx.bodies);

                const memory = ctx.roundMemory();
                const count = ctx.calls.active.len;

                ctx.rounds = .{
                    .memo_rows = memo_rows,
                    .queued = try memory.alloc(u8, count),
                    .settled = try Context.Revisions.init(memory, count),
                    .demanded = try Context.Revisions.init(memory, count),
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
                        var empty_peaks: [0]usize = .{};
                        const peaks: []usize = if (zx.profile.isEnabled()) try ctx.temporary.alloc(usize, active_len) else &empty_peaks;

                        if (peaks.len != 0) @memset(peaks, 0);

                        const PrebuildCtx = struct {
                            ctx: *Context,
                            active: []const usize,
                            peaks: []usize,
                            failed: std.atomic.Value(bool) = .init(false),
                            fn run(self: *@This(), worker: *Analysis.Worker, i: u32) void {
                                if (self.failed.load(.monotonic)) return;

                                const body_idx = self.active[i];
                                const peak_out = if (self.peaks.len != 0) &self.peaks[i] else null;

                                _ = self.ctx.bodies.units[body_idx].factsWithPeak(worker.lasting.allocator(), &worker.prepare_scratch, Bodies.View.at(self.ctx.bodies.program, body_idx), self.ctx.slots, self.ctx.summaries, peak_out) catch {
                                    self.failed.store(true, .release);
                                };
                            }
                        };

                        var pctx: PrebuildCtx = .{ .ctx = ctx, .active = active[0..active_len], .peaks = peaks };

                        ctx.workers.?.runBatch(PrebuildCtx, PrebuildCtx.run, &pctx, @intCast(active_len));

                        if (pctx.failed.load(.acquire)) return error.OutOfMemory;

                        if (peaks.len != 0) {
                            var prebuild_peaks: @import("visits.zig").ProfilePeaks = .{};

                            for (pctx.active, peaks) |body_idx, peak| prebuild_peaks.record(body_idx, peak, 0);

                            prebuild_peaks.print("prebuild", ctx.bodies.program.functions.files, active_len);
                        }
                    }
                }

                host.syncRevs(&next);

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

                if (effect.rev_reset) |reset| {
                    const rev_state = if (effect.kind.? == .Demand) &rounds.demanded else &rounds.settled;

                    rev_state.epoch = reset.epoch;

                    if (rev_state.inputs.ptr != reset.inputs.ptr) @memcpy(rev_state.inputs, reset.inputs);
                    if (rev_state.outputs.ptr != reset.outputs.ptr) @memcpy(rev_state.outputs, reset.outputs);
                    if (rev_state.visited.ptr != reset.visited.ptr) @memcpy(rev_state.visited, reset.visited);
                }

                try frame.active.round.open(ctx, effect.kind.?, effect.initial.?);

                if (effect.rev_reset) |reset| {
                    if (reset.save_demand_guarantees) @memcpy(rounds.demand_guarantees, ctx.summaries.storage.?.guarantees);
                }

                const queue = try host.temporary.create(Buffers);
                queue.* = .{ .queued = rounds.queued };
                next.queue = zx.facade.ref(@FieldType(Reply, "queue"), queue);
                next.following = ctx.replay.trace != null;
                host.step_slot = 0;
                _ = host.step_arenas[0].reset(.{ .retain_with_limit = 128 << 10 });
                _ = host.step_arenas[1].reset(.{ .retain_with_limit = 128 << 10 });
                _ = host.batch_arenas[0].reset(.{ .retain_with_limit = 64 << 10 });
                _ = host.batch_arenas[1].reset(.{ .retain_with_limit = 64 << 10 });
                host.scope.active = host.step_arenas[0].allocator();

                host.syncRevs(&next);
            },
            .VisitBatch => {
                const round = &frame.active.round;
                const rounds = &ctx.rounds.?;

                if (effect.rev_write) |write| {
                    const rev_state = if (effect.kind.? == .Demand) &rounds.demanded else &rounds.settled;

                    rev_state.epoch = write.next_epoch;

                    for (write.inputs) |row| rev_state.inputs[row] = write.next_epoch;
                    for (write.outputs) |row| rev_state.outputs[row] = write.next_epoch;
                    for (write.visited) |body| rev_state.visited[body] = write.visit_epoch;

                    for (write.reset_visited) |body| {
                        rev_state.visited[body] = 0;
                        rounds.settled.visited[body] = 0;
                    }

                    host.syncRevs(&next);
                }

                if (effect.batch_updates) |batch_updates| {
                    Analysis.Summaries.Updates.commit(ctx.summaries.input, ctx.summaries.output, batch_updates);
                }

                if (effect.queued_bodies) |queued| {
                    for (queued) |b| rounds.queued[b] = 1;
                }

                if (effect.dequeued_bodies) |dequeued| {
                    for (dequeued) |b| rounds.queued[b] = 0;
                }

                if (effect.plan_writes) |writes| {
                    const target = round.plan_target.?;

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

                if (ctx.skip_demand and effect.kind.? == .Demand) {
                    const feedbacks = try batch_alloc.alloc(Feedback, bodies.len);

                    for (bodies, feedbacks) |body, *fb| {
                        fb.* = .{
                            .body = body,
                            .changed = &.{},
                            .changed_inputs = &.{},
                            .changed_outputs = &.{},
                            .levels = &.{},
                            .grew = false,
                            .plan = null,
                        };
                    }

                    next.feedbacks = feedbacks;
                } else {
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
                                    .changed_inputs = &.{},
                                    .changed_outputs = &.{},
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
                                    .changed_inputs = item.changed_inputs,
                                    .changed_outputs = item.changed_outputs,
                                    .levels = std.mem.sliceAsBytes(item.levels),
                                    .grew = item.grew,
                                    .plan = null,
                                };
                            }

                            next.feedbacks = feedbacks;
                        },
                    }
                }

                next.following = ctx.replay.trace != null;
            },
            .FinishRound => {
                if (effect.publish.?) frame.result = frame.active.round.plans.result();

                var lasting_bytes: usize = 0;

                if (ctx.workers) |*workers| {
                    for (workers.workers) |*w| lasting_bytes += w.lasting.queryCapacity();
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
            .RecoverVisit => {
                if (frame.active != .replay) frame.active = .{ .replay = .{
                    .scratch = .init(ctx.workspace),
                    .prepare_scratch = .init(ctx.workspace),
                } };

                if (!frame.active.replay.scratch.reset(.{ .retain_with_limit = 4 << 20 })) return error.OutOfMemory;

                if (effect.cleared) |cleared| {
                    const demands = ctx.summaries.storage.?.demands;

                    if (demands.ptr != cleared.ptr) @memcpy(demands, cleared);
                }

                if (effect.digest) |digest| @memcpy(&ctx.memo.key, digest);
                if (effect.hits) |hits| Replay.markHits(ctx.memo, hits);

                if (effect.restored) |restored| {
                    const summaries = ctx.summaries;

                    Analysis.Summaries.Updates.commit(summaries.input, summaries.output, restored.facts);
                    Analysis.Summaries.Updates.commit(summaries.inputs, summaries.outputs, restored.wants);

                    frame.active.replay.growth = zx.columns.view(Analysis.Memo.GrowthRows, restored.growth);
                } else {
                    frame.active.replay.growth = .{};
                }

                next.recovered = switch (effect.kind.?) {
                    inline else => |kind| try frame.active.replay.recover(Round.memoKind(kind), ctx, @intCast(effect.body.?)),
                };

                if (host.shortcut) |shortcut| {
                    shortcut.bindTables(ctx, &ctx.memo.trace.?);

                    next.shortcut_tables = zx.facade.ref(@FieldType(Reply, "shortcut_tables"), &shortcut.tables_val);

                    shortcut.bindReplacementPlans(ctx.memo);

                    next.replacement_plans = zx.facade.ref(@FieldType(Reply, "replacement_plans"), &shortcut.replacement_plans_val);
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
    const PlanWriter = @import("../root.zig").PlanWriter;
    const visits = @import("visits.zig");

    arena: std.heap.ArenaAllocator,
    work_scratch: std.heap.ArenaAllocator,
    reuse_scratch: std.heap.ArenaAllocator,
    plans: PlanWriter = undefined,
    plan_target: ?PlanWriter.PlanTarget = null,
    pub fn open(self: *Round, ctx: *Context, kind: RoundKind, initial: anytype) Error!void {
        const rounds = &ctx.rounds.?;

        if (rounds.queued.ptr != initial.queued.ptr) @memcpy(rounds.queued, initial.queued);

        if (initial.guarantees) |guarantees| {
            const dst = ctx.summaries.storage.?.guarantees;

            if (dst.ptr != guarantees.ptr) @memcpy(dst, guarantees);
        }

        if (initial.plans) |layout| self.plans = try PlanWriter.fromLayout(ctx.allocator, layout);

        self.plan_target = if (kind == .Plan) self.plans.target() else null;
    }

    pub fn close(self: *Round, ctx: *Context) void {
        if (ctx.workers) |*workers| workers.resetRound();

        self.arena.deinit();
        self.work_scratch.deinit();
        self.reuse_scratch.deinit();
    }

    pub fn visitBatch(self: *Round, ctx: *Context, kind: RoundKind, batch_arena: *std.heap.ArenaAllocator, bodies: []const u64) Error!visits.BatchResult {
        return switch (kind) {
            inline else => |phase| visits.batch(memoKind(phase), ctx, ctx.memo, batch_arena, &self.work_scratch, &self.reuse_scratch, bodies),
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
    const Function = @import("../function.zig");

    scratch: std.heap.ArenaAllocator,
    prepare_scratch: std.heap.ArenaAllocator,
    growth: Memo.GrowthRows = .{},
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

    fn markHits(memo: *Memo, hits: anytype) void {
        for (hits) |hit| switch (hit.phase) {
            .Settled => memo.settled.values.items[hit.row].used = true,
            .Demanded => memo.demanded.values.items[hit.row].used = true,
            .Planned => memo.planned.values.items[hit.row].used = true,
            else => unreachable,
        };
    }
    fn copyPlans(allocator: std.mem.Allocator, ready: anytype) Error!Result {
        const functions = try allocator.alloc(Function.Plan, ready.functions.len);

        for (functions, ready.functions) |*target, raw| target.* = try copyPlan(allocator, raw);

        return .{ .functions = functions, .entry = try copyPlan(allocator, ready.entry) };
    }
    fn copyPlan(allocator: std.mem.Allocator, raw: anytype) Error!Function.Plan {
        const paths = try allocator.alloc([]const u32, raw.renewals.paths.len);

        for (paths, raw.renewals.paths) |*dst, src| dst.* = try allocator.dupe(u32, src);

        return .{
            .flags = try allocator.dupe(Function.Flags, std.mem.bytesAsSlice(Function.Flags, raw.flags)),
            .renewals = .{ .keys = try allocator.dupe(u64, raw.renewals.keys), .paths = paths },
            .transfers = try allocator.dupe(u64, raw.transfers),
            .slot_first = try allocator.dupe(u32, raw.slot_first),
        };
    }
};

const ShortcutState = struct {
    const Shortcut = zx.facade.DerefOptionalField(ProgramInput, "shortcut");
    const Tables = zx.facade.DerefField(Shortcut, "tables");
    const Recovery = zx.facade.DerefField(Shortcut, "recovery");
    const Settlement = zx.facade.DerefField(Tables, "settled");
    const Demand = zx.facade.DerefField(Tables, "demanded");
    const Index = zx.facade.DerefField(Settlement, "index");
    const PlanReads = zx.facade.DerefField(Shortcut, "recorded_plans");
    const Views = Trace.OrderedRows;

    settled_col: zx.memory.ListColumn = undefined,
    demanded_col: zx.memory.ListColumn = undefined,
    planned_col: zx.memory.ListColumn = undefined,
    prev_settled: Views.Binding("settled") = undefined,
    curr_settled: Views.Binding("settled") = undefined,
    prev_demanded: Views.Binding("demanded") = undefined,
    curr_demanded: Views.Binding("demanded") = undefined,
    recorded_plans_bind: Views.Binding("planned") = undefined,
    replacement_plans_bind: Views.Binding("planned") = undefined,
    s_idx: Index = undefined,
    d_idx: Index = undefined,
    p_idx: Index = undefined,
    s_tr: zx.facade.DerefField(Settlement, "trace") = undefined,
    s_me: zx.facade.DerefField(Settlement, "memo") = undefined,
    s_val: Settlement = undefined,
    d_tr: zx.facade.DerefField(Demand, "trace") = undefined,
    d_me: zx.facade.DerefField(Demand, "memo") = undefined,
    d_val: Demand = undefined,
    tables_val: Tables = undefined,
    rec_val: Recovery = undefined,
    recorded_plans_val: PlanReads = undefined,
    replacement_plans_val: PlanReads = undefined,
    config_val: Shortcut = undefined,
    fn bindAll(self: *ShortcutState, ctx: *Context, trace: *const Trace) void {
        const storage = ctx.summaries.storage.?;

        self.bindTables(ctx, trace);

        self.rec_val = .{ .callees = ctx.bodies.callees, .layout = zx.columns.pointer(@FieldType(Recovery, "layout"), storage.layout) };
        self.recorded_plans_val = self.recorded_plans_bind.bind(PlanReads, &.{"value"}, trace.planned.entries.items);

        self.bindReplacementPlans(ctx.memo);

        self.config_val = .{
            .tables = zx.facade.ref(@FieldType(Shortcut, "tables"), &self.tables_val),
            .recovery = zx.facade.ref(@FieldType(Shortcut, "recovery"), &self.rec_val),
            .demand_count = storage.demands.len,
            .trace_settled = trace.settled.starts,
            .trace_demanded = trace.demanded.starts,
            .trace_planned = trace.planned.starts,
            .changed = ctx.replay.changed,
            .recorded_plans = zx.facade.ref(@FieldType(Shortcut, "recorded_plans"), &self.recorded_plans_val),
            .replacement_plans = zx.facade.ref(@FieldType(Shortcut, "replacement_plans"), &self.replacement_plans_val),
        };
    }

    fn bindTables(self: *ShortcutState, ctx: *Context, trace: *const Trace) void {
        self.s_idx = bindIndex(&self.settled_col, &ctx.memo.settled, trace.settled);
        self.s_tr = self.prev_settled.bind(zx.facade.DerefField(Settlement, "trace"), &.{"value"}, trace.settled.entries.items);
        self.s_me = self.curr_settled.bind(zx.facade.DerefField(Settlement, "memo"), &.{}, ctx.memo.settled.values.items);

        self.s_val = .{
            .index = zx.facade.ref(@FieldType(Settlement, "index"), &self.s_idx),
            .trace = zx.facade.ref(@FieldType(Settlement, "trace"), &self.s_tr),
            .memo = zx.facade.ref(@FieldType(Settlement, "memo"), &self.s_me),
        };

        self.d_idx = bindIndex(&self.demanded_col, &ctx.memo.demanded, trace.demanded);
        self.d_tr = self.prev_demanded.bind(zx.facade.DerefField(Demand, "trace"), &.{"value"}, trace.demanded.entries.items);
        self.d_me = self.curr_demanded.bind(zx.facade.DerefField(Demand, "memo"), &.{}, ctx.memo.demanded.values.items);

        self.d_val = .{
            .index = zx.facade.ref(@FieldType(Demand, "index"), &self.d_idx),
            .trace = zx.facade.ref(@FieldType(Demand, "trace"), &self.d_tr),
            .memo = zx.facade.ref(@FieldType(Demand, "memo"), &self.d_me),
        };

        self.p_idx = bindIndex(&self.planned_col, &ctx.memo.planned, trace.planned);

        self.tables_val = .{
            .settled = zx.facade.ref(@FieldType(Tables, "settled"), &self.s_val),
            .demanded = zx.facade.ref(@FieldType(Tables, "demanded"), &self.d_val),
            .planned = zx.facade.ref(@FieldType(Tables, "planned"), &self.p_idx),
            .identities = std.mem.sliceAsBytes(ctx.bodies.identities),
        };
    }

    fn bindReplacementPlans(self: *ShortcutState, memo: *const Analysis.Memo) void {
        self.replacement_plans_val = self.replacement_plans_bind.bind(PlanReads, &.{}, memo.planned.values.items);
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
