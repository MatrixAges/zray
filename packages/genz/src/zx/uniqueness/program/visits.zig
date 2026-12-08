const std = @import("std");
const zx = @import("zx");
const rows = @import("../row_output.zig");
const Growth = rows.Growth;
const Retained = rows.Result;
const Publication = @import("../memo/table.zig").Record;
const Level = @import("../summaries.zig").Level;
const Updates = @import("../summaries.zig").Updates;
const Context = @import("../root.zig").Context;
const Worker = @import("../root.zig").Worker;
const Function = @import("../function.zig");
const Memo = @import("../memo.zig");
const Trace = @import("../trace.zig");
const Error = std.mem.Allocator.Error;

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

            if (self.memo) |active_memo| {
                const probe = try Intake.probeReadOnly(kind, active_memo, self.ctx, kept, scratch, body_idx);

                if (probe.digest) |d| {
                    slot.has_digest = true;
                    slot.digest = d;
                }

                slot.encoded = probe.encoded;

                if (probe.cached_row) |row| {
                    slot.cached_row = row;

                    return;
                }
            }

            var growth: Growth.Rows = if (kind == .demanded) self.ctx.bodies.units[body_idx].growth else .{};

            slot.analysis = try Analysis.run(kind, kind != .planned, .{
                .bodies = self.ctx.bodies,
                .slots = self.ctx.slots,
                .summaries = self.ctx.summaries,
                .body = body_idx,
                .growth = if (kind == .demanded) &growth else null,
                .prepare_scratch = &worker.prepare_scratch,
                .scratch = scratch,
                .lasting = worker.lasting.allocator(),
                .owner = kept,
            });
        }
    };

    const owner = if (memo) |active_memo|
        active_memo.arena.allocator()

    else switch (kind) {
        .settled => reuse_scratch.allocator(),
        .demanded => ctx.temporary,
        .planned => ctx.allocator,
    };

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
                const probe = try Intake.probeFollowing(kind, memo.?, ctx, w0.kept.allocator(), w0.scratch.allocator(), body_idx);
                _ = w0.scratch.reset(.{ .retain_with_limit = 128 << 10 });
                slot.encoded = probe.encoded;

                if (probe.cached) |cached_val| {
                    slot.follow_cached = cached_val;
                } else {
                    var growth: Growth.Rows = if (kind == .demanded) ctx.bodies.units[body_idx].growth else .{};

                    slot.analysis = try Analysis.run(kind, kind != .planned, .{
                        .bodies = ctx.bodies,
                        .slots = ctx.slots,
                        .summaries = ctx.summaries,
                        .body = body_idx,
                        .growth = if (kind == .demanded) &growth else null,
                        .prepare_scratch = &w0.prepare_scratch,
                        .scratch = w0.scratch.allocator(),
                        .lasting = w0.lasting.allocator(),
                        .owner = w0.kept.allocator(),
                    });

                    _ = w0.scratch.reset(.{ .retain_with_limit = 128 << 10 });
                }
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

    return if (kind == .planned) .{ .plans = out_plans } else .{ .items = out_fbs };
}

