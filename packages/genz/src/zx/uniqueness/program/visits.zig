const std = @import("std");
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

    var visit: Visit(kind) = .{
        .ctx = ctx,
        .round = round,
        .index = index,
        .cached = choice.cached,
        .ahead = choice.ahead,
    };

    switch (choice.origin) {
        inline else => |origin| try visit.execute(persistent, origin),
    }

    return visit.output();
}

fn Visit(comptime kind: Memo.Kind) type {
    return struct {
        ctx: *Context,
        round: *std.heap.ArenaAllocator,
        index: usize,
        cached: ?Memo.Result(kind) = null,
        ahead: ?Ahead.Found(kind) = null,
        record: Memo.Result(kind) = undefined,
        changed: []const u64 = &.{},
        const Self = @This();
        fn execute(self: *Self, comptime persistent: bool, comptime origin: Intake.Origin) Error!void {
            if (origin == .Ahead) {
                try self.adopt(persistent);
            } else if (origin == .Cached and (kind != .planned or persistent)) {
                self.record = self.cached.?;

                if (kind != .planned) try self.apply();
            } else {
                try self.analyze(persistent);
            }

            if (kind != .planned or persistent) try self.ctx.replay.met(kind, self.index, self.record, self.ctx.memo);
            if (kind == .planned and persistent) self.record = Memo.Planned.fromPlan(try self.record.plan().copy(self.ctx.allocator));
        }
        fn owner(self: *Self, comptime persistent: bool) std.mem.Allocator {
            return if (persistent) self.ctx.memo.arena.allocator() else self.ctx.allocator;
        }
        fn adopt(self: *Self, comptime persistent: bool) Error!void {
            const found = self.ahead.?;
            const ctx = self.ctx;
            const scratch = self.round.allocator();

            self.record = switch (kind) {
                .settled => settled: {
                    const result = try SettlementVisit.apply(scratch, ctx.summaries, &.{ .passed = found.passed, .output = found.output }, ctx.memo);
                    self.changed = result.changed;

                    break :settled result.stored.?;
                },
                .demanded => adopted: {
                    const growth = &ctx.bodies.units[self.index].growth;
                    const result = try DemandVisit.apply(scratch, self.owner(persistent), ctx.summaries, growth, found.growth, found.marks, .Ahead, found.grew, ctx.memo);
                    self.changed = result.changed;

                    break :adopted result.stored.?;
                },
                .planned => try AdoptPlan.run(self.owner(persistent), &found, if (persistent) ctx.memo else null),
            };
        }
        fn analyze(self: *Self, comptime persistent: bool) Error!void {
            const ctx = self.ctx;

            const result = try compute.run(kind, false, .{
                .bodies = ctx.bodies,
                .slots = ctx.slots,
                .summaries = ctx.summaries,
                .body = self.index,
                .growth = &ctx.bodies.units[self.index].growth,
                .scratch = self.round.allocator(),
                .lasting = if (kind == .planned) ctx.roundMemory() else ctx.rounds.?.ahead.kept(),
                .owner = self.owner(persistent),
                .memo = if (persistent) ctx.memo else null,
            });

            self.record = result.record;
            self.changed = result.changed;
        }
        fn apply(self: *Self) Error!void {
            const ctx = self.ctx;
            const scratch = self.round.allocator();
            const record = self.record;

            self.changed = switch (kind) {
                .settled => (try SettlementVisit.apply(scratch, ctx.summaries, &record, null)).changed,
                .demanded => (try DemandVisit.apply(
                    scratch,
                    scratch,
                    ctx.summaries,
                    &ctx.bodies.units[self.index].growth,
                    .{ .normalized = record.normalized, .renewed = record.renewed },
                    record.marks,
                    .Cached,
                    false,
                    null,
                )).changed,
                .planned => unreachable,
            };
        }

        fn output(self: *const Self) ForegroundOutput(kind) {
            return switch (kind) {
                .settled => .{ .body = self.index, .changed = self.changed, .levels = self.record.output },
                .demanded => .{ .body = self.index, .changed = self.changed, .grew = self.record.grew },
                .planned => self.record.plan(),
            };
        }
    };
}

