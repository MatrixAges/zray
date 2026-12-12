const std = @import("std");
const zx = @import("zx");
const Publication = @import("../memo/table.zig").Record;
const Level = @import("../summaries.zig").Level;
const Updates = @import("../summaries.zig").Updates;
const Context = @import("../root.zig").Context;
const Worker = @import("../root.zig").Worker;
const Function = @import("../function.zig");
const Memo = @import("../memo.zig");
const Trace = @import("../trace.zig");
const Error = @import("../root.zig").Error;
const result_retain = @import("generated_genz_exports").uniqueness_result_retain;
const RetainInput = zx.facade.DerefOne(@typeInfo(@TypeOf(result_retain)).@"fn".param_types[1].?);

pub const BatchResult = union(enum) {
    items: []const Item,
    plans: []const PlanItem,
    pub const PlanItem = struct { body: usize, plan: Function.Plan };

    pub const Item = struct {
        body: usize,
        changed: []const u64,
        changed_inputs: []const u64,
        changed_outputs: []const u64,
        levels: []const Level = &.{},
        grew: bool = false,
    };
};

pub fn batch(comptime kind: Memo.Kind, ctx: *Context, cache: *Memo, batch_arena: *std.heap.ArenaAllocator, work_scratch: *std.heap.ArenaAllocator, reuse_scratch: *std.heap.ArenaAllocator, raw_bodies: []const u64) Error!BatchResult {
    const memo: ?*Memo = if (cache.persistent) cache else null;
    const workers = &ctx.workers.?;
    const batch_alloc = batch_arena.allocator();
    const empty_fb: []const BatchResult.Item = &.{};
    const empty_plans: []const BatchResult.PlanItem = &.{};

    if (raw_bodies.len == 0) {
        return if (kind == .planned) .{ .plans = empty_plans } else .{ .items = empty_fb };
    }

    defer _ = work_scratch.reset(.{ .retain_with_limit = 64 << 10 });
    defer _ = reuse_scratch.reset(.{ .retain_with_limit = 64 << 10 });
    const work_alloc = work_scratch.allocator();
    const active = try work_alloc.alloc(usize, raw_bodies.len);

    for (raw_bodies, active) |raw, *dst| dst.* = @intCast(raw);

    const Slot = struct {
        cached_row: ?u32 = null,
        follow_cached: ?Memo.Result(kind) = null,
        has_digest: bool = false,
        digest: [32]u8 = @splat(0),
        encoded: ?[]const u8 = null,
        analysis: ?Analysis.Output(kind, kind != .planned) = null,
        prepare_bytes: usize = 0,
        visit_bytes: usize = 0,
    };

    const chunk_limit: usize = 512;
    const slots = try work_alloc.alloc(Slot, @min(active.len, chunk_limit));
    const out_plans = if (kind == .planned) try batch_alloc.alloc(BatchResult.PlanItem, active.len) else empty_plans;
    const out_fbs = if (kind != .planned) try batch_alloc.alloc(BatchResult.Item, active.len) else empty_fb;

    const WorkerCtx = struct {
        ctx: *Context,
        memo: ?*const Memo,
        active: []const usize,
        slots: []Slot,
        failed: std.atomic.Value(bool) = .init(false),
        fn run(self: *@This(), worker: *Worker, i: u32) void {
            if (self.failed.load(.monotonic)) return;

            executeOne(self, worker, i) catch {
                self.failed.store(true, .release);
            };
        }
        fn executeOne(self: *@This(), worker: *Worker, i: u32) Error!void {
            const body_idx = self.active[i];
            const scratch = worker.scratch.allocator();
            const kept = worker.kept.allocator();
            var slot = &self.slots[i];

            defer if (zx.profile.isEnabled()) {
                slot.visit_bytes = worker.scratch.queryCapacity();
            };

            var growth: Memo.GrowthRows = if (kind == .demanded) self.ctx.bodies.units[body_idx].growth else .{};

            const visited = try Analysis.executeWithIntake(kind, kind != .planned, .{
                .bodies = self.ctx.bodies,
                .slots = self.ctx.slots,
                .summaries = self.ctx.summaries,
                .body = body_idx,
                .growth = if (kind == .demanded) &growth else null,
                .prepare_scratch = &worker.prepare_scratch,
                .scratch = scratch,
                .lasting = worker.lasting.allocator(),
                .owner = kept,
                .prepare_peak = if (zx.profile.isEnabled()) &slot.prepare_bytes else null,
            }, if (self.memo) |active_memo| .{ .memo = active_memo, .ctx = self.ctx } else null, null);

            if (visited.digest) |d| {
                slot.has_digest = true;
                slot.digest = d;
            }

            slot.encoded = if (visited.encoded) |e| try kept.dupe(u8, e) else null;

            if (visited.cached_row) |row| {
                slot.cached_row = row;

                return;
            }

            slot.analysis = visited.analysis;
        }
    };

    const owner = if (memo) |active_memo|
        active_memo.arena.allocator()

    else switch (kind) {
        .settled => reuse_scratch.allocator(),
        .demanded => ctx.temporary,
        .planned => ctx.allocator,
    };

    var peaks = ProfilePeaks{};
    var chunk_start: usize = 0;

    while (chunk_start < active.len) {
        const chunk_end = @min(chunk_start + chunk_limit, active.len);
        const chunk_len = chunk_end - chunk_start;
        const chunk_active = active[chunk_start..chunk_end];
        const chunk_slots = slots[0..chunk_len];

        @memset(chunk_slots, .{});

        if (memo != null and ctx.replay.trace != null) {
            const w0 = &workers.workers[0];

            for (chunk_active, chunk_slots) |body_idx, *slot| {
                var growth: Memo.GrowthRows = if (kind == .demanded) ctx.bodies.units[body_idx].growth else .{};

                const visited = try Analysis.executeWithIntake(kind, kind != .planned, .{
                    .bodies = ctx.bodies,
                    .slots = ctx.slots,
                    .summaries = ctx.summaries,
                    .body = body_idx,
                    .growth = if (kind == .demanded) &growth else null,
                    .prepare_scratch = &w0.prepare_scratch,
                    .scratch = w0.scratch.allocator(),
                    .lasting = w0.lasting.allocator(),
                    .owner = w0.kept.allocator(),
                }, null, .{ .memo = memo.?, .ctx = ctx });

                slot.encoded = if (visited.encoded) |e| try w0.kept.allocator().dupe(u8, e) else null;

                if (visited.follow_cached) |cached_val| {
                    slot.follow_cached = cached_val;
                } else {
                    slot.analysis = visited.analysis;
                }

                _ = w0.scratch.reset(.{ .retain_with_limit = 128 << 10 });
            }
        } else {
            var wctx: WorkerCtx = .{
                .ctx = ctx,
                .memo = memo,
                .active = chunk_active,
                .slots = chunk_slots,
            };

            workers.runBatch(WorkerCtx, WorkerCtx.run, &wctx, @intCast(chunk_len));

            if (wctx.failed.load(.acquire)) {
                workers.resetKept();

                return error.OutOfMemory;
            }
        }

        var reuse_buf: [4096]u8 = undefined;

        for (chunk_active, chunk_slots, 0..) |body_idx, *slot, local_idx| {
            if (zx.profile.isEnabled()) peaks.record(body_idx, slot.prepare_bytes, slot.visit_bytes);

            defer if (reuse_scratch.queryCapacity() != 0) {
                _ = reuse_scratch.reset(.{ .retain_with_limit = 64 << 10 });
            };

            var reuse_local = std.heap.BufferFirstAllocator.init(&reuse_buf, reuse_scratch.allocator());
            const out_idx = chunk_start + local_idx;
            const reuse_alloc = reuse_local.allocator();
            const row_owner = if (memo == null and kind == .settled) reuse_alloc else owner;
            const growth = &ctx.bodies.units[body_idx].growth;
            const table = if (memo) |active_memo| &@field(active_memo, @tagName(kind)) else undefined;

            if (slot.has_digest and memo != null) {
                @memcpy(&memo.?.key, &slot.digest);
            }

            const applied: Analysis.Output(kind, false) = if (slot.cached_row) |row| cached_blk: {
                table.values.items[row].used = true;

                const cached_val = &table.values.items[row];

                break :cached_blk try Reuse.apply(kind, reuse_alloc, row_owner, ctx, growth, cached_val, .Cached, null);
            } else if (slot.follow_cached) |*cached_val| follow_blk: {
                break :follow_blk try Reuse.apply(kind, reuse_alloc, row_owner, ctx, growth, cached_val, .Cached, null);
            } else analyze_blk: {
                const analyzed = &slot.analysis.?;

                if (kind == .planned and memo == null) {
                    break :analyze_blk .{ .record = Memo.Planned.fromPlan(try analyzed.record.plan().copy(ctx.allocator)) };
                }

                break :analyze_blk try Reuse.apply(kind, reuse_alloc, row_owner, ctx, growth, &analyzed.record, .Ahead, memo);
            };

            const record = applied.record;

            if (slot.encoded) |state| try ctx.replay.met(kind, body_idx, record, state);

            if (kind == .planned) {
                const copied = if (memo != null and slot.cached_row != null)
                    try record.plan().copy(ctx.allocator)

                else if (memo != null)
                    try record.plan().copy(ctx.allocator)
                else
                    record.plan();

                out_plans[out_idx] = .{ .body = body_idx, .plan = copied };
            } else if (kind == .settled) {
                const levels = if (memo == null) try batch_alloc.dupe(Level, record.output) else record.output;
                const changed = if (applied.changed.len == 0) &.{} else try batch_alloc.dupe(u64, applied.changed);
                out_fbs[out_idx] = .{ .body = body_idx, .changed = changed, .changed_inputs = changed, .changed_outputs = &.{}, .levels = levels };
            } else {
                const changed = if (applied.changed.len == 0) &.{} else try batch_alloc.dupe(u64, applied.changed);
                const changed_inputs = if (applied.changed_inputs.len == 0) &.{} else try batch_alloc.dupe(u64, applied.changed_inputs);
                const changed_outputs = if (applied.changed_outputs.len == 0) &.{} else try batch_alloc.dupe(u64, applied.changed_outputs);
                out_fbs[out_idx] = .{ .body = body_idx, .changed = changed, .changed_inputs = changed_inputs, .changed_outputs = changed_outputs, .grew = record.grew };
            }
        }

        workers.resetKept();

        chunk_start = chunk_end;
    }

    if (zx.profile.isEnabled() and kind != .planned) peaks.print(@tagName(kind), ctx.bodies.program.functions.files, active.len);

    return if (kind == .planned) .{ .plans = out_plans } else .{ .items = out_fbs };
}

