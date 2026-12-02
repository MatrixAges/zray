const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Function = @import("function.zig");
const Level = @import("summaries.zig").Level;
const Growth = @import("row_output.zig").Growth;
const Summaries = @import("summaries.zig");
const Hash = @import("zx").Sha256;
const Self = @This();
const generated_encoding = @import("genz_options").generated_analysis;
const Table = @import("memo/table.zig").Table;
/// Results of body analyses by the exact state they read: the body's identity, its own input summary, the output
/// summaries of its callees, and its growth copies. An analysis is a pure function of that state, so a body met again
/// in the same state replays what it passed on instead of being analyzed again; the replay meets the same
/// contributions in the same order, which keeps the worklist order and the result unchanged. Records persist across
/// builds by `save` and `load`, so an edit only analyzes the bodies whose state it changes.
pub const Settled = struct { passed: if (generated_encoding) @import("program/visits.zig").Analysis.Passed else []const Function.Contribution, output: []const Level, used: bool = true };
/// A demand pass also reads the demands on its callees' inputs and its own output, and leaves its growth copies.
pub const Demanded = struct { marks: if (generated_encoding) Function.MarkColumns else []const Function.Mark, normalized: @FieldType(Growth.Rows, "normalized"), renewed: @FieldType(Growth.Rows, "renewed"), grew: bool, used: bool = true };
pub const Normalized = Growth.Normalized;
pub const Renewed = Growth.Renewed;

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
pub const Flowed = if (generated_encoding) FlowStorage.Row else struct { held: []const bool, text_held: []const bool, written: []const bool, used: bool = true };

const FlowStorage = struct {
    const Input = std.meta.Child(@import("generated_uniqueness_flow_solve").Input);
    const View = std.meta.Child(std.meta.Child(@FieldType(Input, "memo")));
    const Row = std.meta.Child(std.meta.Elem(@FieldType(View, "rows")));
};

/// What one body reads beyond the facts other bodies hand it.
pub const State = struct {
    identity: [32]u8,
    index: usize,
    input: []const Level,
    callees: []const u32,
    growth: *const Growth.Store,
};

pub const Digest = [32]u8;
const Trace = @import("trace.zig");

arena: std.heap.ArenaAllocator,
settled: Table(Settled) = .empty,
demanded: Table(Demanded) = .empty,
planned: Table(Planned) = .empty,
flowed: Table(Flowed) = .empty,
key: Digest = undefined,
order: if (generated_encoding) void else std.ArrayList(Record) = if (generated_encoding) {} else .empty,
/// The bytes the next key digests, gathered so they are hashed in one call.
encoded: std.ArrayList(u8) = .empty,
/// Whether bodies carry content identities, as records that outlive this program need.
persistent: bool,
/// A later analysis in this process can replay the exact visit sequence. Disk records alone need no trace.
record_trace: bool,
/// Whether this run added records; `stale` reports whether it also left loaded ones unused.
changed: bool = false,
/// The visits of the last analysis, which the next analysis of the same program follows; it is not saved.
trace: if (generated_encoding) ?Trace else void = if (generated_encoding) null else {},
pub fn init(backing: std.mem.Allocator, persistent: bool) Self {
    _ = backing;

    return .{ .arena = .init(std.heap.page_allocator), .persistent = persistent, .record_trace = persistent };
}

