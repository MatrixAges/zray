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
const program = @import("generated_uniqueness_program");
const Store = std.meta.Child(@FieldType(program.zx_pending, "store_0"));
const Exchange = std.meta.Child(Store);
const Request = std.meta.Child(std.meta.Child(@FieldType(Exchange, "request")));
pub const RoundKind = std.meta.Child(@FieldType(Request, "kind"));
const Cursor = std.meta.Child(@FieldType(Exchange, "cursor"));
const Feedback = std.meta.Child(std.meta.Child(@FieldType(Exchange, "feedback")));
const Replacements = std.meta.Child(@FieldType(Exchange, "replacements"));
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

    const input: std.meta.Child(program.Input) = .{
        .following = ctx.replay.trace != null,
        .recording = ctx.replay.recording != null,
    };

    const commit = execute: {
        var scratch = std.heap.ArenaAllocator.init(ctx.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const temporary = memory.allocator();

        var store: Store = &.{
            .request = null,
            .reply = false,
            .body = null,
            .grew = false,
            .exhausted = false,
            .feedback = null,
            .cursor = &.{ .body = 0, .visit = 0, .phase = .Start },
            .replacements = &.{ .visits = &.{}, .rows = &.{} },
            .recovered = null,
        };

        var host: Host = .{ .frame = &frame, .temporary = temporary, .store_0 = &store };

        break :execute program.executeIn(temporary, &input, &host) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };
    };

    ctx.release();

    if (commit) try ctx.commit();

    return frame.result;
}

const Host = struct {
    frame: *Self,
    temporary: std.mem.Allocator,
    store_0: *Store,
    pub fn commit(host: *Host, pending: anytype) Error!void {
        const exchange = pending.store_0 orelse return;
        const effect = exchange.request.?;
        const frame = host.frame;
        const ctx = frame.ctx;
        const replies = exchange.reply;
        var reply_memory = host.temporary;
        var next = exchange.*;

        switch (effect.step) {
            .OpenRounds => {
                var ahead = try ctx.prepareWorkers();
                const prepared = try Analysis.Work.open(ctx.workspace, ctx.roundMemory(), ctx.calls.callees, ctx.exported);

                ahead.memo_rows.init(ctx.bodies);

                ctx.rounds = .{ .work = prepared.work, .reverse = prepared.reverse, .ahead = ahead };
            },
            .BeginRound => {
                frame.active = .{ .round = .{ .arena = .init(ctx.workspace) } };

                try frame.active.round.open(ctx, effect.kind.?, effect.exhausted.?);
            },
            .ClaimBody => {
                const claim = try frame.active.round.claim(ctx, effect.kind.?, effect.previous);

                next.body = claim.body;
                next.grew = claim.grew;
                next.exhausted = claim.exhausted;
            },
            .VisitBody => {
                const round = &frame.active.round;
                const visit = try round.visit(ctx, effect.kind.?, @intCast(effect.body.?));

                // The next claim consumes the receipt before another visit resets the arena.
                reply_memory = round.arena.allocator();
                const feedback = try reply_memory.create(Feedback);

                feedback.* = .{
                    .body = visit.body,
                    .changed = visit.changed,
                    .levels = std.mem.sliceAsBytes(visit.levels),
                    .grew = visit.grew,
                    .plan = visit.plan,
                };

                next.feedback = feedback;
            },
            .FinishRound => {
                if (effect.publish.?) frame.result = frame.active.round.plans.result();

                frame.close();
            },
            .ScanReplay => {
                const cursor = effect.cursor.?.*;

                if (cursor.phase == .Start) frame.active = .{ .replay = .{ .scratch = .init(ctx.workspace) } };

                const scan = try frame.active.replay.advance(ctx, cursor, effect.recovered);
                const position = try host.temporary.create(Cursor);
                position.* = scan.cursor;
                next.cursor = position;

                if (scan.rows.len != 0 and position.phase != .Reject) {
                    const replacements = try host.temporary.create(Replacements);

                    replacements.* = .{
                        .visits = try host.temporary.dupe(u32, scan.visits),
                        .rows = try host.temporary.dupe(u32, scan.rows),
                    };

                    next.replacements = replacements;
                }

                if (position.phase == .Reject) frame.close();
            },
            .RecoverVisit => next.recovered = try frame.active.replay.recover(ctx, effect.cursor.?.*),
            .PublishReplay => {
                frame.result = try Replay.Publication.apply(ctx, effect.replacements.?.*);

                frame.close();
            },
        }

        if (replies) {
            const saved = try reply_memory.create(Exchange);

            saved.* = next;
            host.store_0.* = saved;
        } else {
            host.store_0.* = exchange;
        }
    }
};

