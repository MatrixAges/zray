const std = @import("std");
const zx = @import("zx");
const rows = @import("../row_output.zig");
const Growth = rows.Growth;
const Updates = @import("../summaries.zig").Updates;
const Context = @import("../root.zig").Context;
const Ahead = @import("../ahead.zig");
const Function = @import("../function.zig");
const Memo = @import("../memo.zig");
const Round = @import("../work.zig").Round;
const compute = Analysis.Compute;
const Error = std.mem.Allocator.Error;

pub fn settle(ctx: *Context, round: *std.heap.ArenaAllocator, index: usize) Error!Round.Feedback {
    return runForeground(.settled, true, ctx, round, index);
}

pub fn demand(ctx: *Context, round: *std.heap.ArenaAllocator, index: usize) Error!Round.Feedback {
    return runForeground(.demanded, true, ctx, round, index);
}

pub fn plan(ctx: *Context, round: *std.heap.ArenaAllocator, index: usize) Error!Function.Plan {
    return switch (ctx.memo.persistent) {
        inline else => |persistent| runForeground(.planned, persistent, ctx, round, index),
    };
}

fn ForegroundOutput(comptime kind: Memo.Kind) type {
    return if (kind == .planned) Function.Plan else Round.Feedback;
}

fn runForeground(comptime kind: Memo.Kind, comptime persistent: bool, ctx: *Context, round: *std.heap.ArenaAllocator, index: usize) Error!ForegroundOutput(kind) {
    const choice = try Intake.run(kind, persistent, ctx, round, index);
    const scratch = round.allocator();
    const memo: ?*Memo = if (persistent) ctx.memo else null;
    const owner = if (memo) |cache| cache.arena.allocator() else ctx.allocator;
    const growth = &ctx.bodies.units[index].growth;

    const result = switch (choice.origin) {
        .Analyze => try compute.run(kind, false, .{
            .bodies = ctx.bodies,
            .slots = ctx.slots,
            .summaries = ctx.summaries,
            .body = index,
            .growth = growth,
            .scratch = scratch,
            .lasting = if (kind == .planned) ctx.roundMemory() else ctx.rounds.?.ahead.kept(),
            .owner = owner,
            .memo = memo,
        }),
        .Cached => try Reuse.apply(kind, scratch, owner, ctx, growth, &choice.cached.?, .Cached, null),
        .Ahead => try Reuse.apply(kind, scratch, owner, ctx, growth, &choice.ahead.?.record, .Ahead, memo),
    };

    const record = result.record;

    if (choice.encoded) |state| try ctx.replay.met(kind, index, record, state);

    return switch (kind) {
        .settled => .{ .body = index, .changed = result.changed, .levels = record.output },
        .demanded => .{ .body = index, .changed = result.changed, .grew = record.grew },
        .planned => if (persistent) try record.plan().copy(ctx.allocator) else record.plan(),
    };
}

pub fn copyPlan(owner: std.mem.Allocator, source: *const Function.Plan) Error!Function.Plan {
    const adopted = try Reuse.run(owner, .{ .settlement = null, .demand = null, .plan = &.{ .source = &Reuse.planView(source), .memo = null } });

    return Function.Plan.fromColumns(adopted.plan.?);
}