pub fn deinit(self: *Self) void {
    if (generated_encoding) {
        if (self.trace) |*trace| trace.deinit();

        const owner = self.arena.child_allocator;

        inline for (.{ &self.settled, &self.demanded, &self.planned, &self.flowed }) |table| table.deinit(owner);
    }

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

pub fn getSettled(self: *Self, summaries: *const Summaries, state: State) std.mem.Allocator.Error!?Settled {
    return self.lookup(.settled, summaries, state);
}

fn lookup(self: *Self, comptime kind: Kind, summaries: *const Summaries, state: State) std.mem.Allocator.Error!?Result(kind) {
    try self.encodeSeed(kind, summaries, state);

    Hash.hash(self.encoded.items, &self.key, .{});

    return use(Result(kind), &@field(self, @tagName(kind)), self.key);
}

pub fn putOwnedSettled(self: *Self, key: Digest, passed: []const Function.Contribution, output: []const Level) std.mem.Allocator.Error!Settled {
    const value = Settled{ .passed = passed, .output = output };

    try self.store(&self.settled, key, value);

    return value;
}

pub fn getDemanded(self: *Self, summaries: *const Summaries, state: State) std.mem.Allocator.Error!?Demanded {
    return self.lookup(.demanded, summaries, state);
}

pub fn putOwnedDemanded(self: *Self, key: Digest, marks: []const Function.Mark, records: *const Growth.Store, grew: bool) std.mem.Allocator.Error!Demanded {
    const allocator = self.arena.allocator();
    const growth = try records.capture(allocator);

    const value = Demanded{
        .marks = marks,
        .normalized = growth.normalized,
        .renewed = growth.renewed,
        .grew = grew,
    };

    try self.store(&self.demanded, key, value);

    return value;
}

pub fn getPlanned(self: *Self, summaries: *const Summaries, state: State) std.mem.Allocator.Error!?Planned {
    return self.lookup(.planned, summaries, state);
}

/// Records a plan whose slices already belong to this memo's arena.
pub fn putOwnedPlan(self: *Self, key: Digest, plan: Function.Plan) std.mem.Allocator.Error!Planned {
    const value = Planned.fromPlan(plan);

    try self.store(&self.planned, key, value);

    return value;
}

fn store(self: *Self, table: anytype, key: Digest, value: anytype) std.mem.Allocator.Error!void {
    try table.put(self.arena.allocator(), key, value);

    self.changed = true;
}

fn use(comptime Value: type, map: *Table(Value), key: Digest) ?Value {
    const entry = map.getPtr(key) orelse return null;

    entry.used = true;

    return entry.*;
}

fn encodeSeed(self: *Self, comptime kind: Kind, summaries: *const Summaries, state: State) std.mem.Allocator.Error!void {
    self.encoded.clearRetainingCapacity();

    try self.encoded.appendSlice(self.arena.allocator(), &state.identity);
    try self.int(u32, @intCast(state.index));
    try self.levels(state.input);
    // The identity covers which functions the body calls and their signatures, so only their summaries follow.
    for (state.callees) |callee| try self.levels(summaries.output[callee]);
    try self.entries(ir.ExprId, &state.growth.normalized);
    try self.entries(u64, &state.growth.renewed);

    if (kind == .demanded) {
        for (state.callees) |callee| try self.levels(summaries.inputs[callee]);
        try self.levels(if (state.index < summaries.outputs.len) summaries.outputs[state.index] else &.{});
    }

    try self.encoded.appendSlice(self.arena.allocator(), @tagName(kind));
}

const Record = struct { key: u64, level: Level };

fn collect(comptime Key: type, map: *const std.AutoHashMap(Key, Level), rows: []Record) void {
    var values = map.iterator();

    for (rows) |*row| {
        const entry = values.next().?;

        row.* = .{ .key = entryKey(Key, entry.key_ptr.*), .level = entry.value_ptr.* };
    }
}

/// Map entries in key order, so equal contents encode equally whatever order they were added in.
fn entries(self: *Self, comptime Key: type, map: *const std.AutoHashMap(Key, Level)) std.mem.Allocator.Error!void {
    try self.order.resize(self.arena.allocator(), map.count());

    collect(Key, map, self.order.items);

    std.mem.sortUnstable(Record, self.order.items, {}, struct {
        fn less(_: void, left: Record, right: Record) bool {
            return left.key < right.key;
        }
    }.less);

    try self.int(u32, @intCast(self.order.items.len));

    for (self.order.items) |record| {
        try self.int(if (Key == u64) u64 else u32, @intCast(record.key));

        const byte: u8 = @as(u3, @bitCast(record.level));

        try self.encoded.append(self.arena.allocator(), byte);
    }
}

fn entryKey(comptime Key: type, key: Key) u64 {
    return if (Key == u64) key else @backingInt(key);
}

/// Two three-bit levels per byte; the count makes the final padding unambiguous.
fn levels(self: *Self, values: []const Level) std.mem.Allocator.Error!void {
    try self.int(u32, @intCast(values.len));

    const bytes = try self.encoded.addManyAsSlice(self.arena.allocator(), (values.len + 1) / 2);

    @memset(bytes, 0);

    for (values, 0..) |value, index| bytes[index / 2] |= @as(u8, @as(u3, @bitCast(value))) << @intCast(index % 2 * 4);
}

fn int(self: *Self, comptime T: type, value: T) std.mem.Allocator.Error!void {
    var bytes: [@sizeOf(T)]u8 = undefined;

    std.mem.writeInt(T, &bytes, value, .little);

    try self.encoded.appendSlice(self.arena.allocator(), &bytes);
}

const magic = "zxc.uniqueness.memo.v18";

/// Whether `save` would differ from what was loaded.
pub fn stale(self: *const Self) bool {
    if (self.changed) return true;

    const maps = .{ &self.settled, &self.demanded, &self.planned, &self.flowed };

    if (generated_encoding) {
        const usage = @import("generated_uniqueness_memo_unused");
        const TableUsage = std.meta.Child(std.meta.Elem(usage.Input));
        var columns: [maps.len]zx.memory.ReadColumn = undefined;
        var tables: [maps.len]TableUsage = undefined;
        var input: [maps.len]*const TableUsage = undefined;

        inline for (maps, &columns, &tables, &input) |map, *column, *table, *parameter| {
            column.* = zx.memory.borrowReadColumn(bool, "used", map.values.items);
            table.* = .{ .count = map.values.items.len, .used = @ptrCast(column) };
            parameter.* = table;
        }

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        return usage.executeIn(scratch.allocator(), &input) catch unreachable;
    }

    inline for (maps) |map| {
        var values = map.iterator();

        while (values.next()) |entry| if (!entry.value_ptr.used) return true;
    }

    return false;
}

/// The records this run used or added, for `load` in a later run.
pub fn save(self: *const Self, allocator: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
    if (generated_encoding) {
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

    var out: std.Io.Writer.Allocating = .init(allocator);

    errdefer out.deinit();

    const writer = &out.writer;

    writer.writeAll(magic) catch return error.OutOfMemory;

    try writeMap(Settled, writer, &self.settled);
    try writeMap(Demanded, writer, &self.demanded);
    try writeMap(Planned, writer, &self.planned);
    try writeMap(Flowed, writer, &self.flowed);

    return out.toOwnedSlice();
}

/// Takes the records of an earlier `save`; malformed data leaves the memo as it was.
pub fn load(self: *Self, bytes: []const u8) std.mem.Allocator.Error!void {
    if (generated_encoding) {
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

        return;
    }

    var reader: std.Io.Reader = .fixed(bytes);

    self.loadSeed(&reader) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            self.settled.clearRetainingCapacity();
            self.demanded.clearRetainingCapacity();
            self.planned.clearRetainingCapacity();
            self.flowed.clearRetainingCapacity();
        },
    };
}