pub const AdoptPlan = struct {
    const zx = @import("zx");
    const record = @import("../memo/table.zig").Record;
    const publication = @import("../memo/table.zig").Publication;
    const rows = @import("../row_output.zig");
    const entry = @import("generated_uniqueness_visit_adopt_plan");
    const Input = std.meta.Child(entry.Input);
    pub const Adopted = struct { record: Memo.Planned, row: ?u32 };

    pub fn adopt(owner: std.mem.Allocator, source_plan: *const Function.Plan, memo: ?*Memo) std.mem.Allocator.Error!Adopted {
        var stored: record.Frame(.planned, rows.Target(Input, "memo")) = undefined;
        var host: publication.StoreHost(entry) = .{};

        if (memo) |cache| stored.open(cache);

        host.init(if (memo != null) stored.table.initial_used else 0, 0, false);

        const Source = rows.Target(Input, "source");

        const source = zx.columns.storage.view(Source, .{
            .flags = source_plan.flags,
            .renewals = &source_plan.renewals,
            .transfers = source_plan.transfers,
            .slot_first = source_plan.slot_first,
        });

        const input: Input = .{ .source = &source, .memo = if (memo != null) &stored.target else null };

        const retained = entry.executeIn(owner, &input, &host) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => std.debug.panic("plan adoption failed: {s}", .{@errorName(err)}),
        };

        const value = Memo.Planned.fromPlan(Function.Plan.fromColumns(retained.plan));

        if (memo != null) {
            stored.value = value;

            try stored.table.finish(host.state.*);
        }

        return .{
            .record = value,
            .row = if (retained.row) |row| @intCast(row) else null,
        };
    }
    pub fn run(owner: std.mem.Allocator, source_plan: *const Function.Plan, memo: ?*Memo) std.mem.Allocator.Error!Memo.Planned {
        return (try adopt(owner, source_plan, memo)).record;
    }
};

const DemandVisit = struct {
    const updates = @import("../summaries.zig").Updates;
    const zx = @import("zx");
    const Growth = @import("../row_output.zig").Growth;
    const Summaries = @import("../summaries.zig");
    const Level = @import("../summaries.zig").Level;
    const retention = @import("../row_output.zig").Retain;
    const rows = @import("../row_output.zig");
    const record = @import("../memo/table.zig").Record;
    const publication = @import("../memo/table.zig").Publication;
    const entry = @import("generated_uniqueness_visit_demand");
    const Input = std.meta.Child(entry.Input);
    const Origin = @FieldType(Input, "origin");
    const Save = rows.Target(Input, "save");
    pub const Adopted = struct { changed: []const u64, stored: ?Memo.Demanded };

    pub fn apply(allocator: std.mem.Allocator, owner: std.mem.Allocator, summaries: *Summaries, target: *Growth.Store, growth: Growth.Rows, marks: []const Function.Mark, comptime origin: Origin, grew: bool, memo: ?*Memo) std.mem.Allocator.Error!Adopted {
        var stored: record.Frame(.demanded, rows.Target(Save, "memo")) = undefined;
        var host: publication.StoreHost(entry) = .{};
        const output = zx.memory.borrowReadColumn(bool, "output", marks);
        const functions = zx.memory.borrowReadColumn(u32, "function", marks);
        const slots = zx.memory.borrowReadColumn(u32, "slot", marks);
        const wants = zx.memory.borrowReadColumn(Level, "want", marks);

        if (memo) |cache| stored.open(cache);

        host.init(if (memo != null) stored.table.initial_used else 0, 0, false);

        const input: Input = .{
            .inputs = @ptrCast(&summaries.inputs),
            .outputs = @ptrCast(&summaries.outputs),
            .marks = &.{
                .output = @ptrCast(&output),
                .functions = @ptrCast(&functions),
                .slots = @ptrCast(&slots),
                .wants = @ptrCast(&wants),
                .count = marks.len,
            },
            .origin = origin,
            .grew = grew,
            .save = if (memo != null) &.{
                .memo = &stored.target,
                .marks = &retention.rowInput(rows.Target(Save, "marks"), marks),
            } else null,
        };

        const result = entry.executeIn(allocator, &input, &host) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => std.debug.panic("demand visitation failed: {s}", .{@errorName(err)}),
        };

        var next_growth = target.*;

        if (result.retain_growth) {
            const normalized = try owner.dupe(Growth.Normalized, growth.normalized);

            errdefer owner.free(normalized);

            next_growth = .{
                .normalized = normalized,
                .renewed = try owner.dupe(Growth.Renewed, growth.renewed),
            };
        } else if (result.install_growth) {
            next_growth = growth;
        }

        if (result.marks) |retained| {
            stored.value = .{
                .marks = try retention.copyRows(Function.Mark, owner, retained),
                .normalized = next_growth.normalized,
                .renewed = next_growth.renewed,
                .grew = grew,
            };

            try stored.table.finish(host.state.*);
        }

        target.* = next_growth;

        updates.commit(summaries.inputs, summaries.outputs, result.updates);

        return .{ .changed = result.changed, .stored = if (memo != null) stored.value else null };
    }
};