pub const ProfilePeaks = struct {
    items: [5]Entry = @splat(.{}),
    count: usize = 0,
    const Entry = struct { body: usize = 0, prepare: usize = 0, visit: usize = 0 };

    pub fn record(self: *ProfilePeaks, body: usize, prepare: usize, visit: usize) void {
        const score = @max(prepare, visit);

        if (score < 512 * 1024) return;

        var pos = self.count;

        while (pos > 0 and score > @max(self.items[pos - 1].prepare, self.items[pos - 1].visit)) : (pos -= 1) {
            if (pos < self.items.len) self.items[pos] = self.items[pos - 1];
        }

        if (pos < self.items.len) {
            self.items[pos] = .{ .body = body, .prepare = prepare, .visit = visit };

            if (self.count < self.items.len) self.count += 1;
        }
    }

    pub fn print(self: *const ProfilePeaks, label: []const u8, files: []const []const u8, total: usize) void {
        if (self.count == 0) return;

        std.debug.print("[profile] uniqueness.{s} top bodies (n={d}):\n", .{ label, total });

        for (self.items[0..self.count]) |item| {
            const file = if (item.body < files.len) files[item.body] else "<entry>";

            std.debug.print("[profile]   body={d} file={s} prepare={d}KB visit={d}KB\n", .{ item.body, file, item.prepare / 1024, item.visit / 1024 });
        }
    }
};