const Reuse = struct {
    const entry = zx.facade.OperationWith(@import("generated_genz_analysis_facade"), "UniquenessVisitReuse", "uniqueness_visit_reuse", .{ .wrap_out = true });
    const Input = zx.facade.DerefOne(entry.Input);
    const Settled = rows.Target(Input, "settlement");
    const Demanded = rows.Target(Input, "demand");
    const Planned = rows.Target(Input, "plan");
    const Origin = @FieldType(Demanded, "origin");
    const MemoTarget = rows.Target(Planned, "memo");

    fn run(allocator: std.mem.Allocator, input: Input) Error!@typeInfo(entry.ValueOutput).optional.child {
        return (entry.executeCanonical(allocator, input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => std.debug.panic("ownership visit reuse failed: {s}", .{@errorName(err)}),
        }).?;
    }

    fn apply(comptime kind: Memo.Kind, scratch: std.mem.Allocator, owner: std.mem.Allocator, ctx: *Context, growth: *Growth.Rows, source: *const Memo.Result(kind), origin: Origin, memo: ?*Memo) Error!Analysis.Output(kind, false) {
        if (kind == .planned and origin == .Cached) return .{ .record = source.* };

        if (kind == .settled and memo == null) {
            if (source.passed.callees.len == 0) {
                return .{ .record = .{ .passed = source.passed, .output = source.output }, .changed = &.{}, .row = null };
            }

            var any_change = false;

            outer: for (source.passed.callees, source.passed.guarantees) |callee, levels| {
                const row = ctx.summaries.input[callee];

                for (levels, 0..) |incoming, slot| {
                    const before = row[slot].load();
                    const same_settled = before == incoming and before != 5 and before != 7;

                    if (before != 4 and !same_settled) {
                        any_change = true;

                        break :outer;
                    }
                }
            }

            if (!any_change) {
                return .{ .record = .{ .passed = source.passed, .output = source.output }, .changed = &.{}, .row = null };
            }
        }

        const target = Publication.view(kind, MemoTarget, memo);
        const summaries = ctx.summaries;
        const plan = if (kind == .planned) source.plan() else {};
        const settled_contrib = if (kind == .settled) zx.columns.view(rows.Target(Settled, "contributions"), source.passed) else undefined;

        const settled_val: Settled = if (kind == .settled) .{
            .inputs = @ptrCast(&summaries.input),
            .contributions = zx.facade.ref(@FieldType(Settled, "contributions"), &settled_contrib),
            .save = if (target) |*v| zx.facade.ref(@FieldType(Settled, "save"), v) else null,
        } else undefined;

        const demand_marks = if (kind == .demanded) zx.columns.view(rows.Target(Demanded, "marks"), source.marks) else undefined;

        const demand_val: Demanded = if (kind == .demanded) .{
            .inputs = @ptrCast(&summaries.inputs),
            .outputs = @ptrCast(&summaries.outputs),
            .marks = zx.facade.ref(@FieldType(Demanded, "marks"), &demand_marks),
            .origin = origin,
            .grew = origin == .Ahead and source.grew,
            .save = if (target) |*v| zx.facade.ref(@FieldType(Demanded, "save"), v) else null,
        } else undefined;

        const plan_src = if (kind == .planned) plan.columns(rows.Target(Planned, "source")) else undefined;

        const plan_val: Planned = if (kind == .planned) .{
            .source = zx.facade.ref(@FieldType(Planned, "source"), &plan_src),
            .memo = if (target) |*v| zx.facade.ref(@FieldType(Planned, "memo"), v) else null,
        } else undefined;

        const result = try run(if (kind == .planned) owner else scratch, .{
            .settlement = if (kind == .settled) zx.facade.ref(@FieldType(Input, "settlement"), &settled_val) else null,
            .demand = if (kind == .demanded) zx.facade.ref(@FieldType(Input, "demand"), &demand_val) else null,
            .plan = if (kind == .planned) zx.facade.ref(@FieldType(Input, "plan"), &plan_val) else null,
        });

        const snapshot: Growth.Rows = if (kind == .demanded) .{ .normalized = source.normalized, .renewed = source.renewed } else .{};
        const copy_norm = kind == .demanded and result.retain_growth and !snapshot.normalized.sameStorage(growth.normalized);
        const copy_ren = kind == .demanded and result.retain_growth and !snapshot.renewed.sameStorage(growth.renewed);
        const need_retain = (memo != null and kind != .planned) or copy_norm or copy_ren;
        const ret_passed = if (memo != null and kind == .settled) zx.columns.view(rows.Target(Retained.Settlement, "passed"), source.passed) else undefined;

        const ret_settlement: Retained.Settlement = if (memo != null and kind == .settled) .{
            .passed = zx.facade.ref(@FieldType(Retained.Settlement, "passed"), &ret_passed),
            .levels = std.mem.sliceAsBytes(source.output),
        } else undefined;

        const ret_marks = if (memo != null and kind == .demanded) zx.columns.view(Retained.Marks, source.marks) else undefined;
        const ret_norm = if (copy_norm) zx.columns.view(rows.Target(Retained.Input, "normalized"), snapshot.normalized) else undefined;
        const ret_ren = if (copy_ren) zx.columns.view(rows.Target(Retained.Input, "renewed"), snapshot.renewed) else undefined;

        const retained = if (need_retain) try rows.Retain.retain(Retained.entry, owner, Retained.Input{
            .settlement = if (memo != null and kind == .settled) zx.facade.ref(@FieldType(Retained.Input, "settlement"), &ret_settlement) else null,
            .marks = if (memo != null and kind == .demanded) zx.facade.ref(@FieldType(Retained.Input, "marks"), &ret_marks) else null,
            .reads = null,
            .normalized = if (copy_norm) zx.facade.ref(@FieldType(Retained.Input, "normalized"), &ret_norm) else null,
            .renewed = if (copy_ren) zx.facade.ref(@FieldType(Retained.Input, "renewed"), &ret_ren) else null,
        }) else undefined;

        const record: Memo.Result(kind) = switch (kind) {
            .settled => if (memo != null)
                Retained.settlement(retained.settlement.?)
            else
                .{ .passed = source.passed, .output = source.output },
            .demanded => .{
                .marks = if (memo != null) zx.columns.view(Function.MarkColumns, retained.marks.?) else source.marks,
                .normalized = if (copy_norm) zx.columns.view(@FieldType(Growth.Rows, "normalized"), retained.normalized.?) else snapshot.normalized,
                .renewed = if (copy_ren) zx.columns.view(@FieldType(Growth.Rows, "renewed"), retained.renewed.?) else snapshot.renewed,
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

const Intake = struct {
    const BodyRows = @import("../memo.zig").BodyRows;
    const target = @import("../row_output.zig").Target;
    const entry = zx.facade.Operation(@import("generated_genz_analysis_facade"), "UniquenessVisitIntake", "uniqueness_visit_intake");
    const Input = zx.facade.DerefOne(entry.Input);
    const Probe = target(Input, "memo");
    const History = target(Input, "history");

    fn execute(allocator: std.mem.Allocator, input: Input) Error!entry.Output {
        return entry.executeCanonical(allocator, input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => std.debug.panic("ownership visit intake failed: {s}", .{@errorName(err)}),
        };
    }

    const ReadOnlyProbe = struct {
        cached_row: ?u32 = null,
        digest: ?[32]u8 = null,
        encoded: ?[]const u8 = null,
    };
    pub fn probeReadOnly(comptime kind: Memo.Kind, memo: *const Memo, ctx: *const Context, kept: std.mem.Allocator, scratch: std.mem.Allocator, index: usize) Error!ReadOnlyProbe {
        const rounds = &ctx.rounds.?;
        const table = &@field(memo, @tagName(kind));
        const Body = target(Probe, "rows");
        const probe_rows = rounds.memo_rows.view(Body);
        const probe_sums = BodyRows.summaries(target(Probe, "summaries"), ctx.summaries);
        const probe_tbl = table.probe(target(Probe, "table"));

        const probe: Probe = .{
            .rows = zx.facade.ref(@FieldType(Probe, "rows"), &probe_rows),
            .summaries = zx.facade.ref(@FieldType(Probe, "summaries"), &probe_sums),
            .index = index,
            .kind = @fromBackingInt(@backingInt(kind)),
            .table = zx.facade.ref(@FieldType(Probe, "table"), &probe_tbl),
            .persistent = memo.persistent,
        };

        const result = try execute(scratch, .{
            .memo = zx.facade.ref(@FieldType(Input, "memo"), &probe),
            .history = null,
            .recording = ctx.replay.recording != null,
        });

        return .{
            .cached_row = if (result.origin == .Cached) result.memo_row else null,
            .digest = if (result.digest) |d| d[0..32].* else null,
            .encoded = if (result.encoded) |e| try kept.dupe(u8, e) else null,
        };
    }

    pub fn probeFollowing(comptime kind: Memo.Kind, memo: *Memo, ctx: *Context, kept: std.mem.Allocator, scratch: std.mem.Allocator, index: usize) Error!struct { cached: ?Memo.Result(kind), encoded: ?[]const u8 } {
        const rounds = &ctx.rounds.?;
        const table = &@field(memo, @tagName(kind));
        const previous: ?*const Trace = ctx.replay.trace;
        const history: ?@FieldType(Trace, @tagName(kind)) = if (previous) |trace| @field(trace, @tagName(kind)) else null;
        const states = if (history) |visits_tbl| zx.memory.borrowSliceColumn(&.{"state"}, visits_tbl.entries.items) else undefined;
        const Body = target(Probe, "rows");
        const probe_rows = rounds.memo_rows.view(Body);
        const probe_sums = BodyRows.summaries(target(Probe, "summaries"), ctx.summaries);
        const probe_tbl = table.probe(target(Probe, "table"));

        const probe: Probe = .{
            .rows = zx.facade.ref(@FieldType(Probe, "rows"), &probe_rows),
            .summaries = zx.facade.ref(@FieldType(Probe, "summaries"), &probe_sums),
            .index = index,
            .kind = @fromBackingInt(@backingInt(kind)),
            .table = zx.facade.ref(@FieldType(Probe, "table"), &probe_tbl),
            .persistent = memo.persistent,
        };

        const hist_sel = if (history != null) ctx.replay.selection(target(History, "selection"), kind, index, history.?, false) else undefined;

        const hist_val: History = if (history != null) .{
            .selection = zx.facade.ref(@FieldType(History, "selection"), &hist_sel),
            .states = zx.columns.pointer(@FieldType(History, "states"), &states),
        } else undefined;

        const result = try execute(scratch, .{
            .memo = zx.facade.ref(@FieldType(Input, "memo"), &probe),
            .history = if (history != null) zx.facade.ref(@FieldType(Input, "history"), &hist_val) else null,
            .recording = ctx.replay.recording != null,
        });

        if (result.digest) |digest| @memcpy(&memo.key, digest);
        if (result.memo_row) |row| table.values.items[row].used = true;
        if (history) |visits_tbl| try ctx.replay.advance(kind, index, visits_tbl.starts, result.next);
        if (!result.following) ctx.replay.trace = null;

        const cached = if (result.record) |record|
            (if (record.trace) history.?.entries.items[record.row].value else table.values.items[record.row])

        else
            null;

        return .{
            .cached = cached,
            .encoded = if (result.encoded) |e| try kept.dupe(u8, e) else null,
        };
    }
};

pub const Analysis = struct {
    const updates = @import("../summaries.zig").Updates;
    const Bodies = @import("bodies.zig");
    const Slots = @import("../slots.zig");
    const Summaries = @import("../summaries.zig");
    const generated = zx.facade.Operation(@import("generated_genz_analysis_facade"), "UniquenessFunctionVisit", "uniqueness_function_visit");
    const Input = zx.facade.DerefOne(generated.Input);
    const Body = rows.Target(Input, "body");
    pub const Passed = rows.Target(zx.facade.DerefOne(generated.Output), "passed");

    const Frame = struct {
        body: Bodies.View,
        unit: *Bodies.Unit,
        growth: *Growth.Rows,
        slots: Slots,
        summaries: *Summaries,
        prepare_scratch: *std.heap.ArenaAllocator,
        scratch: std.mem.Allocator,
        lasting: std.mem.Allocator,
        owner: std.mem.Allocator,
        restored_growth: bool = false,
        memo: ?*Memo = null,
    };

    pub fn run(comptime kind: Memo.Kind, comptime deferred: bool, in: Request) Error!Output(kind, deferred) {
        const unit = &in.bodies.units[in.body];

        return visit(kind, deferred, false, .{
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
        });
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
        const facts = try frame.unit.facts(frame.lasting, frame.prepare_scratch, frame.body, frame.slots, frame.summaries);
        const metadata = frame.summaries;
        const types = zx.ir.TypeTable.borrow(zx.facade.DerefField(Input, "types"), frame.slots.types);
        const growth = frame.growth;
        const Snapshot = rows.Target(Body, "growth");
        const BodyLayout = rows.Target(Body, "layout");
        const index = if (frame.body.function) |function| @as(?u32, @intCast(function)) else null;
        const input_lengths = zx.memory.borrowSliceLengths(metadata.input);
        const output_lengths = zx.memory.borrowSliceLengths(metadata.output);
        const body_layout: BodyLayout = .{ .offsets = frame.slots.offsets, .members = @ptrCast(frame.slots.members), .unwrapped = @ptrCast(frame.slots.unwrapped) };
        const norm_view = zx.columns.view(rows.Target(Snapshot, "normalized"), growth.normalized);
        const ren_view = zx.columns.view(rows.Target(Snapshot, "renewed"), growth.renewed);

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
            .index = index,
            .input = @ptrCast(&metadata.input),
            .output = @ptrCast(&metadata.output),
            .input_lengths = zx.columns.pointer(@FieldType(Body, "input_lengths"), &input_lengths),
            .output_lengths = zx.columns.pointer(@FieldType(Body, "output_lengths"), &output_lengths),
            .held = metadata.held,
            .written = metadata.written,
            .record = false,
            .growth = zx.facade.ref(@FieldType(Body, "growth"), &growth_snap),
        };

        const target = Publication.view(kind, rows.Target(Input, "memo"), frame.memo);
        const demand_input_lengths = zx.memory.borrowSliceLengths(metadata.inputs);
        const demand_output_lengths = zx.memory.borrowSliceLengths(metadata.outputs);
        const Demand = rows.Target(Input, "demand");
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
            .memo = if (target) |*view| zx.facade.ref(@FieldType(Input, "memo"), view) else null,
            .settling = kind == .settled,
            .demand = if (kind == .demanded) zx.facade.ref(@FieldType(Input, "demand"), &demand_val) else null,
        };

        const value = generated.executeCanonical(frame.scratch, input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => std.debug.panic("ownership visit failed: {s}", .{@errorName(err)}),
        };

        if (kind == .planned) {
            const source_plan = Function.Plan.fromColumns(value.plan.?);
            const retained = try source_plan.copy(frame.owner);
            const planned = Memo.Planned.fromPlan(retained);

            return .{
                .record = planned,
                .row = try Publication.commit(kind, frame.memo, planned, value.publication),
            };
        }

        const snap_growth: ?Growth.Rows = if (kind == .demanded) if (value.growth) |snapshot| zx.columns.view(Growth.Rows, snapshot) else null else null;
        const prev_growth = if (frame.restored_growth) Growth.Rows{} else growth.*;
        const copy_norm = if (snap_growth) |s| !s.normalized.sameStorage(prev_growth.normalized) else false;
        const copy_ren = if (snap_growth) |s| !s.renewed.sameStorage(prev_growth.renewed) else false;
        const retain_settlement = (deferred or frame.memo != null) and kind == .settled;
        const retain_marks = (deferred or frame.memo != null) and kind == .demanded;
        const need_retain = retain_settlement or retain_marks or copy_norm or copy_ren;
        const ret_s = if (retain_settlement) zx.columns.view(Retained.Settlement, value) else undefined;
        const ret_m = if (retain_marks) zx.columns.view(Retained.Marks, value.marks) else undefined;
        const ret_n = if (copy_norm) zx.columns.view(rows.Target(Retained.Input, "normalized"), snap_growth.?.normalized) else undefined;
        const ret_rn = if (copy_ren) zx.columns.view(rows.Target(Retained.Input, "renewed"), snap_growth.?.renewed) else undefined;

        const retained = if (need_retain) try rows.Retain.retain(Retained.entry, frame.owner, Retained.Input{
            .settlement = if (retain_settlement) zx.facade.ref(@FieldType(Retained.Input, "settlement"), &ret_s) else null,
            .marks = if (retain_marks) zx.facade.ref(@FieldType(Retained.Input, "marks"), &ret_m) else null,
            .reads = null,
            .normalized = if (copy_norm) zx.facade.ref(@FieldType(Retained.Input, "normalized"), &ret_n) else null,
            .renewed = if (copy_ren) zx.facade.ref(@FieldType(Retained.Input, "renewed"), &ret_rn) else null,
        }) else undefined;

        var next_growth: ?Growth.Rows = null;

        const published: Memo.Result(kind) = switch (kind) {
            .settled => if (retain_settlement) Retained.settlement(retained.settlement.?) else .{
                .passed = zx.columns.view(Passed, value.passed),
                .output = std.mem.bytesAsSlice(Level, value.levels),
            },
            .demanded => demand: {
                const marks: Function.MarkColumns = if (retain_marks) zx.columns.view(Function.MarkColumns, retained.marks.?) else .{};

                const updated: Growth.Rows = if (snap_growth) |s| .{
                    .normalized = if (copy_norm) zx.columns.view(@FieldType(Growth.Rows, "normalized"), retained.normalized.?) else s.normalized,
                    .renewed = if (copy_ren) zx.columns.view(@FieldType(Growth.Rows, "renewed"), retained.renewed.?) else s.renewed,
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
        growth: ?*Growth.Rows,
        prepare_scratch: *std.heap.ArenaAllocator,
        scratch: std.mem.Allocator,
        lasting: std.mem.Allocator,
        owner: std.mem.Allocator,
        restored_growth: bool = false,
        memo: ?*Memo = null,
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