const Intake = struct {
    const zx = @import("zx");
    const Level = @import("../summaries.zig").Level;
    const Trace = @import("../trace.zig");
    const RecordedVisit = Trace.ReplayControl.Visit;
    const BodyRows = @import("../memo.zig").BodyRows;
    const target = @import("../row_output.zig").Target;
    const entry = @import("generated_uniqueness_visit_intake");
    const Input = std.meta.Child(entry.Input);
    const Probe = target(Input, "memo");
    const Reads = std.meta.Child(@typeInfo(@FieldType(Input, "ahead_reads")).optional.child);
    const IntakeOutput = std.meta.Child(entry.Output);
    pub const Origin = @FieldType(IntakeOutput, "origin");

    fn Decision(comptime kind: Memo.Kind) type {
        return struct { origin: Origin, cached: ?Memo.Result(kind), ahead: ?Ahead.Found(kind) };
    }
    pub fn run(comptime kind: Memo.Kind, comptime persistent: bool, ctx: *Context, scratch: *std.heap.ArenaAllocator, index: usize) std.mem.Allocator.Error!Decision(kind) {
        const ahead = &ctx.rounds.?.ahead;
        const memo = ctx.memo;
        const table = &@field(memo, @tagName(kind));
        const temporary = ctx.replay.allocator;
        const previous: ?*const Trace = if (persistent) ctx.replay.trace else null;
        const history: ?@FieldType(Trace, @tagName(kind)) = if (previous) |trace| @field(trace, @tagName(kind)) else null;
        const visit = if (history) |rows| ctx.replay.control.visit(RecordedVisit, kind, index, rows.starts, false) else undefined;
        const selection = if (history != null) visit.input(target(Input, "history")) else undefined;
        const Body = target(Probe, "rows");
        var views: BodyRows.Views(Body) = undefined;

        const probe: Probe = if (persistent) .{
            .rows = &ahead.memo_rows.view(Body, &views),
            .summaries = &BodyRows.summaries(target(Probe, "summaries"), ctx.summaries),
            .index = index,
            .kind = @fromBackingInt(@backingInt(kind)),
            .table = &table.probe(target(Probe, "table")),
        } else undefined;

        const worker = ahead.pool.count() != 0;
        const ahead_ready = if (worker) try @import("../ahead.zig").Schedule.take(ahead.states, ahead.dirty, index) else false;
        const slot = if (ahead_ready) ahead.resultSlot(kind, index) else null;
        var reads: ReadColumns = undefined;

        if (kind != .planned) _ = scratch.reset(.retain_capacity);

        const input: Input = .{
            .memo = if (persistent) &probe else null,
            .history = if (history != null) &selection else null,
            .ahead_ready = ahead_ready,
            .ahead_reads = if (ahead_ready and kind != .planned) &reads.bind(slot.?, ctx) else null,
        };

        const result = entry.executeIn(scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => std.debug.panic("ownership visit intake failed: {s}", .{@errorName(err)}),
        };

        if (result.encoded) |encoded| try memo.encoding.capture(encoded);
        if (result.digest) |digest| @memcpy(&memo.key, digest);
        if (result.memo_row) |row| table.values.items[row].used = true;
        if (history != null) try visit.advance(temporary, result.next);
        if (!result.following) ctx.replay.trace = null;

        const cached = if (persistent) lookup: {
            if (result.trace_row) |row| {
                const recalled = history.?.entries[row];

                ctx.replay.recalled = recalled.state;

                break :lookup recalled.value;
            }

            break :lookup if (result.memo_row) |row| table.values.items[row] else null;
        } else null;

        const decision: Decision(kind) = .{
            .origin = result.origin,
            .cached = cached,
            .ahead = if (result.origin == .Ahead) slot.?.* else null,
        };

        if (kind == .planned and decision.origin == .Analyze) _ = scratch.reset(.retain_capacity);

        return decision;
    }

    const memory = zx.memory;
    const table_info = @typeInfo(Function.Table).@"enum";
    const Table = std.meta.Elem(@FieldType(Reads, "tables"));

    const ReadColumns = struct {
        kinds: memory.ListColumn,
        functions: memory.ListColumn,
        slots: memory.ListColumn,
        values: memory.ListColumn,
        tables: [table_info.field_names.len]Table,
        fn bind(self: *@This(), slot: anytype, ctx: *const Context) Reads {
            const Row = std.meta.Child(@TypeOf(slot));
            const records: []const Row = @as(*const [1]Row, @ptrCast(slot));
            self.kinds = memory.borrowListPath(Function.Table, &.{"reads"}, &.{"table"}, records);
            self.functions = memory.borrowListPath(u32, &.{"reads"}, &.{"function"}, records);
            self.slots = memory.borrowListPath(u32, &.{"reads"}, &.{"slot"}, records);
            self.values = memory.borrowListPath(Level, &.{"reads"}, &.{"value"}, records);

            inline for (table_info.field_names, table_info.field_values) |name, value| {
                self.tables[value] = @ptrCast(&@field(ctx.summaries, name));
            }

            return .{
                .tables = &self.tables,
                .kinds = @ptrCast(&self.kinds),
                .functions = @ptrCast(&self.functions),
                .slots = @ptrCast(&self.slots),
                .values = @ptrCast(&self.values),
            };
        }
    };
};