const Reuse = struct {
    const entry = zx.facade.OperationWith(@import("generated_genz_analysis_facade"), "UniquenessVisitReuse", "uniqueness_visit_reuse", .{ .wrap_out = true });
    const Input = zx.facade.DerefOne(entry.Input);
    const Settled = zx.facade.DerefOptionalField(Input, "settlement");
    const Demanded = zx.facade.DerefOptionalField(Input, "demand");
    const Planned = zx.facade.DerefOptionalField(Input, "plan");
    const Origin = @FieldType(Demanded, "origin");
    const MemoTarget = zx.facade.DerefOptionalField(Planned, "memo");

    fn run(allocator: std.mem.Allocator, input: Input) Error!@typeInfo(entry.ValueOutput).optional.child {
        return (entry.executeCanonical(allocator, input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.IntegerOverflow, error.Overflow, error.TableFull => return error.InternalOverflow,
            else => std.debug.panic("ownership visit reuse failed: {s}", .{@errorName(err)}),
        }).?;
    }

    fn apply(comptime kind: Memo.Kind, scratch: std.mem.Allocator, owner: std.mem.Allocator, ctx: *Context, growth: *Memo.GrowthRows, source: *const Memo.Result(kind), origin: Origin, memo: ?*Memo) Error!Analysis.Output(kind, false) {
        if (kind == .planned and origin == .Cached) return .{ .record = source.* };

        const target = Publication.view(kind, MemoTarget, memo);
        const summaries = ctx.summaries;
        const plan = if (kind == .planned) source.plan() else {};
        const settled_contrib = if (kind == .settled) zx.columns.view(zx.facade.DerefField(Settled, "contributions"), source.passed) else undefined;

        const settled_val: Settled = if (kind == .settled) .{
            .inputs = @ptrCast(&summaries.input),
            .contributions = zx.facade.ref(@FieldType(Settled, "contributions"), &settled_contrib),
            .save = if (target) |*v| zx.facade.ref(@FieldType(Settled, "save"), v) else null,
        } else undefined;

        const demand_marks = if (kind == .demanded) zx.columns.view(zx.facade.DerefField(Demanded, "marks"), source.marks) else undefined;

        const demand_val: Demanded = if (kind == .demanded) .{
            .inputs = @ptrCast(&summaries.inputs),
            .outputs = @ptrCast(&summaries.outputs),
            .marks = zx.facade.ref(@FieldType(Demanded, "marks"), &demand_marks),
            .origin = origin,
            .grew = origin == .Ahead and source.grew,
            .save = if (target) |*v| zx.facade.ref(@FieldType(Demanded, "save"), v) else null,
        } else undefined;

        const plan_src = if (kind == .planned) plan.columns(zx.facade.DerefField(Planned, "source")) else undefined;

        const plan_val: Planned = if (kind == .planned) .{
            .source = zx.facade.ref(@FieldType(Planned, "source"), &plan_src),
            .memo = if (target) |*v| zx.facade.ref(@FieldType(Planned, "memo"), v) else null,
        } else undefined;

        const result = try run(if (kind == .planned) owner else scratch, .{
            .settlement = if (kind == .settled) zx.facade.ref(@FieldType(Input, "settlement"), &settled_val) else null,
            .demand = if (kind == .demanded) zx.facade.ref(@FieldType(Input, "demand"), &demand_val) else null,
            .plan = if (kind == .planned) zx.facade.ref(@FieldType(Input, "plan"), &plan_val) else null,
        });

        const snapshot: Memo.GrowthRows = if (kind == .demanded) .{ .normalized = source.normalized, .renewed = source.renewed } else .{};
        const retain_settlement = memo != null and kind == .settled;
        const retain_marks = memo != null and kind == .demanded;
        const retained = try retainVisit(kind, owner, retain_settlement, retain_marks, result.retain_growth, growth.*, snapshot, if (kind == .settled) source.passed else {}, if (kind == .settled) source.output else &.{}, if (kind == .demanded) source.marks else {}, null);
        const copy_norm = retained.copy_norm;
        const copy_ren = retained.copy_ren;

        const record: Memo.Result(kind) = switch (kind) {
            .settled => if (memo != null)
                .{ .passed = zx.columns.view(@FieldType(Memo.Settled, "passed"), retained.output.settlement.?.passed), .output = std.mem.bytesAsSlice(Level, retained.output.settlement.?.levels) }
            else
                .{ .passed = source.passed, .output = source.output },
            .demanded => .{
                .marks = if (memo != null) zx.columns.view(Function.MarkColumns, retained.output.marks.?) else source.marks,
                .normalized = if (copy_norm) zx.columns.view(@FieldType(Memo.GrowthRows, "normalized"), retained.output.normalized.?) else snapshot.normalized,
                .renewed = if (copy_ren) zx.columns.view(@FieldType(Memo.GrowthRows, "renewed"), retained.output.renewed.?) else snapshot.renewed,
                .grew = source.grew,
            },
            .planned => Memo.Planned.fromPlan(Function.Plan.fromColumns(result.plan.?)),
        };

        const row = try Publication.commit(kind, memo, record, result.publication);

        switch (kind) {
            .settled => Updates.commit(summaries.input, &.{}, result.updates),
            .demanded => {
                if (result.install_growth) growth.* = .{ .normalized = record.normalized, .renewed = record.renewed };

                Updates.commit(summaries.inputs, summaries.outputs, result.updates);
            },
            .planned => {},
        }

        return .{
            .record = record,
            .changed = result.changed,
            .changed_inputs = result.changed_inputs,
            .changed_outputs = result.changed_outputs,
            .row = row,
        };
    }
};

