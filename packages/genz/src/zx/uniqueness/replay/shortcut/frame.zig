const std = @import("std");
const Analysis = @import("../../root.zig");
const Context = @import("../../root.zig").Context;
const compute = @import("../../program/visit/analysis.zig").Compute;
const Memo = @import("../../memo.zig");
const Growth = @import("../../row_output.zig").Growth;
const Error = std.mem.Allocator.Error;
const Phase = @import("../../program/driver.zig").ReplayPhase;
const Self = @This();
const Cursor = struct { body: usize, visit: usize, phase: Phase };
const Replacement = struct { visit: u32, value: Memo.Planned };

scratch: std.heap.ArenaAllocator,
staged: std.heap.ArenaAllocator,
replacements: std.ArrayList(Replacement) = .empty,
body: usize = 0,
visit: usize = 0,
growth: Growth.Rows = undefined,
pub fn init(allocator: std.mem.Allocator) Self {
    return .{ .scratch = .init(allocator), .staged = .init(allocator) };
}

pub fn close(self: *Self) void {
    self.staged.deinit();
    self.scratch.deinit();
}

pub fn advance(self: *Self, ctx: *Context, phase: Phase, recovered: ?u32) Error!Phase {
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

pub fn recover(self: *Self, ctx: *Context, phase: Phase) Error!u32 {
    return switch (phase) {
        .Settled => prepare(.settled, ctx, self.body, &self.growth, self.scratch.allocator()),
        .Demanded => prepare(.demanded, ctx, self.body, &self.growth, self.scratch.allocator()),
        .Planned => prepare(.planned, ctx, self.body, &self.growth, self.scratch.allocator()),
        else => unreachable,
    };
}

pub fn publish(self: *Self, ctx: *Context) Error!Analysis.Result {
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
    const Trace = @import("../../trace.zig");
    const Function = @import("../../function.zig");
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
    const updates = @import("../../summaries.zig").Updates;
    const zx = @import("zx");
    const Trace = @import("../../trace.zig");
    const scanning = @import("generated_uniqueness_shortcut_scan");
    const Input = std.meta.Child(scanning.Input);
    const Tables = std.meta.Child(@FieldType(Input, "tables"));
    const Settlement = std.meta.Child(@FieldType(Tables, "settled"));
    const Demand = std.meta.Child(@FieldType(Tables, "demanded"));
    const DemandBinding = Views.Demanded.Binding(std.meta.Child(@FieldType(Demand, "trace")));
    const Index = std.meta.Child(@FieldType(Settlement, "index"));
    const Probe = std.meta.Child(@FieldType(Index, "table"));
    const Views = @import("../../trace.zig").OrderedRows;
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
        const Level = @import("../../level.zig").Level;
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