const Reuse = struct {
    const entry = @import("generated_uniqueness_visit_reuse");
    const Input = std.meta.Child(entry.Input);
    const Settled = rows.Target(Input, "settlement");
    const Demanded = rows.Target(Input, "demand");
    const Planned = rows.Target(Input, "plan");
    const Origin = @FieldType(Demanded, "origin");
    const MemoTarget = rows.Target(Planned, "memo");

    fn run(allocator: std.mem.Allocator, input: Input) Error!@typeInfo(entry.Output).optional.child {
        return (entry.executeIn(allocator, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => std.debug.panic("ownership visit reuse failed: {s}", .{@errorName(err)}),
        }).?;
    }

    fn planView(source: *const Function.Plan) rows.Target(Planned, "source") {
        return zx.columns.storage.view(rows.Target(Planned, "source"), .{
            .flags = source.flags,
            .renewals = &source.renewals,
            .transfers = source.transfers,
            .slot_first = source.slot_first,
        });
    }

    fn apply(comptime kind: Memo.Kind, scratch: std.mem.Allocator, owner: std.mem.Allocator, ctx: *Context, growth: *Growth.Rows, source: *const Memo.Result(kind), origin: Origin, memo: ?*Memo) Error!compute.Output(kind, false) {
        if (kind == .planned and origin == .Cached) return .{ .record = source.* };

        var stored: @import("../memo/table.zig").Record.Frame(kind, MemoTarget) = undefined;

        if (memo) |cache| stored.open(cache);

        const save = if (memo != null) &stored.target else null;
        const summaries = ctx.summaries;

        const result = try run(if (kind == .planned) owner else scratch, .{
            .settlement = if (kind == .settled) &.{
                .inputs = @ptrCast(&summaries.input),
                .contributions = &zx.columns.view(rows.Target(Settled, "contributions"), source.passed),
                .save = save,
            } else null,
            .demand = if (kind == .demanded) &.{
                .inputs = @ptrCast(&summaries.inputs),
                .outputs = @ptrCast(&summaries.outputs),
                .marks = &zx.columns.view(rows.Target(Demanded, "marks"), source.marks),
                .origin = origin,
                .grew = origin == .Ahead and source.grew,
                .save = save,
            } else null,
            .plan = if (kind == .planned) &.{ .source = &planView(&source.plan()), .memo = save } else null,
        });

        const record: Memo.Result(kind) = switch (kind) {
            .settled => if (memo != null) try rows.settlement(owner, .{ .passed = &source.passed, .levels = std.mem.sliceAsBytes(source.output) }) else source.*,
            .demanded => demand: {
                const snapshot: Growth.Rows = .{ .normalized = source.normalized, .renewed = source.renewed };
                const next = if (result.retain_growth) try snapshot.retain(owner, growth.*) else snapshot;
                const marks = if (memo != null) try rows.retainColumns(owner, source.marks) else source.marks;

                break :demand .{ .marks = marks, .normalized = next.normalized, .renewed = next.renewed, .grew = source.grew };
            },
            .planned => Memo.Planned.fromPlan(Function.Plan.fromColumns(result.plan.?)),
        };

        errdefer if (kind == .demanded and memo != null) rows.releaseColumns(owner, record.marks);

        const row = try stored.publish(record, result.publication);

        switch (kind) {
            .settled => Updates.commit(summaries.input, &.{}, result.updates),
            .demanded => {
                if (result.install_growth) growth.* = .{ .normalized = record.normalized, .renewed = record.renewed };

                Updates.commit(summaries.inputs, summaries.outputs, result.updates);
            },
            .planned => {},
        }

        return .{ .record = record, .changed = result.changed, .row = row };
    }
};

const Intake = struct {
    const Trace = @import("../trace.zig");
    const BodyRows = @import("../memo.zig").BodyRows;
    const target = @import("../row_output.zig").Target;
    const entry = @import("generated_uniqueness_visit_intake");
    const Input = std.meta.Child(entry.Input);
    const Probe = target(Input, "memo");
    const Reads = std.meta.Child(@typeInfo(@FieldType(Input, "ahead_reads")).optional.child);
    const IntakeOutput = std.meta.Child(entry.Output);
    const History = target(Input, "history");
    pub const Origin = @FieldType(IntakeOutput, "origin");

    fn Decision(comptime kind: Memo.Kind) type {
        return struct { origin: Origin, cached: ?Memo.Result(kind), ahead: ?Ahead.Found(kind), encoded: ?[]const u8 };
    }
    pub fn run(comptime kind: Memo.Kind, comptime persistent: bool, ctx: *Context, scratch: *std.heap.ArenaAllocator, index: usize) std.mem.Allocator.Error!Decision(kind) {
        const ahead = &ctx.rounds.?.ahead;
        const memo = ctx.memo;
        const table = &@field(memo, @tagName(kind));
        const previous: ?*const Trace = if (persistent) ctx.replay.trace else null;
        const history: ?@FieldType(Trace, @tagName(kind)) = if (previous) |trace| @field(trace, @tagName(kind)) else null;
        const states = if (history) |visits| zx.memory.borrowSliceColumn(&.{"state"}, visits.entries.items) else undefined;
        const Body = target(Probe, "rows");

        const probe: Probe = if (persistent) .{
            .rows = &ahead.memo_rows.view(Body),
            .summaries = &BodyRows.summaries(target(Probe, "summaries"), ctx.summaries),
            .index = index,
            .kind = @fromBackingInt(@backingInt(kind)),
            .table = &table.probe(target(Probe, "table")),
        } else undefined;

        const worker = ahead.pool.count() != 0;
        const ahead_ready = if (worker) try @import("../ahead.zig").Schedule.take(ahead.states, ahead.dirty, index) else false;
        const found = if (ahead_ready) ahead.result(kind, index) else null;
        var reads: target(Reads, "reads") = undefined;
        var tables: [table_info.field_names.len]Table = undefined;

        const snapshot: ?Reads = if (ahead_ready and kind != .planned) bound: {
            inline for (table_info.field_names, table_info.field_values) |name, value| {
                tables[value] = @ptrCast(&@field(ctx.summaries, name));
            }

            reads = zx.columns.view(@TypeOf(reads), found.?.reads);

            break :bound .{ .reads = &reads, .tables = &tables };
        } else null;

        _ = scratch.reset(.retain_capacity);

        const input: Input = .{
            .memo = if (persistent) &probe else null,
            .history = if (history != null) &.{
                .selection = &ctx.replay.selection(target(History, "selection"), kind, index, history.?, false),
                .states = zx.columns.pointer(@FieldType(History, "states"), &states),
            } else null,
            .recording = ctx.replay.recording != null,
            .ahead_ready = ahead_ready,
            .ahead_reads = if (snapshot) |*value| value else null,
        };

        const result = entry.executeIn(scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => std.debug.panic("ownership visit intake failed: {s}", .{@errorName(err)}),
        };

        if (result.digest) |digest| @memcpy(&memo.key, digest);
        if (result.memo_row) |row| table.values.items[row].used = true;
        if (history) |visits| try ctx.replay.advance(kind, index, visits.starts, result.next);
        if (!result.following) ctx.replay.trace = null;

        const cached = if (history) |visits|
            (if (result.trace_row) |row| visits.entries.items[row].value else if (result.memo_row) |row| table.values.items[row] else null)

        else if (result.memo_row) |row|
            table.values.items[row]
        else
            null;

        return .{
            .origin = result.origin,
            .cached = cached,
            .ahead = if (result.origin == .Ahead) found else null,
            .encoded = result.encoded,
        };
    }

    const table_info = @typeInfo(Function.Table).@"enum";
    const Table = std.meta.Elem(@FieldType(Reads, "tables"));
};