fn retainVisit(comptime kind: Memo.Kind, owner: std.mem.Allocator, retain_settlement: bool, retain_marks: bool, check_growth: bool, prev_growth: Memo.GrowthRows, snapshot: Memo.GrowthRows, passed: anytype, levels: []const Level, marks: anytype, raw_settled: anytype) Error!struct { copy_norm: bool, copy_ren: bool, output: @typeInfo(@typeInfo(@TypeOf(result_retain)).@"fn".return_type.?).error_union.payload } {
    const copy_norm = kind == .demanded and check_growth and !snapshot.normalized.sameStorage(prev_growth.normalized);
    const copy_ren = kind == .demanded and check_growth and !snapshot.renewed.sameStorage(prev_growth.renewed);

    if (!retain_settlement and !retain_marks and !copy_norm and !copy_ren) {
        return .{ .copy_norm = false, .copy_ren = false, .output = undefined };
    }

    const Settlement = zx.facade.DerefOptionalField(RetainInput, "settlement");

    const ret_settlement: Settlement = if (comptime kind == .settled) (if (retain_settlement) (if (@TypeOf(raw_settled) == @TypeOf(null)) blk: {
        const ret_passed = zx.columns.view(zx.facade.DerefField(Settlement, "passed"), passed);

        break :blk .{ .passed = zx.facade.ref(@FieldType(Settlement, "passed"), &ret_passed), .levels = std.mem.sliceAsBytes(levels) };
    } else zx.columns.view(Settlement, raw_settled)) else undefined) else undefined;

    const ret_marks = if (comptime kind == .demanded) (if (retain_marks) zx.columns.view(zx.facade.DerefOptionalField(RetainInput, "marks"), marks) else undefined) else undefined;
    const ret_norm = if (copy_norm) zx.columns.view(zx.facade.DerefOptionalField(RetainInput, "normalized"), snapshot.normalized) else undefined;
    const ret_ren = if (copy_ren) zx.columns.view(zx.facade.DerefOptionalField(RetainInput, "renewed"), snapshot.renewed) else undefined;

    const output = result_retain(owner, &RetainInput{
        .settlement = if (retain_settlement) zx.facade.ref(@FieldType(RetainInput, "settlement"), &ret_settlement) else null,
        .marks = if (retain_marks) zx.facade.ref(@FieldType(RetainInput, "marks"), &ret_marks) else null,
        .reads = null,
        .normalized = if (copy_norm) zx.facade.ref(@FieldType(RetainInput, "normalized"), &ret_norm) else null,
        .renewed = if (copy_ren) zx.facade.ref(@FieldType(RetainInput, "renewed"), &ret_ren) else null,
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
        else => std.debug.panic("ownership record retention failed: {s}", .{@errorName(err)}),
    };

    return .{ .copy_norm = copy_norm, .copy_ren = copy_ren, .output = output };
}

pub const Analysis = struct {
    const updates = @import("../summaries.zig").Updates;
    const Bodies = @import("bodies.zig");
    const Slots = @import("../slots.zig");
    const Summaries = @import("../summaries.zig");
    const BodyRows = @import("../memo.zig").BodyRows;
    const generated = zx.facade.Operation(@import("generated_genz_analysis_facade"), "UniquenessBodyVisit", "uniqueness_body_visit");
    const BodyInput = zx.facade.DerefOne(generated.Input);
    const IntakeInput = zx.facade.DerefOptionalField(BodyInput, "intake");
    const Probe = zx.facade.DerefOptionalField(IntakeInput, "memo");
    const History = zx.facade.DerefOptionalField(IntakeInput, "history");
    const Input = zx.facade.DerefOptionalField(BodyInput, "visit");
    const Body = zx.facade.DerefField(Input, "body");
    const IntakeResult = zx.facade.DerefOptionalField(generated.Output, "intake");
    const VisitResult = zx.facade.DerefOptionalField(generated.Output, "visit");
    pub const Passed = zx.facade.DerefField(VisitResult, "passed");
    const ReadOnlyIntake = struct { memo: *const Memo, ctx: *const Context };
    const FollowingIntake = struct { memo: *Memo, ctx: *Context };

    fn BodyOutcome(comptime kind: Memo.Kind, comptime deferred: bool) type {
        return struct {
            cached_row: ?u32 = null,
            follow_cached: ?Memo.Result(kind) = null,
            digest: ?[32]u8 = null,
            encoded: ?[]const u8 = null,
            analysis: ?Output(kind, deferred) = null,
        };
    }

    const Frame = struct {
        body: Bodies.View,
        unit: *Bodies.Unit,
        growth: *Memo.GrowthRows,
        slots: Slots,
        summaries: *Summaries,
        prepare_scratch: *std.heap.ArenaAllocator,
        scratch: std.mem.Allocator,
        lasting: std.mem.Allocator,
        owner: std.mem.Allocator,
        restored_growth: bool = false,
        memo: ?*Memo = null,
        prepare_peak: ?*usize = null,
    };

    fn invoke(allocator: std.mem.Allocator, input: BodyInput) Error!generated.ValueOutput {
        return generated.executeCanonical(allocator, input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.IntegerOverflow, error.Overflow, error.TableFull => return error.InternalOverflow,
            else => std.debug.panic("ownership body visit failed: {s}", .{@errorName(err)}),
        };
    }

    pub fn run(comptime kind: Memo.Kind, comptime deferred: bool, in: Request) Error!Output(kind, deferred) {
        const visited = try executeWithIntake(kind, deferred, in, null, null);

        return visited.analysis.?;
    }

    pub fn executeWithIntake(comptime kind: Memo.Kind, comptime deferred: bool, in: Request, read_only: ?ReadOnlyIntake, following: ?FollowingIntake) Error!BodyOutcome(kind, deferred) {
        const unit = &in.bodies.units[in.body];

        const frame = Frame{
            .body = Bodies.View.at(in.bodies.program, in.body),
            .unit = unit,
            .growth = in.growth orelse &unit.growth,
            .slots = in.slots,
            .summaries = in.summaries,
            .prepare_scratch = in.prepare_scratch,
            .scratch = in.scratch,
            .lasting = in.lasting,
            .owner = in.owner,
            .restored_growth = in.restored_growth,
            .memo = in.memo,
            .prepare_peak = in.prepare_peak,
        };

        if (read_only == null and following == null) {
            return .{ .analysis = try visit(kind, deferred, false, frame) };
        }

        const memo: *const Memo = if (read_only) |r| r.memo else following.?.memo;
        const ctx: *const Context = if (read_only) |r| r.ctx else following.?.ctx;
        const rounds = &ctx.rounds.?;
        const table = &@field(memo, @tagName(kind));
        const previous: ?*const Trace = if (following != null) ctx.replay.trace else null;
        const history: ?@FieldType(Trace, @tagName(kind)) = if (previous) |trace| @field(trace, @tagName(kind)) else null;
        const states = if (history) |visits_tbl| zx.memory.borrowSliceColumn(&.{"state"}, visits_tbl.entries.items) else undefined;
        const probe_rows = rounds.memo_rows.view(zx.facade.DerefField(Probe, "rows"));
        const probe_sums = BodyRows.summaries(zx.facade.DerefField(Probe, "summaries"), ctx.summaries);
        const probe_tbl = table.probe(zx.facade.DerefField(Probe, "table"));

        const probe: Probe = .{
            .rows = zx.facade.ref(@FieldType(Probe, "rows"), &probe_rows),
            .summaries = zx.facade.ref(@FieldType(Probe, "summaries"), &probe_sums),
            .index = in.body,
            .kind = @fromBackingInt(@backingInt(kind)),
            .table = zx.facade.ref(@FieldType(Probe, "table"), &probe_tbl),
            .persistent = memo.persistent,
        };

        const hist_sel = if (history != null) ctx.replay.selection(zx.facade.DerefField(History, "selection"), kind, in.body, history.?, false) else undefined;

        const hist_val: History = if (history != null) .{
            .selection = zx.facade.ref(@FieldType(History, "selection"), &hist_sel),
            .states = zx.columns.pointer(@FieldType(History, "states"), &states),
        } else undefined;

        const intake_val: IntakeInput = .{
            .memo = zx.facade.ref(@FieldType(IntakeInput, "memo"), &probe),
            .history = if (history != null) zx.facade.ref(@FieldType(IntakeInput, "history"), &hist_val) else null,
            .recording = ctx.replay.recording != null,
        };

        if (unit.passes != null) {
            return executeVisit(kind, deferred, false, in.body, frame, intake_val, following, history);
        }

        const intake_out = (try invoke(frame.scratch, .{
            .prepare = null,
            .intake = zx.facade.ref(@FieldType(BodyInput, "intake"), &intake_val),
            .visit = null,
        })).intake.?;

        if (try finishIntake(kind, deferred, intake_out, following, history, in.body)) |hit| return hit;

        var analyzed = try executeVisit(kind, deferred, false, in.body, frame, null, following, history);

        analyzed.digest = if (intake_out.digest) |d| d[0..32].* else null;
        analyzed.encoded = intake_out.encoded;

        return analyzed;
    }
    fn finishIntake(comptime kind: Memo.Kind, comptime deferred: bool, intake_out: IntakeResult, following: ?FollowingIntake, history: anytype, index: usize) Error!?BodyOutcome(kind, deferred) {
        if (following) |fol| {
            if (intake_out.digest) |digest| @memcpy(&fol.memo.key, digest);
            if (intake_out.memo_row) |row| @field(fol.memo, @tagName(kind)).values.items[row].used = true;

            if (comptime @TypeOf(history) != ?void) {
                if (history) |visits_tbl| try fol.ctx.replay.advance(kind, index, visits_tbl.starts, intake_out.next);
            }

            if (!intake_out.following) fol.ctx.replay.trace = null;

            if (intake_out.record) |record| {
                const table = &@field(fol.memo, @tagName(kind));
                const from_trace = if (comptime @TypeOf(history) != ?void) (if (record.trace) history.?.entries.items[record.row].value else null) else null;

                return .{
                    .follow_cached = from_trace orelse table.values.items[record.row],
                    .encoded = intake_out.encoded,
                };
            }

            return null;
        }

        if (intake_out.origin == .Cached) {
            return .{
                .cached_row = intake_out.memo_row.?,
                .digest = if (intake_out.digest) |d| d[0..32].* else null,
                .encoded = intake_out.encoded,
            };
        }

        return null;
    }
    pub fn entry(owner: std.mem.Allocator, workspace: std.mem.Allocator, body: Bodies.View, unit: *Bodies.Unit, slots: Slots, summaries: *Summaries) Error!Function.Plan {
        var scratch = std.heap.ArenaAllocator.init(workspace);
        var prepare_scratch = std.heap.ArenaAllocator.init(workspace);

        defer scratch.deinit();
        defer prepare_scratch.deinit();

        const result = try visit(.planned, false, true, .{
            .body = body,
            .unit = unit,
            .growth = &unit.growth,
            .slots = slots,
            .summaries = summaries,
            .prepare_scratch = &prepare_scratch,
            .scratch = scratch.allocator(),
            .lasting = scratch.allocator(),
            .owner = owner,
        });

        return result.record.plan();
    }

    fn visit(comptime kind: Memo.Kind, comptime deferred: bool, comptime independent: bool, frame: Frame) Error!Output(kind, deferred) {
        return (try executeVisit(kind, deferred, independent, frame.body.function orelse frame.summaries.input.len, frame, null, null, @as(?void, null))).analysis.?;
    }
    fn executeVisit(comptime kind: Memo.Kind, comptime deferred: bool, comptime independent: bool, body_index: usize, frame: Frame, intake_opt: ?IntakeInput, following: ?FollowingIntake, history: anytype) Error!BodyOutcome(kind, deferred) {
        const facts = try frame.unit.factsWithPeak(frame.lasting, frame.prepare_scratch, frame.body, frame.slots, frame.summaries, frame.prepare_peak);
        const metadata = frame.summaries;
        const types = zx.ir.TypeTable.borrow(zx.facade.DerefField(Input, "types"), frame.slots.types);
        const growth = frame.growth;
        const Snapshot = zx.facade.DerefField(Body, "growth");
        const BodyLayout = zx.facade.DerefField(Body, "layout");
        const input_lengths = zx.memory.borrowSliceLengths(metadata.input);
        const output_lengths = zx.memory.borrowSliceLengths(metadata.output);
        const body_layout: BodyLayout = .{ .offsets = frame.slots.offsets, .members = @ptrCast(frame.slots.members), .unwrapped = @ptrCast(frame.slots.unwrapped) };
        const norm_view = zx.columns.view(zx.facade.DerefField(Snapshot, "normalized"), growth.normalized);
        const ren_view = zx.columns.view(zx.facade.DerefField(Snapshot, "renewed"), growth.renewed);

        const growth_snap: Snapshot = .{
            .normalized = zx.facade.ref(@FieldType(Snapshot, "normalized"), &norm_view),
            .renewed = zx.facade.ref(@FieldType(Snapshot, "renewed"), &ren_view),
        };

        const body: Body = .{
            .facts = zx.columns.pointer(@FieldType(Body, "facts"), facts),
            .expressions = zx.columns.pointer(@FieldType(Body, "expressions"), frame.body.expressions),
            .layout = zx.facade.ref(@FieldType(Body, "layout"), &body_layout),
            .counts = frame.slots.counts,
            .symbols = frame.body.symbols.count(),
            .index = if (frame.body.function) |function| @as(?u32, @intCast(function)) else null,
            .input = @ptrCast(&metadata.input),
            .output = @ptrCast(&metadata.output),
            .input_lengths = zx.columns.pointer(@FieldType(Body, "input_lengths"), &input_lengths),
            .output_lengths = zx.columns.pointer(@FieldType(Body, "output_lengths"), &output_lengths),
            .held = metadata.held,
            .out_held = metadata.out_held,
            .written = metadata.written,
            .return_only = metadata.return_only,
            .record = false,
            .growth = zx.facade.ref(@FieldType(Body, "growth"), &growth_snap),
        };

        const target_memo = Publication.view(kind, zx.facade.DerefOptionalField(Input, "memo"), frame.memo);
        const demand_input_lengths = zx.memory.borrowSliceLengths(metadata.inputs);
        const demand_output_lengths = zx.memory.borrowSliceLengths(metadata.outputs);
        const Demand = zx.facade.DerefOptionalField(Input, "demand");
        const Exchange = zx.facade.DerefField(Demand, "exchange");

        const exchange_val: Exchange = if (kind == .demanded) .{
            .return_allocations = metadata.return_allocations,
            .inputs = @ptrCast(&metadata.inputs),
            .outputs = @ptrCast(&metadata.outputs),
            .input_lengths = zx.columns.pointer(@FieldType(Exchange, "input_lengths"), &demand_input_lengths),
            .output_lengths = zx.columns.pointer(@FieldType(Exchange, "output_lengths"), &demand_output_lengths),
            .deferred = deferred,
        } else undefined;

        const demand_val: Demand = if (kind == .demanded) .{
            .exchange = zx.facade.ref(@FieldType(Demand, "exchange"), &exchange_val),
            .restored_growth = frame.restored_growth,
        } else undefined;

        const input: Input = .{
            .body = zx.facade.ref(@FieldType(Input, "body"), &body),
            .types = zx.facade.ref(@FieldType(Input, "types"), &types),
            .deferred = deferred,
            .independent = independent,
            .memo = if (target_memo) |*view| zx.facade.ref(@FieldType(Input, "memo"), view) else null,
            .settling = kind == .settled,
            .demand = if (kind == .demanded) zx.facade.ref(@FieldType(Input, "demand"), &demand_val) else null,
        };

        const out = try invoke(frame.scratch, .{
            .prepare = null,
            .intake = if (intake_opt) |*val| zx.facade.ref(@FieldType(BodyInput, "intake"), val) else null,
            .visit = zx.facade.ref(@FieldType(BodyInput, "visit"), &input),
        });

        if (intake_opt != null) {
            const intake_out = out.intake.?;

            if (try finishIntake(kind, deferred, intake_out, following, history, body_index)) |hit| return hit;

            return .{
                .digest = if (intake_out.digest) |d| d[0..32].* else null,
                .encoded = intake_out.encoded,
                .analysis = try finishVisit(kind, deferred, frame, out.visit.?),
            };
        }

        return .{ .analysis = try finishVisit(kind, deferred, frame, out.visit.?) };
    }
    fn finishVisit(comptime kind: Memo.Kind, comptime deferred: bool, frame: Frame, value: VisitResult) Error!Output(kind, deferred) {
        if (kind == .planned) {
            const source_plan = Function.Plan.fromColumns(value.plan.?);
            const retained = try source_plan.copy(frame.owner);
            const planned = Memo.Planned.fromPlan(retained);

            return .{
                .record = planned,
                .row = try Publication.commit(kind, frame.memo, planned, value.publication),
            };
        }

        const growth = frame.growth;
        const metadata = frame.summaries;
        const snap_growth: ?Memo.GrowthRows = if (kind == .demanded) if (value.growth) |snapshot| zx.columns.view(Memo.GrowthRows, snapshot) else null else null;
        const prev_growth = if (frame.restored_growth) Memo.GrowthRows{} else growth.*;
        const retain_settlement = (deferred or frame.memo != null) and kind == .settled;
        const retain_marks = (deferred or frame.memo != null) and kind == .demanded;
        const retained = try retainVisit(kind, frame.owner, retain_settlement, retain_marks, snap_growth != null, prev_growth, snap_growth orelse Memo.GrowthRows{}, {}, &.{}, value.marks, value);
        const copy_norm = retained.copy_norm;
        const copy_ren = retained.copy_ren;
        var next_growth: ?Memo.GrowthRows = null;

        const published: Memo.Result(kind) = switch (kind) {
            .settled => if (retain_settlement)
                .{ .passed = zx.columns.view(@FieldType(Memo.Settled, "passed"), retained.output.settlement.?.passed), .output = std.mem.bytesAsSlice(Level, retained.output.settlement.?.levels) }
            else .{
                .passed = zx.columns.view(Passed, value.passed),
                .output = std.mem.bytesAsSlice(Level, value.levels),
            },
            .demanded => demand: {
                const marks: Function.MarkColumns = if (retain_marks) zx.columns.view(Function.MarkColumns, retained.output.marks.?) else .{};

                const updated: Memo.GrowthRows = if (snap_growth) |s| .{
                    .normalized = if (copy_norm) zx.columns.view(@FieldType(Memo.GrowthRows, "normalized"), retained.output.normalized.?) else s.normalized,
                    .renewed = if (copy_ren) zx.columns.view(@FieldType(Memo.GrowthRows, "renewed"), retained.output.renewed.?) else s.renewed,
                } else growth.*;

                next_growth = updated;

                break :demand .{
                    .marks = marks,
                    .normalized = updated.normalized,
                    .renewed = updated.renewed,
                    .grew = value.grew,
                };
            },
            .planned => unreachable,
        };

        const row = try Publication.commit(kind, frame.memo, published, value.publication);

        if (next_growth) |updated| growth.* = updated;

        if (!deferred) {
            switch (kind) {
                .settled => updates.commit(metadata.input, &.{}, value.updates),
                .demanded => updates.commit(metadata.inputs, metadata.outputs, value.updates),
                .planned => unreachable,
            }
        }

        return .{
            .record = published,
            .changed = if (deferred) {} else value.changed,
            .row = row,
        };
    }

    pub const Request = struct {
        bodies: *const Bodies,
        slots: Slots,
        summaries: *Summaries,
        body: usize,
        growth: ?*Memo.GrowthRows,
        prepare_scratch: *std.heap.ArenaAllocator,
        scratch: std.mem.Allocator,
        lasting: std.mem.Allocator,
        owner: std.mem.Allocator,
        restored_growth: bool = false,
        memo: ?*Memo = null,
        prepare_peak: ?*usize = null,
    };
    pub fn Output(comptime kind: Memo.Kind, comptime deferred: bool) type {
        return struct {
            record: Memo.Result(kind),
            changed: if (deferred) void else []const u64 = if (deferred) {} else &.{},
            changed_inputs: if (deferred) void else []const u64 = if (deferred) {} else &.{},
            changed_outputs: if (deferred) void else []const u64 = if (deferred) {} else &.{},
            row: ?u32 = null,
        };
    }
};
