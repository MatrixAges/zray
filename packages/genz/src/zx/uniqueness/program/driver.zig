const std = @import("std");
const ir = @import("zx").ir;
const Analysis = @import("../root.zig");
const Ahead = @import("../ahead.zig");
const Identity = @import("../identity.zig");
const Trace = @import("../trace.zig");
const Bodies = @import("bodies.zig");
const Context = @import("../root.zig").Context;
const Result = Analysis.Result;
const program = @import("generated_uniqueness_program");
const Store = std.meta.Child(@FieldType(program.zx_pending, "store_0"));
const Exchange = std.meta.Child(Store);
const Request = std.meta.Child(std.meta.Child(@FieldType(Exchange, "request")));
pub const RoundKind = std.meta.Child(@FieldType(Request, "kind"));
pub const ReplayPhase = @FieldType(Exchange, "phase");
const Error = std.mem.Allocator.Error;
const Self = @This();

pub const Preparation = struct {
    program: *const ir.Program,
    basis: *const Analysis.Basis,
    return_allocations: []const bool,
    summary_allocator: std.mem.Allocator,
};

ctx: *Context,
preparation: Preparation,
shared_identity: Trace.Digest = undefined,
identities: []const Trace.Digest = &.{},
ahead: Ahead = undefined,
result: Result = .{ .functions = &.{}, .entry = .{ .flags = &.{} } },
active: union(enum) { none, round: Round, replay: Replay } = .none,
pub fn run(ctx: *Context, preparation: Preparation) Error!Result {
    var frame: Self = .{ .ctx = ctx, .preparation = preparation };

    defer frame.close();

    const input: std.meta.Child(program.Input) = .{
        .persistent = ctx.memo.persistent,
        .recording = ctx.memo.record_trace,
    };

    const commit = execute: {
        var scratch = std.heap.ArenaAllocator.init(ctx.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const temporary = memory.allocator();

        var store: Store = &.{
            .request = null,
            .available = false,
            .body = null,
            .grew = false,
            .exhausted = false,
            .phase = .Start,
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

        const reply = switch (effect.step) {
            .PrepareReplay, .ClaimBody, .ScanReplay, .RecoverVisit => try host.temporary.create(Exchange),
            else => null,
        };

        var next = exchange.*;

        switch (effect.step) {
            .PrepareStorage => try frame.prepareStorage(),
            .PrepareIdentities => try frame.prepareIdentities(),
            .PrepareReplay => next.available = try frame.prepareReplay(),
            .PrepareBodies => ctx.bodies.* = try Bodies.init(ctx.temporary, frame.preparation.program, ctx.calls.callees, frame.identities),
            .PrepareWorkers => frame.ahead = try ctx.prepareWorkers(),
            .PrepareQueue => try frame.prepareQueue(),
            .BindMemoRows => ctx.rounds.?.ahead.memo_rows.init(ctx.bodies),
            .BeginRound => try frame.beginRound(effect.kind.?, effect.exhausted.?),
            .ClaimBody => {
                const claim = try frame.active.round.claim(ctx, effect.kind.?);

                next.body = claim.body;
                next.grew = claim.grew;
                next.exhausted = claim.exhausted;
            },
            .VisitBody => try frame.active.round.visit(ctx, effect.kind.?, @intCast(effect.body.?)),
            .PublishRound => frame.result = frame.active.round.plans.result(),
            .FinishRound => frame.close(),
            .BeginReplay => frame.active = .{ .replay = .init(ctx.workspace) },
            .ScanReplay => next.phase = try frame.active.replay.advance(ctx, effect.phase.?, effect.recovered),
            .RecoverVisit => next.recovered = try frame.active.replay.recover(ctx, effect.phase.?),
            .PublishReplay => frame.result = try frame.active.replay.publish(ctx),
            .FinishReplay => frame.close(),
        }

        if (reply) |saved| {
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

fn prepareStorage(self: *Self) Error!void {
    const input = &self.preparation;
    const ctx = self.ctx;
    const prepared = try @import("../summaries.zig").Storage.prepare(ctx.temporary, input.summary_allocator, input.program, input.basis);

    ctx.calls = prepared.calls;
    ctx.summaries.* = prepared.summaries;
    ctx.summaries.return_allocations = input.return_allocations;
}

fn prepareIdentities(self: *Self) Error!void {
    const input = &self.preparation;
    const ctx = self.ctx;

    self.shared_identity = Identity.program(input.program.*, input.basis, input.return_allocations);
    self.identities = try Identity.bodies(ctx.temporary, input.program, ctx.calls.active, &self.shared_identity, input.basis.contents);
}

fn prepareReplay(self: *Self) Error!bool {
    const ctx = self.ctx;
    const memo = ctx.memo;
    const previous = if (memo.trace) |*trace| trace else null;
    const key = Identity.combine(&self.shared_identity, std.mem.sliceAsBytes(ctx.exported));
    ctx.replay.* = try .init(ctx.temporary, memo.arena.child_allocator, previous, key, self.identities, ctx.calls.callees);

    return ctx.replay.trace != null;
}

fn prepareQueue(self: *Self) Error!void {
    const ctx = self.ctx;
    const prepared = try Analysis.Work.open(ctx.workspace, ctx.roundMemory(), ctx.calls.callees, ctx.exported);
    ctx.rounds = .{ .work = prepared.work, .reverse = prepared.reverse, .ahead = self.ahead };
}

fn beginRound(self: *Self, kind: RoundKind, exhausted: bool) Error!void {
    self.active = .{ .round = .{ .arena = .init(self.ctx.workspace) } };

    try self.active.round.open(self.ctx, kind, exhausted);
}

const Round = struct {
    const Memo = @import("../memo.zig");
    const Function = @import("../function.zig");
    const WorkRound = @import("../work.zig").Round;
    const PlanWriter = @import("../root.zig").PlanWriter;
    const visits = @import("visits.zig");
    const Claim = struct { body: ?u64, grew: bool, exhausted: bool };

    arena: std.heap.ArenaAllocator,
    started: bool = false,
    plans: PlanWriter = undefined,
    columns: WorkRound.Frame = undefined,
    feedback: ?WorkRound.Feedback = null,
    plan: Function.Plan = undefined,
    pub fn open(self: *Round, ctx: *Context, kind: RoundKind, exhausted: bool) Error!void {
        const rounds = &ctx.rounds.?;

        switch (kind) {
            inline else => |phase| {
                try rounds.work.prepare(ctx.summaries, ctx.calls.active, rounds.reverse.known, @field(WorkRound.Phase, @tagName(phase)), exhausted);

                rounds.ahead.begin(memoKind(phase));
            },
        }

        self.started = true;

        if (kind == .Plan) self.plans = try .init(ctx.allocator, ctx.calls.active);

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

    pub fn claim(self: *Round, ctx: *Context, kind: RoundKind) Error!Claim {
        const rounds = &ctx.rounds.?;
        const following = ctx.replay.trace != null;

        const next = switch (kind) {
            inline else => |phase| try rounds.work.advance(memoKind(phase), @field(WorkRound.Phase, @tagName(phase)), &self.columns, self.feedback, following, &rounds.ahead, ctx.memo),
        };

        return .{
            .body = switch (next.visit) {
                .body => |index| index,
                .done, .exhausted => null,
            },
            .grew = next.grew,
            .exhausted = next.visit == .exhausted,
        };
    }

    pub fn visit(self: *Round, ctx: *Context, kind: RoundKind, body: usize) Error!void {
        self.feedback = switch (kind) {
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
    const Phase = ReplayPhase;
    const Cursor = struct { body: usize, visit: usize, phase: Phase };
    const Replacement = struct { visit: u32, value: Memo.Planned };

    scratch: std.heap.ArenaAllocator,
    staged: std.heap.ArenaAllocator,
    replacements: std.ArrayList(Replacement) = .empty,
    body: usize = 0,
    visit: usize = 0,
    growth: Growth.Rows = undefined,
    pub fn init(allocator: std.mem.Allocator) Replay {
        return .{ .scratch = .init(allocator), .staged = .init(allocator) };
    }

    pub fn close(self: *Replay) void {
        self.staged.deinit();
        self.scratch.deinit();
    }

    pub fn advance(self: *Replay, ctx: *Context, phase: Phase, recovered: ?u32) Error!Phase {
        if (!self.scratch.reset(.retain_capacity)) return error.OutOfMemory;

        const next = try Scan.advance(ctx, &ctx.memo.trace.?, self.scratch.allocator(), self.staged.allocator(), &self.replacements, .{
            .body = self.body,
            .visit = self.visit,
            .phase = phase,
        }, recovered);

        self.body = next.cursor.body;
        self.visit = next.cursor.visit;
        self.growth = next.growth;

        return next.cursor.phase;
    }

    pub fn recover(self: *Replay, ctx: *Context, phase: Phase) Error!u32 {
        return switch (phase) {
            .Settled => prepare(.settled, ctx, self.body, &self.growth, self.scratch.allocator()),
            .Demanded => prepare(.demanded, ctx, self.body, &self.growth, self.scratch.allocator()),
            .Planned => prepare(.planned, ctx, self.body, &self.growth, self.scratch.allocator()),
            else => unreachable,
        };
    }

    pub fn publish(self: *Replay, ctx: *Context) Error!Analysis.Result {
        var output = try Analysis.PlanWriter.init(ctx.allocator, ctx.calls.active);

        try Publication.apply(ctx.allocator, &ctx.memo.trace.?, ctx.replay, self.replacements.items, &output);

        return output.result();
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
        const PlanWriter = Analysis.PlanWriter;
        const Reads = Trace.OrderedRows.Planned;
        const publishing = @import("generated_uniqueness_shortcut_publish");
        const Input = std.meta.Child(publishing.Input);

        pub fn apply(allocator: std.mem.Allocator, trace: *Trace, replay: *const Trace.Replay, replacements: []const Replacement, output: *PlanWriter) std.mem.Allocator.Error!void {
            const recorded = Reads.init(&.{"value"}, trace.planned.entries);
            const replacement = Reads.init(&.{"value"}, replacements);
            const View = std.meta.Child(@FieldType(Input, "recorded"));
            var scratch = std.heap.ArenaAllocator.init(allocator);

            defer scratch.deinit();

            const input: Input = .{
                .planned = trace.planned.starts,
                .changed = replay.changed,
                .recorded = &recorded.view(View),
                .replacements = &replacement.view(View),
            };

            const result = publishing.executeIn(scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.Overflow => return error.OutOfMemory,
                else => unreachable,
            };

            for (result.functions) |update| output.rows[@intCast(update.body)] = try Function.Plan.fromColumns(update.value).copy(allocator);
            if (result.entry) |entry| output.entry = try Function.Plan.fromColumns(entry).copy(allocator);

            for (replacements) |replacement_row| {
                trace.planned.entries[replacement_row.visit].value = replacement_row.value;
            }

            @memcpy(trace.identities, replay.identities);
        }
    };
    const Scan = struct {
        const updates = @import("../summaries.zig").Updates;
        const zx = @import("zx");
        const scanning = @import("generated_uniqueness_shortcut_scan");
        const Input = std.meta.Child(scanning.Input);
        const Tables = std.meta.Child(@FieldType(Input, "tables"));
        const Settlement = std.meta.Child(@FieldType(Tables, "settled"));
        const Demand = std.meta.Child(@FieldType(Tables, "demanded"));
        const DemandBinding = Views.Demanded.Binding(std.meta.Child(@FieldType(Demand, "trace")));
        const Index = std.meta.Child(@FieldType(Settlement, "index"));
        const Probe = std.meta.Child(@FieldType(Index, "table"));
        const Views = @import("../trace.zig").OrderedRows;
        pub const Prepared = struct { cursor: Cursor, growth: Growth.Rows };

        pub fn advance(ctx: *Context, trace: *const Trace, scratch: std.mem.Allocator, staged: std.mem.Allocator, replacements: *std.ArrayList(Replacement), cursor: Cursor, recovered: ?u32) Error!Prepared {
            var settled: BoundIndex = undefined;
            var demanded: BoundIndex = undefined;
            var planned: BoundIndex = undefined;

            settled.init(&ctx.memo.settled, trace.settled.entries);
            demanded.init(&ctx.memo.demanded, trace.demanded.entries);
            planned.init(&ctx.memo.planned, trace.planned.entries);

            const previous_settled = Views.Settled.init(&.{"value"}, trace.settled.entries);
            const current_settled = Views.Settled.init(&.{}, ctx.memo.settled.values.items);
            const previous_demanded = Views.Demanded.init(&.{"value"}, trace.demanded.entries);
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
                    .agreed = cursor.phase == .Start,
                    .demand_count = storage.demands.len,
                    .cursor = &.{ .body = cursor.body, .visit = cursor.visit, .phase = @fromBackingInt(@intCast(@backingInt(cursor.phase))) },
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

            try replacements.ensureUnusedCapacity(staged, result.replacements.len);

            const growth = if (result.restored) |restored| try installGrowth(scratch, restored) else Growth.Rows{};

            for (result.replacements) |replacement| {
                replacements.appendAssumeCapacity(.{
                    .visit = replacement.visit,
                    .value = ctx.memo.planned.values.items[replacement.row],
                });
            }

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
                .cursor = .{
                    .body = @intCast(result.cursor.body),
                    .visit = @intCast(result.cursor.visit),
                    .phase = @fromBackingInt(@intCast(@backingInt(result.cursor.phase))),
                },
                .growth = growth,
            };
        }
        fn installGrowth(allocator: std.mem.Allocator, restored: anytype) Error!Growth.Rows {
            const Level = @import("../summaries.zig").Level;
            const normalized = try allocator.alloc(Growth.Normalized, restored.normalized.len);
            const renewed = try allocator.alloc(Growth.Renewed, restored.renewed.len);

            for (normalized, restored.normalized) |*row, value| {
                row.* = .{ .id = @fromBackingInt(value.id), .want = @bitCast(@as(u3, @intCast(value.want))) };
            }

            for (renewed, restored.renewed) |*row, value| {
                row.* = .{ .key = value.key, .want = @as(Level, @bitCast(@as(u3, @intCast(value.want)))) };
            }

            return .{ .normalized = normalized, .renewed = renewed };
        }
        const BoundIndex = struct {
            states: zx.memory.ListColumn,
            probe: Probe,
            fn init(self: *@This(), table: anytype, entries: anytype) void {
                self.states = zx.memory.borrowSliceColumn(&.{"state"}, entries);
                self.probe = table.probe(Probe);
            }
            fn view(self: *const @This()) Index {
                return .{ .table = &self.probe, .states = @ptrCast(&self.states) };
            }
        };
    };
};