const SettlementVisit = struct {
    const updates = @import("../summaries.zig").Updates;
    const Summaries = @import("../summaries.zig");
    const rows = @import("../row_output.zig");
    const record = @import("../memo/table.zig").Record;
    const publication = @import("../memo/table.zig").Publication;
    const entry = @import("generated_uniqueness_visit_settlement");
    const Input = std.meta.Child(entry.Input);
    const Save = rows.Target(Input, "save");
    pub const Adopted = struct { changed: []const u64, stored: ?Memo.Settled };

    pub fn apply(scratch: std.mem.Allocator, summaries: *Summaries, value: *const Memo.Settled, memo: ?*Memo) std.mem.Allocator.Error!Adopted {
        var stored: record.Frame(.settled, rows.Target(Save, "memo")) = undefined;
        var host: publication.StoreHost(entry) = .{};

        if (memo) |cache| stored.open(cache);

        host.init(if (memo != null) stored.table.initial_used else 0, 0, false);

        const source = rows.ContributionRows.init(value.passed);
        const contributions = source.view(rows.Target(Input, "contributions"));
        const retention_view = source.view(rows.Target(rows.Target(Save, "retain"), "source"));

        const input: Input = .{
            .inputs = @ptrCast(&summaries.input),
            .contributions = &contributions,
            .save = if (memo != null) &.{
                .memo = &stored.target,
                .retain = &.{
                    .source = &retention_view,
                    .output = @ptrCast(value.output),
                },
            } else null,
        };

        const result = entry.executeIn(scratch, &input, &host) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => std.debug.panic("settlement adoption failed: {s}", .{@errorName(err)}),
        };

        if (memo) |cache| {
            stored.value = try rows.settlement(cache.arena.allocator(), result.retained.?);

            try stored.table.finish(host.state.*);
        }

        updates.commit(summaries.input, &.{}, result.updates);

        return .{ .changed = result.changed, .stored = if (memo != null) stored.value else null };
    }
};

