const std = @import("std");
const zx = @import("zx");
const Function = @import("function.zig");
const Summaries = @import("summaries.zig");
const Level = @import("summaries.zig").Level;
const Self = @This();
const Table = @import("memo/table.zig").Table;

pub const GrowthRows = struct {
    normalized: GrowthColumns(u32) = .{},
    renewed: GrowthColumns(u64) = .{},
};

fn GrowthColumns(comptime Key: type) type {
    return struct {
        keys: []const Key = &.{},
        wants: []const u8 = &.{},
        pub fn sameStorage(self: @This(), previous: @This()) bool {
            return self.keys.ptr == previous.keys.ptr and self.wants.ptr == previous.wants.ptr and self.keys.len == previous.keys.len;
        }
    };
}

/// Results of body analyses by the exact state they read: the body's identity, its own input summary, the output
/// summaries of its callees, and its growth copies. An analysis is a pure function of that state, so a body met again
/// in the same state replays what it passed on instead of being analyzed again; the replay meets the same
/// contributions in the same order, which keeps the worklist order and the result unchanged. Records persist across
/// builds by `save` and `load`, so an edit only analyzes the bodies whose state it changes.
pub const Settled = struct { passed: @import("program/visits.zig").Analysis.Passed, output: []const Level, used: bool = true };
/// A demand pass also reads the demands on its callees' inputs and its own output, and leaves its growth copies.
pub const Demanded = struct { marks: Function.MarkColumns, normalized: @FieldType(GrowthRows, "normalized"), renewed: @FieldType(GrowthRows, "renewed"), grew: bool, used: bool = true };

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
    const Input = zx.facade.DerefOne(zx.facade.Operation(@import("generated_execution_genz_facade"), "BasisWorkflow", "basis_workflow").Input);
    const View = zx.facade.DerefOptionalField(Input, "memo");
    const Row = zx.facade.DerefOne(std.meta.Elem(@FieldType(View, "rows")));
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
    return .{ .arena = .init(backing), .persistent = persistent, .record_trace = persistent };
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
    const usage = @import("generated_genz_exports").uniqueness_memo_unused;
    const UsageElem = std.meta.Elem(@typeInfo(@TypeOf(usage)).@"fn".param_types[1].?);
    const TableUsage = zx.facade.DerefOne(UsageElem);
    var columns: [maps.len]zx.memory.ReadColumn = undefined;
    var tables: [maps.len]TableUsage = undefined;
    var input: [maps.len]UsageElem = undefined;

    inline for (maps, &columns, &tables, &input) |map, *column, *table, *parameter| {
        column.* = zx.memory.borrowReadColumn(bool, "used", map.values.items);
        table.* = .{ .count = map.values.items.len, .used = zx.columns.pointer(@FieldType(TableUsage, "used"), @as(*const zx.memory.ReadColumn, column)) };
        parameter.* = zx.facade.ref(UsageElem, table);
    }

    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    return usage(scratch.allocator(), &input) catch unreachable;
}

pub const Measured = struct { total_bytes: u64, settled_count: u64, demanded_count: u64, planned_count: u64, flowed_count: u64 };

pub fn measure(self: *const Self) std.mem.Allocator.Error!Measured {
    var scratch = std.heap.ArenaAllocator.init(self.arena.child_allocator);

    defer scratch.deinit();

    return self.serialize(scratch.allocator(), Measured, null);
}

pub fn writePayload(self: *const Self, writer: *std.Io.Writer, measured: Measured) (std.mem.Allocator.Error || std.Io.Writer.Error)!void {
    var scratch = zx.Arena.init(std.heap.page_allocator);

    defer scratch.deinit();

    try writer.writeAll("zxc.uniqueness.memo.v26");

    inline for (Disk.tables, 0..) |name, section| {
        try writer.writeInt(u32, @intCast(@field(measured, name ++ "_count")), .little);

        var row: u64 = 0;

        while (row < @field(self, name).keys.items.len) : (row += 256) {
            const encoded = try self.serialize(scratch.allocator(), []const u8, .{ .section = section, .start = row, .end = row + 256 });

            if (encoded.len != 0) try writer.writeAll(encoded);

            scratch.reset(512 << 10);
        }
    }
}

/// The records this run used or added, for `load` in a later run.
pub fn save(self: *const Self, allocator: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
    var scratch = std.heap.ArenaAllocator.init(self.arena.child_allocator);

    defer scratch.deinit();

    return allocator.dupe(u8, try self.serialize(scratch.allocator(), []const u8, null));
}