const Disk = struct {
    const read = @import("generated_uniqueness_memo_disk_inspect");
    const write = @import("generated_uniqueness_memo_write");
    const Write = std.meta.Child(write.Input);
    const Index = std.meta.Child(@FieldType(std.meta.Child(read.Input), "settled"));
    const tables = .{ "settled", "demanded", "planned", "flowed" };
};

fn loadSeed(self: *Self, reader: *std.Io.Reader) !void {
    const header = try reader.take(magic.len);

    if (!std.mem.eql(u8, header, magic)) return error.InvalidMemo;

    inline for (.{ "settled", "demanded", "planned", "flowed" }, .{ Settled, Demanded, Planned, Flowed }) |field, Value| {
        const count = try reader.takeInt(u32, .little);

        try self.readMap(Value, reader, &@field(self, field), count);
    }

    if (reader.seek != reader.end) return error.InvalidMemo;
}

fn writeMap(comptime Value: type, writer: *std.Io.Writer, map: *const std.AutoHashMapUnmanaged(Digest, Value)) std.mem.Allocator.Error!void {
    var count: u32 = 0;
    var values = map.iterator();

    while (values.next()) |entry| count += @intFromBool(entry.value_ptr.used);

    writeValue(writer, count) catch return error.OutOfMemory;

    values = map.iterator();

    while (values.next()) |entry| {
        if (!entry.value_ptr.used) continue;

        writer.writeAll(entry.key_ptr) catch return error.OutOfMemory;
        writeValue(writer, entry.value_ptr.*) catch return error.OutOfMemory;
    }
}

