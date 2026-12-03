const std = @import("std");
const zx = @import("zx");
const Function = @import("function.zig");
const Summaries = @import("summaries.zig");
const Level = @import("summaries.zig").Level;
const Growth = @import("row_output.zig").Growth;
const Self = @This();
const Table = @import("memo/table.zig").Table;
/// Results of body analyses by the exact state they read: the body's identity, its own input summary, the output
/// summaries of its callees, and its growth copies. An analysis is a pure function of that state, so a body met again
/// in the same state replays what it passed on instead of being analyzed again; the replay meets the same
/// contributions in the same order, which keeps the worklist order and the result unchanged. Records persist across
/// builds by `save` and `load`, so an edit only analyzes the bodies whose state it changes.
pub const Settled = struct { passed: @import("program/visits.zig").Analysis.Passed, output: []const Level, used: bool = true };
/// A demand pass also reads the demands on its callees' inputs and its own output, and leaves its growth copies.
pub const Demanded = struct { marks: Function.MarkColumns, normalized: @FieldType(Growth.Rows, "normalized"), renewed: @FieldType(Growth.Rows, "renewed"), grew: bool, used: bool = true };

/// The plan of a body once every fact settled.
pub const Planned = struct {
    flags: []const Function.Flags,
    renewals: Function.Renewals,
    transfers: []const u64 = &.{},
    slot_first: []const u32 = &.{},
    used: bool = true,
    pub fn fromPlan(value: Function.Plan) Planned {
        return .{ .flags = value.flags, .renewals = value.renewals, .transfers = value.transfers, .slot_first = value.slot_first };
    }
    pub fn plan(self: Planned) Function.Plan {
        return .{ .flags = self.flags, .renewals = self.renewals, .transfers = self.transfers, .slot_first = self.slot_first };
    }
};

/// Which input slots a body's output holds and its updates write, by the body and its callees' own.
pub const Flowed = FlowStorage.Row;

const FlowStorage = struct {
    const Input = std.meta.Child(zx.facade.Operation(@import("generated_execution_genz_facade"), "UniquenessFlowSolve", "uniqueness_flow_solve").Input);
    const View = std.meta.Child(std.meta.Child(@FieldType(Input, "memo")));
    const Row = std.meta.Child(std.meta.Elem(@FieldType(View, "rows")));
};

pub const Digest = [32]u8;

const Trace = @import("trace.zig");

arena: std.heap.ArenaAllocator,
settled: Table(Settled) = .empty,
demanded: Table(Demanded) = .empty,
planned: Table(Planned) = .empty,
flowed: Table(Flowed) = .empty,
key: Digest = undefined,
/// Whether bodies carry content identities, as records that outlive this program need.
persistent: bool,
/// A later analysis in this process can replay the exact visit sequence. Disk records alone need no trace.
record_trace: bool,
/// Whether this run added records; `stale` reports whether it also left loaded ones unused.
changed: bool = false,
/// The visits of the last analysis, which the next analysis of the same program follows; it is not saved.
trace: ?Trace = null,
pub fn init(backing: std.mem.Allocator, persistent: bool) Self {
    _ = backing;

    return .{ .arena = .init(std.heap.page_allocator), .persistent = persistent, .record_trace = persistent };
}

pub fn deinit(self: *Self) void {
    if (self.trace) |*trace| trace.deinit();

    const owner = self.arena.child_allocator;

    inline for (.{ &self.settled, &self.demanded, &self.planned, &self.flowed }) |table| table.deinit(owner);
    self.arena.deinit();

    self.* = undefined;
}

pub const Kind = enum { settled, demanded, planned };

pub fn Result(comptime kind: Kind) type {
    return switch (kind) {
        .settled => Settled,
        .demanded => Demanded,
        .planned => Planned,
    };
}

/// Whether `save` would differ from what was loaded.
pub fn stale(self: *const Self) bool {
    if (self.changed) return true;

    const maps = .{ &self.settled, &self.demanded, &self.planned, &self.flowed };
    const usage = zx.facade.Operation(@import("generated_genz_analysis_facade"), "UniquenessMemoUnused", "uniqueness_memo_unused");
    const TableUsage = std.meta.Child(std.meta.Elem(usage.Input));
    var columns: [maps.len]zx.memory.ReadColumn = undefined;
    var tables: [maps.len]TableUsage = undefined;
    var input: [maps.len]*const TableUsage = undefined;

    inline for (maps, &columns, &tables, &input) |map, *column, *table, *parameter| {
        column.* = zx.memory.borrowReadColumn(bool, "used", map.values.items);
        table.* = .{ .count = map.values.items.len, .used = @ptrCast(column) };
        parameter.* = table;
    }

    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    return usage.executeIn(scratch.allocator(), &input) catch unreachable;
}