pub const Analysis = struct {
    const updates = @import("../summaries.zig").Updates;
    const zx = @import("zx");
    const Bodies = @import("bodies.zig");
    const Growth = @import("../row_output.zig").Growth;
    const Slots = @import("../slots.zig");
    const Summaries = @import("../summaries.zig");
    const rows = @import("../row_output.zig");
    const record = @import("../memo/table.zig").Record;
    const publication = @import("../memo/table.zig").Publication;
    const generated = @import("generated_uniqueness_function_visit");
    const body_view = @import("generated_uniqueness_body_view");
    const Input = std.meta.Child(generated.Input);
    const Body = std.meta.Child(body_view.Input);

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
        var normalized: GrowthView = undefined;
        var renewed: GrowthView = undefined;

        normalized.init(growth.normalized);
        renewed.init(growth.renewed);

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
            .normalized = &normalized.rows,
            .renewed = &renewed.rows,
        };

        const view = body_view.executeIn(frame.scratch, &body) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            else => std.debug.panic("ownership body view failed: {s}", .{@errorName(err)}),
        };

        var stored: record.Frame(kind, rows.Target(Input, "memo")) = undefined;
        var host: publication.StoreHost(generated) = .{};
        const inline_memo = kind != .planned and frame.memo != null;

        if (inline_memo) stored.open(frame.memo.?);

        host.init(if (inline_memo) stored.table.initial_used else 0, 0, false);

        const demand_input_lengths = zx.memory.borrowSliceLengths(metadata.inputs);
        const demand_output_lengths = zx.memory.borrowSliceLengths(metadata.outputs);
        const Settlement = rows.Target(Input, "settlement");
        const Demand = rows.Target(Input, "demand");
        const Exchange = std.meta.Child(@FieldType(Demand, "exchange"));

        const input: Input = .{
            .view = zx.columns.pointer(@FieldType(Input, "view"), view),
            .facts = zx.columns.pointer(@FieldType(Input, "facts"), facts),
            .index = index,
            .types = &types,
            .deferred = deferred,
            .independent = independent,
            .memo = if (inline_memo) &stored.target else null,
            .settlement = if (kind == .settled) &.{
                .input = @ptrCast(&metadata.input),
                .input_lengths = zx.columns.pointer(@FieldType(Settlement, "input_lengths"), &input_lengths),
            } else null,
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

        const value = generated.executeIn(frame.scratch, &input, &host) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => std.debug.panic("ownership visit failed: {s}", .{@errorName(err)}),
        };

        if (kind == .planned) {
            const source_plan = Function.Plan.fromColumns(value.plan.?);
            const adopted = try AdoptPlan.adopt(frame.owner, &source_plan, frame.memo);

            return .{
                .record = adopted.record,
                .changed = if (deferred) {} else &.{},
                .reads = if (!deferred) {} else &.{},
                .row = adopted.row,
            };
        }

        const retained_reads = if (deferred) try rows.reads(frame.owner, value.reads) else {};

        errdefer if (deferred) frame.owner.free(retained_reads);

        var next_growth: ?Growth.Rows = null;

        const published: Memo.Result(kind) = switch (kind) {
            .settled => try rows.settlement(frame.owner, value),
            .demanded => demand: {
                const marks = try rows.marks(frame.owner, value.marks);

                errdefer frame.owner.free(marks);

                const updated = if (value.growth) |snapshot| try rows.growth(frame.owner, snapshot) else growth.*;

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

        if (inline_memo) {
            stored.value = published;

            try stored.table.finish(host.state.*);
        }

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
            .row = if (value.row) |row| @intCast(row) else null,
        };
    }
    const GrowthView = struct {
        const Rows = std.meta.Child(@FieldType(Body, "normalized"));
        const Stored = std.meta.Child(@typeInfo(@FieldType(Rows, "stored")).optional.child);

        columns: Growth.Columns,
        stored: Stored,
        rows: Rows,
        fn init(self: *GrowthView, entries: anytype) void {
            self.rows = .{ .count = entries.len, .stored = null, .items = &.{} };

            if (entries.len == 0) return;

            self.columns = .borrow(entries);

            self.stored = .{
                .keys = @ptrCast(&self.columns.keys),
                .wants = @ptrCast(&self.columns.wants),
                .bytes = std.mem.sliceAsBytes(entries),
                .wide = self.columns.wide,
            };

            self.rows.stored = &self.stored;
        }
    };
    pub const Compute = struct {
        const available = @import("genz_options").generated_analysis;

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
                reads: if (deferred) []const Function.Read else void = if (deferred) &.{} else {},
                row: ?u32 = null,
            };
        }

        pub fn run(comptime kind: Memo.Kind, comptime deferred: bool, in: Request) std.mem.Allocator.Error!Output(kind, deferred) {
            if (available) return Analysis.run(kind, deferred, in);

            var function = try in.bodies.analyze(in.scratch, in.lasting, in.slots, in.summaries, in.body, in.growth, deferred);
            function.deferred = deferred;

            return switch (kind) {
                .settled => settled: {
                    const count = if (in.body < in.summaries.output.len) in.summaries.output[in.body].len else 0;
                    const result = try function.settle(in.owner, count);

                    break :settled .{
                        .record = .{ .passed = result.passed, .output = result.output },
                        .changed = if (deferred) {} else result.changed,
                        .reads = if (deferred) result.reads else {},
                    };
                },
                .demanded => demanded: {
                    const result = try function.demand(in.owner);
                    const growth = try in.growth.?.capture(in.owner);

                    break :demanded .{
                        .record = .{
                            .marks = result.marks,
                            .normalized = growth.normalized,
                            .renewed = growth.renewed,
                            .grew = function.grew,
                        },
                        .changed = if (deferred) {} else result.changed,
                        .reads = if (deferred) result.reads else {},
                    };
                },
                .planned => .{ .record = Memo.Planned.fromPlan(try function.plan(in.owner)) },
            };
        }
    };
};