fn close(self: *Self) void {
    switch (self.active) {
        .none => {},
        .round => |*round| round.close(self.ctx),
        .replay => |*replay| replay.close(),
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
    started: bool = false,
    plans: PlanWriter = undefined,
    columns: WorkRound.Frame = undefined,
    plan: Function.Plan = undefined,
    pub fn open(self: *Round, ctx: *Context, kind: RoundKind, exhausted: bool) Error!void {
        const rounds = &ctx.rounds.?;

        switch (kind) {
            inline else => |phase| {
                self.plans = (try rounds.work.prepare(ctx.summaries, ctx.calls.active, rounds.reverse.known, @field(WorkRound.Phase, @tagName(phase)), exhausted, ctx.allocator)) orelse undefined;

                rounds.ahead.begin(memoKind(phase));
            },
        }

        self.started = true;

        self.columns = .{
            .active = ctx.calls.active,
            .outputs = ctx.summaries.output,
            .dirty = rounds.ahead.dirty,
            .callers = rounds.reverse.callers,
            .plans = if (kind == .Plan) self.plans.target() else null,
        };
    }

    pub fn close(self: *Round, ctx: *Context) void {
        if (self.started) ctx.rounds.?.ahead.finish();

        self.arena.deinit();
    }
    pub fn claim(self: *Round, ctx: *Context, kind: RoundKind, previous: ?*const Feedback) Error!Work.Claim {
        const rounds = &ctx.rounds.?;
        const following = ctx.replay.trace != null;
        const feedback = if (previous) |value| zx.columns.pointer(Work.Receipt, value) else null;

        return switch (kind) {
            inline else => |phase| try rounds.work.advance(memoKind(phase), @field(WorkRound.Phase, @tagName(phase)), &self.columns, feedback, following, &rounds.ahead, ctx.memo),
        };
    }
    pub fn visit(self: *Round, ctx: *Context, kind: RoundKind, body: usize) Error!WorkRound.Feedback {
        return switch (kind) {
            .Settle => try visits.settle(ctx, &self.arena, body),
            .Demand => try visits.demand(ctx, &self.arena, body),
            .Plan => planned: {
                self.plan = try visits.plan(ctx, &self.arena, body);

                break :planned .{ .body = body, .changed = &.{}, .plan = std.mem.asBytes(&self.plan) };
            },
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
    const compute = @import("visits.zig").Analysis.Compute;
    const Memo = @import("../memo.zig");
    const Growth = @import("../row_output.zig").Growth;

    scratch: std.heap.ArenaAllocator,
    growth: Growth.Rows = undefined,
    pub fn close(self: *Replay) void {
        self.scratch.deinit();
    }

    pub fn advance(self: *Replay, ctx: *Context, cursor: Cursor, recovered: ?u32) Error!Scan.Prepared {
        if (!self.scratch.reset(.retain_capacity)) return error.OutOfMemory;

        const next = try Scan.advance(ctx, &ctx.memo.trace.?, self.scratch.allocator(), cursor, recovered);

        self.growth = next.growth;

        return next;
    }
    pub fn recover(self: *Replay, ctx: *Context, cursor: Cursor) Error!u32 {
        const body: usize = @intCast(cursor.body);
        const scratch = self.scratch.allocator();

        return switch (cursor.phase) {
            .Settled => prepare(.settled, ctx, body, &self.growth, scratch),
            .Demanded => prepare(.demanded, ctx, body, &self.growth, scratch),
            .Planned => prepare(.planned, ctx, body, &self.growth, scratch),
            else => unreachable,
        };
    }

    fn prepare(comptime kind: Memo.Kind, ctx: *Context, body: usize, growth: *Growth.Store, scratch: std.mem.Allocator) Error!u32 {
        const result = try compute.run(kind, false, .{
            .bodies = ctx.bodies,
            .slots = ctx.slots,
            .summaries = ctx.summaries,
            .body = body,
            .growth = growth,
            .scratch = scratch,
            .lasting = ctx.roundMemory(),
            .owner = ctx.memo.arena.allocator(),
            .restored_growth = kind == .demanded,
            .memo = ctx.memo,
        });

        return result.row.?;
    }
    const Publication = struct {
        const Function = @import("../function.zig");
        const Reads = Trace.OrderedRows.Planned;
        const publishing = @import("generated_uniqueness_shortcut_publish");
        const Input = std.meta.Child(publishing.Input);

        pub fn apply(ctx: *Context, replacements: Replacements) Error!Result {
            const trace = &ctx.memo.trace.?;
            const replay = ctx.replay;
            const plans = ctx.memo.planned.values.items;
            const allocator = ctx.allocator;
            const recorded = Reads.init(&.{"value"}, trace.planned.entries.items);
            const replacement = Reads.init(&.{}, plans);
            const View = std.meta.Child(@FieldType(Input, "recorded"));

            const input: Input = .{
                .planned = trace.planned.starts,
                .order = trace.planned.order,
                .changed = replay.changed,
                .recorded = &recorded.view(View),
                .replacements = &replacement.view(View),
                .replacement_rows = replacements.rows,
            };

            const result = publishing.executeIn(allocator, &input) catch |err| switch (@as(anyerror, err)) {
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
        const scanning = @import("generated_uniqueness_shortcut_scan");
        const Input = std.meta.Child(scanning.Input);
        const Tables = std.meta.Child(@FieldType(Input, "tables"));
        const Settlement = std.meta.Child(@FieldType(Tables, "settled"));
        const Demand = std.meta.Child(@FieldType(Tables, "demanded"));
        const DemandBinding = Views.Demanded.Binding(std.meta.Child(@FieldType(Demand, "trace")));
        const Index = std.meta.Child(@FieldType(Settlement, "index"));
        const Probe = std.meta.Child(@FieldType(Index, "table"));
        const Views = @import("../trace.zig").OrderedRows;
        pub const Prepared = struct { cursor: Cursor, growth: Growth.Rows, visits: []const u32, rows: []const u32 };

        pub fn advance(ctx: *Context, trace: *const Trace, scratch: std.mem.Allocator, cursor: Cursor, recovered: ?u32) Error!Prepared {
            var settled: BoundIndex = undefined;
            var demanded: BoundIndex = undefined;
            var planned: BoundIndex = undefined;

            settled.init(&ctx.memo.settled, trace.settled);
            demanded.init(&ctx.memo.demanded, trace.demanded);
            planned.init(&ctx.memo.planned, trace.planned);

            const previous_settled = Views.Settled.init(&.{"value"}, trace.settled.entries.items);
            const current_settled = Views.Settled.init(&.{}, ctx.memo.settled.values.items);
            const previous_demanded = Views.Demanded.init(&.{"value"}, trace.demanded.entries.items);
            const current_demanded = Views.Demanded.init(&.{}, ctx.memo.demanded.values.items);
            var previous_binding: DemandBinding = undefined;
            var current_binding: DemandBinding = undefined;
            const digests = zx.memory.borrowNestedColumn(Memo.Digest, &.{}, ctx.bodies.identities);
            const storage = ctx.summaries.storage.?;

            const input: Input = .{
                .replay = &.{
                    .active = ctx.calls.active,
                    .settled = trace.settled.starts,
                    .demanded = trace.demanded.starts,
                    .planned = trace.planned.starts,
                    .changed = ctx.replay.changed,
                    .demand_count = storage.demands.len,
                    .cursor = zx.columns.pointer(@FieldType(std.meta.Child(@FieldType(Input, "replay")), "cursor"), &cursor),
                },
                .tables = &.{
                    .settled = &.{
                        .index = &settled.view(),
                        .trace = &previous_settled.view(std.meta.Child(@FieldType(Settlement, "trace"))),
                        .memo = &current_settled.view(std.meta.Child(@FieldType(Settlement, "memo"))),
                    },
                    .demanded = &.{
                        .index = &demanded.view(),
                        .trace = &previous_binding.init(&previous_demanded),
                        .memo = &current_binding.init(&current_demanded),
                    },
                    .planned = &planned.view(),
                    .identities = @ptrCast(&digests),
                    .digest_width = @sizeOf(Memo.Digest),
                },
                .recovery = &.{
                    .callees = ctx.bodies.callees,
                    .layout = zx.columns.pointer(@FieldType(std.meta.Child(@FieldType(Input, "recovery")), "layout"), storage.layout),
                },
                .recovered = recovered,
            };

            const result = scanning.executeIn(scratch, &input) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
                else => std.debug.panic("ownership replay scan failed: {s}", .{@errorName(err)}),
            };

            const growth = if (result.restored) |restored| try @import("../row_output.zig").growth(scratch, restored.growth) else Growth.Rows{};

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

                updates.commit(summaries.input, summaries.output, restored.facts);
                updates.commit(summaries.inputs, summaries.outputs, restored.wants);
            }

            return .{
                .cursor = zx.columns.view(Cursor, result.cursor),
                .growth = growth,
                .visits = result.replacements.visits,
                .rows = result.replacements.rows,
            };
        }

        const BoundIndex = struct {
            states: zx.memory.ListColumn,
            probe: Probe,
            order: []const u32,
            fn init(self: *@This(), table: anytype, visits: anytype) void {
                self.states = zx.memory.borrowSliceColumn(&.{"state"}, visits.entries.items);
                self.probe = table.probe(Probe);
                self.order = visits.order;
            }
            fn view(self: *const @This()) Index {
                return .{ .table = &self.probe, .states = @ptrCast(&self.states), .order = self.order };
            }
        };
    };
};