/// The records this run used or added, for `load` in a later run.
pub fn save(self: *const Self, allocator: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
    const Writer = Trace.OrderedRows.Writer;
    var settled: Writer("settled", Disk.Write) = undefined;
    var demanded: Writer("demanded", Disk.Write) = undefined;
    var planned: Writer("planned", Disk.Write) = undefined;
    var flowed: Writer("flowed", Disk.Write) = undefined;

    const request: Disk.Write = .{
        .settled = &settled.bind(&self.settled),
        .demanded = &demanded.bind(&self.demanded),
        .planned = &planned.bind(&self.planned),
        .flowed = &flowed.bind(&self.flowed),
    };

    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer scratch.deinit();

    const encoded = Disk.write.executeIn(scratch.allocator(), &request) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => std.debug.panic("memo disk write failed: {s}", .{@errorName(err)}),
    };

    return allocator.dupe(u8, encoded);
}

/// Takes the records of an earlier `save`; malformed data leaves the memo as it was.
pub fn load(self: *Self, bytes: []const u8) std.mem.Allocator.Error!void {
    const loaded = (Disk.read.executeIn(self.arena.allocator(), &.{
        .source = bytes,
        .settled = &self.settled.probe(Disk.Index),
        .demanded = &self.demanded.probe(Disk.Index),
        .planned = &self.planned.probe(Disk.Index),
        .flowed = &self.flowed.probe(Disk.Index),
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.IndexOutOfBounds, error.IntegerOverflow, error.Overflow => return,
        else => std.debug.panic("memo disk read failed: {s}", .{@errorName(err)}),
    }) orelse return;

    inline for (Disk.tables) |name| {
        if (@field(loaded, name ++ "_reserve")) |reserve|
            try @field(self, name).installCapacity(self.arena.child_allocator, reserve.limit, reserve.buckets);
    }

    inline for (Disk.tables) |name| @field(self, name).restore(@field(loaded, name));
}

const Disk = struct {
    const read = zx.facade.OperationWith(@import("generated_genz_analysis_facade"), "UniquenessMemoDiskInspect", "uniqueness_memo_disk_inspect", .{ .wrap_out = true });
    const write = zx.facade.Operation(@import("generated_genz_analysis_facade"), "UniquenessMemoWrite", "uniqueness_memo_write");
    const Write = std.meta.Child(write.Input);
    const Index = std.meta.Child(@FieldType(std.meta.Child(read.Input), "settled"));
    const tables = .{ "settled", "demanded", "planned", "flowed" };
};

pub const BodyRows = struct {
    const Bodies = @import("program/bodies.zig");
    const no_identity: Digest = @splat(0);
    identities: []const u8,
    callees: []const []const u32,
    normalized_keys: zx.memory.ListColumn,
    normalized_wants: zx.memory.ListColumn,
    renewed_keys: zx.memory.ListColumn,
    renewed_wants: zx.memory.ListColumn,
    pub fn init(self: *BodyRows, bodies: *const Bodies) void {
        const units = bodies.units;
        self.identities = std.mem.sliceAsBytes(bodies.identities);
        self.callees = bodies.callees;
        self.normalized_keys = zx.memory.borrowSliceColumn(&.{ "growth", "normalized", "keys" }, units);
        self.normalized_wants = zx.memory.borrowSliceColumn(&.{ "growth", "normalized", "wants" }, units);
        self.renewed_keys = zx.memory.borrowSliceColumn(&.{ "growth", "renewed", "keys" }, units);
        self.renewed_wants = zx.memory.borrowSliceColumn(&.{ "growth", "renewed", "wants" }, units);
    }
    pub fn view(self: *const BodyRows, comptime View: type) View {
        return .{
            .identities = self.identities,
            .callees = self.callees,
            .empty_identity = &no_identity,
            .normalized_keys = @ptrCast(&self.normalized_keys),
            .normalized_wants = @ptrCast(&self.normalized_wants),
            .renewed_keys = @ptrCast(&self.renewed_keys),
            .renewed_wants = @ptrCast(&self.renewed_wants),
        };
    }

    pub fn summaries(comptime View: type, source: *const Summaries) View {
        return zx.columns.borrow(View, &.{
            .inputs = @as([]const []const u8, @ptrCast(source.input)),
            .called_outputs = @as([]const []const u8, @ptrCast(source.output)),
            .output_wants = @as([]const []const u8, @ptrCast(source.outputs)),
            .called_input_wants = @as([]const []const u8, @ptrCast(source.inputs)),
        });
    }
};