fn readMap(self: *Self, comptime Value: type, reader: *std.Io.Reader, map: *std.AutoHashMapUnmanaged(Digest, Value), count: u32) !void {
    const allocator = self.arena.allocator();

    try map.ensureUnusedCapacity(allocator, count);

    for (0..count) |_| {
        const key = (try reader.takeArray(32)).*;
        var value = try readValue(Value, allocator, reader);

        value.used = false;

        map.putAssumeCapacity(key, value);
    }
}

fn writeValue(writer: *std.Io.Writer, value: anytype) std.Io.Writer.Error!void {
    const T = @TypeOf(value);

    switch (@typeInfo(T)) {
        .@"struct" => |info| {
            if (info.layout == .@"packed") return writeValue(writer, @as(info.backing_integer.?, @bitCast(value)));

            inline for (info.field_names) |field| try writeValue(writer, @field(value, field));
        },
        .pointer => {
            try writer.writeInt(u32, @intCast(value.len), .little);
            for (value) |item| try writeValue(writer, item);
        },
        .bool => try writer.writeByte(@intFromBool(value)),
        .int => |info| try writer.writeInt(Whole(info), value, .little),
        .@"enum" => try writeValue(writer, @backingInt(value)),
        else => @compileError("unsupported memo field"),
    }
}

/// The backing integer of a packed struct stored as one byte.
fn Byte(comptime T: type) ?type {
    const info = switch (@typeInfo(T)) {
        .@"struct" => |value| value,
        else => return null,
    };

    if (info.layout != .@"packed") return null;

    const backing = info.backing_integer.?;

    return if (@typeInfo(backing).int.bits <= 8 and @typeInfo(backing).int.signedness == .unsigned) backing else null;
}

/// The whole-byte integer a narrower one is stored as.
fn Whole(comptime info: std.builtin.Type.Int) type {
    return @Int(info.signedness, (info.bits + 7) / 8 * 8);
}

fn readValue(comptime T: type, allocator: std.mem.Allocator, reader: *std.Io.Reader) !T {
    switch (@typeInfo(T)) {
        .@"struct" => |info| {
            if (info.layout == .@"packed") return @bitCast(try readValue(info.backing_integer.?, allocator, reader));

            var result: T = undefined;

            inline for (info.field_names) |field| @field(result, field) = try readValue(@FieldType(T, field), allocator, reader);

            return result;
        },
        .pointer => |info| {
            const count = try reader.takeInt(u32, .little);
            const values = try allocator.alloc(info.child, count);

            // Level and flag lists make up most of a memo; their elements are single bytes, read in one take.
            if (comptime Byte(info.child)) |Backing| {
                for (values, try reader.take(values.len)) |*item, byte| item.* = @bitCast(std.math.cast(Backing, byte) orelse return error.InvalidMemo);

                return values;
            }

            for (values) |*item| item.* = try readValue(info.child, allocator, reader);

            return values;
        },
        .bool => {
            const byte = try reader.takeByte();

            return switch (byte) {
                0 => false,
                1 => true,
                else => error.InvalidMemo,
            };
        },
        .int => |info| {
            const value = try reader.takeInt(Whole(info), .little);

            return std.math.cast(T, value) orelse error.InvalidMemo;
        },
        .@"enum" => return @fromBackingInt(try readValue(@typeInfo(T).@"enum".tag_type, allocator, reader)),
        else => @compileError("unsupported memo field"),
    }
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