fn serialize(self: *const Self, allocator: std.mem.Allocator, comptime Output: type, chunk: ?Disk.Chunk) std.mem.Allocator.Error!Output {
    const Writer = Trace.OrderedRows.Writer;
    var settled: Writer("settled", Disk.Write) = undefined;
    var demanded: Writer("demanded", Disk.Write) = undefined;
    var planned: Writer("planned", Disk.Write) = undefined;
    var flowed: Writer("flowed", Disk.Write) = undefined;
    const settled_v = settled.bind(&self.settled);
    const demanded_v = demanded.bind(&self.demanded);
    const planned_v = planned.bind(&self.planned);
    const flowed_v = flowed.bind(&self.flowed);

    const request: Disk.Write = .{
        .chunk = if (chunk) |*part| zx.facade.ref(@FieldType(Disk.Write, "chunk"), part) else null,
        .settled = zx.facade.ref(@FieldType(Disk.Write, "settled"), &settled_v),
        .demanded = zx.facade.ref(@FieldType(Disk.Write, "demanded"), &demanded_v),
        .planned = zx.facade.ref(@FieldType(Disk.Write, "planned"), &planned_v),
        .flowed = zx.facade.ref(@FieldType(Disk.Write, "flowed"), &flowed_v),
    };

    const operation = if (Output == Measured) Disk.measure else Disk.write;

    const result = zx.columns.invoke(operation, allocator, &request) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        else => std.debug.panic("memo disk write failed: {s}", .{@errorName(err)}),
    };

    return zx.columns.view(Output, result);
}

/// Takes the records of an earlier `save`; malformed data leaves the memo as it was.
pub fn load(self: *Self, bytes: []const u8) std.mem.Allocator.Error!void {
    const ReadInput = zx.facade.DerefOne(Disk.read.Input);
    const settled_p = self.settled.probe(Disk.Index);
    const demanded_p = self.demanded.probe(Disk.Index);
    const planned_p = self.planned.probe(Disk.Index);
    const flowed_p = self.flowed.probe(Disk.Index);

    const loaded = (Disk.read.executeCanonical(self.arena.allocator(), .{
        .source = bytes,
        .settled = zx.facade.ref(@FieldType(ReadInput, "settled"), &settled_p),
        .demanded = zx.facade.ref(@FieldType(ReadInput, "demanded"), &demanded_p),
        .planned = zx.facade.ref(@FieldType(ReadInput, "planned"), &planned_p),
        .flowed = zx.facade.ref(@FieldType(ReadInput, "flowed"), &flowed_p),
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.IndexOutOfBounds, error.IntegerOverflow, error.Overflow, error.TableFull => return,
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
    const write = @import("generated_genz_exports").uniqueness_memo_write;
    const measure = @import("generated_genz_exports").uniqueness_memo_measure;
    const Write = zx.facade.DerefOne(@typeInfo(@TypeOf(write)).@"fn".param_types[1].?);
    const Chunk = zx.facade.DerefOptionalField(Write, "chunk");
    const Index = zx.facade.DerefField(read.Input, "settled");
    const tables = .{ "settled", "demanded", "planned", "flowed" };
};

test "streamed memo matches save across sparse chunks" {
    var memo = init(std.testing.allocator, true);

    defer memo.deinit();

    for (0..513) |i| {
        try memo.planned.keys.append(std.testing.allocator, @bitCast(@as(u256, i)));
        try memo.planned.values.append(std.testing.allocator, .{ .flags = &.{}, .renewals = .{}, .transfers = &.{0x123456789abcdef0}, .used = i % 512 == 0 });
    }

    const saved = try memo.save(memo.arena.allocator());
    const measured = try memo.measure();
    var out = std.Io.Writer.fixed(try memo.arena.allocator().alloc(u8, @intCast(measured.total_bytes)));

    try memo.writePayload(&out, measured);
    try std.testing.expectEqual(measured.total_bytes, saved.len);
    try std.testing.expectEqualSlices(u8, saved, out.buffered());
}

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
            .normalized_keys = zx.columns.pointer(@FieldType(View, "normalized_keys"), &self.normalized_keys),
            .normalized_wants = zx.columns.pointer(@FieldType(View, "normalized_wants"), &self.normalized_wants),
            .renewed_keys = zx.columns.pointer(@FieldType(View, "renewed_keys"), &self.renewed_keys),
            .renewed_wants = zx.columns.pointer(@FieldType(View, "renewed_wants"), &self.renewed_wants),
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