pub const Analysis = struct {
    const updates = @import("../summaries.zig").Updates;
    const Bodies = @import("bodies.zig");
    const Slots = @import("../slots.zig");
    const Summaries = @import("../summaries.zig");
    const record = @import("../memo/table.zig").Record;
    const generated = @import("generated_uniqueness_function_visit");
    const Input = std.meta.Child(generated.Input);
    const Body = rows.Target(Input, "body");
    pub const Passed = rows.Target(std.meta.Child(generated.Output), "passed");

    const Frame = struct {
        body: Bodies.View,
        unit: *Bodies.Unit,
        growth: *Growth.Rows,
        slots: Slots,
        summaries: *Summaries,
        scratch: std.mem.Allocator,
        lasting: std.mem.Allocator,
        owner: std.mem.Allocator,
        restored_growth: bool = false,
        memo: ?*Memo = null,
    };

    pub fn run(comptime kind: Memo.Kind, comptime deferred: bool, in: Compute.Request) Error!Compute.Output(kind, deferred) {
        const unit = &in.bodies.units[in.body];

        return visit(kind, deferred, false, .{
            .body = Bodies.View.at(in.bodies.program, in.body),
            .unit = unit,
            .growth = in.growth orelse &unit.growth,
            .slots = in.slots,
            .summaries = in.summaries,
            .scratch = in.scratch,
            .lasting = in.lasting,
            .owner = in.owner,
            .restored_growth = in.restored_growth,
            .memo = in.memo,
        });
    }

    pub fn entry(owner: std.mem.Allocator, scratch: std.mem.Allocator, body: Bodies.View, unit: *Bodies.Unit, slots: Slots, summaries: *Summaries) Error!Function.Plan {
        const result = try visit(.planned, false, true, .{
            .body = body,
            .unit = unit,
            .growth = &unit.growth,
            .slots = slots,
            .summaries = summaries,
            .scratch = scratch,
            .lasting = scratch,
            .owner = owner,
        });

        return result.record.plan();
    }

    fn visit(comptime kind: Memo.Kind, comptime deferred: bool, comptime independent: bool, frame: Frame) Error!Compute.Output(kind, deferred) {
        const facts = try frame.unit.facts(frame.lasting, frame.scratch, frame.body, frame.slots, frame.summaries);
        const metadata = frame.summaries;
        const types = zx.ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), frame.slots.types);
        const growth = frame.growth;
        const normalized: GrowthView.Stored = .{ .keys32 = growth.normalized.keys, .keys64 = &.{}, .wants = growth.normalized.wants };
        const renewed: GrowthView.Stored = .{ .keys32 = &.{}, .keys64 = growth.renewed.keys, .wants = growth.renewed.wants };
        const index = if (frame.body.function) |function| @as(?u32, @intCast(function)) else null;
        const input_lengths = zx.memory.borrowSliceLengths(metadata.input);
        const output_lengths = zx.memory.borrowSliceLengths(metadata.output);

        const body: Body = .{
            .facts = zx.columns.pointer(@FieldType(Body, "facts"), facts),
            .expressions = zx.columns.pointer(@FieldType(Body, "expressions"), frame.body.expressions),
            .layout = &.{ .offsets = frame.slots.offsets, .members = @ptrCast(frame.slots.members), .unwrapped = @ptrCast(frame.slots.unwrapped) },
            .counts = frame.slots.counts,
            .symbols = frame.body.symbols.count(),
            .index = index,
            .input = @ptrCast(&metadata.input),
            .output = @ptrCast(&metadata.output),
            .input_lengths = zx.columns.pointer(@FieldType(Body, "input_lengths"), &input_lengths),
            .output_lengths = zx.columns.pointer(@FieldType(Body, "output_lengths"), &output_lengths),
            .held = metadata.held,
            .written = metadata.written,
            .record = deferred,
            .normalized = &GrowthView.bind(&normalized),
            .renewed = &GrowthView.bind(&renewed),
        };

        var stored: record.Frame(kind, rows.Target(Input, "memo")) = undefined;

        if (frame.memo) |cache| stored.open(cache);

        const demand_input_lengths = zx.memory.borrowSliceLengths(metadata.inputs);
        const demand_output_lengths = zx.memory.borrowSliceLengths(metadata.outputs);
        const Demand = rows.Target(Input, "demand");
        const Exchange = std.meta.Child(@FieldType(Demand, "exchange"));

        const input: Input = .{
            .body = &body,
            .types = &types,
            .deferred = deferred,
            .independent = independent,
            .memo = if (frame.memo != null) &stored.target else null,
            .settling = kind == .settled,
            .demand = if (kind == .demanded) &.{
                .exchange = &.{
                    .return_allocations = metadata.return_allocations,
                    .inputs = @ptrCast(&metadata.inputs),
                    .outputs = @ptrCast(&metadata.outputs),
                    .input_lengths = zx.columns.pointer(@FieldType(Exchange, "input_lengths"), &demand_input_lengths),
                    .output_lengths = zx.columns.pointer(@FieldType(Exchange, "output_lengths"), &demand_output_lengths),
                    .deferred = deferred,
                },
                .restored_growth = frame.restored_growth,
            } else null,
        };

        const value = generated.executeIn(frame.scratch, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => std.debug.panic("ownership visit failed: {s}", .{@errorName(err)}),
        };

        if (kind == .planned) {
            const source_plan = Function.Plan.fromColumns(value.plan.?);
            const retained = try source_plan.copy(frame.owner);
            const planned = Memo.Planned.fromPlan(retained);

            return .{
                .record = planned,
                .row = try stored.publish(planned, value.publication),
            };
        }

        const retained_reads = if (deferred) try rows.retainColumns(frame.owner, zx.columns.view(Function.ReadColumns, value.reads)) else {};

        errdefer if (deferred) rows.releaseColumns(frame.owner, retained_reads);

        var next_growth: ?Growth.Rows = null;

        const published: Memo.Result(kind) = switch (kind) {
            .settled => try rows.settlement(frame.owner, value),
            .demanded => demand: {
                const marks = try rows.retainColumns(frame.owner, zx.columns.view(Function.MarkColumns, value.marks));

                errdefer rows.releaseColumns(frame.owner, marks);

                const updated = if (value.growth) |snapshot| retained: {
                    // Replay reconstructs its inputs in the scan arena, which the next scan resets.
                    const previous = if (frame.restored_growth) Growth.Rows{} else growth.*;

                    break :retained try zx.columns.view(Growth.Rows, snapshot).retain(frame.owner, previous);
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

        const row = try stored.publish(published, value.publication);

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
            .reads = retained_reads,
            .row = row,
        };
    }

    const GrowthView = struct {
        const Rows = std.meta.Child(@FieldType(Body, "normalized"));
        const Stored = std.meta.Child(@typeInfo(@FieldType(Rows, "stored")).optional.child);

        fn bind(stored: *const Stored) Rows {
            const count = stored.wants.len;

            return .{ .count = count, .stored = if (count != 0) stored else null, .items = &.{} };
        }
    };
    pub const Compute = struct {
        pub const Request = struct {
            bodies: *const Bodies,
            slots: Slots,
            summaries: *Summaries,
            body: usize,
            growth: ?*Growth.Store,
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
                reads: if (deferred) Function.ReadColumns else void = if (deferred) .{} else {},
                row: ?u32 = null,
            };
        }

        pub fn run(comptime kind: Memo.Kind, comptime deferred: bool, in: Request) std.mem.Allocator.Error!Output(kind, deferred) {
            return Analysis.run(kind, deferred, in);
        }
    };
};
