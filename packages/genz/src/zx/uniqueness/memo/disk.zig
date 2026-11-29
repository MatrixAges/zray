const std = @import("std");
const Memo = @import("../memo.zig");
const Function = @import("../function.zig");
const Growth = @import("../row_output.zig").Growth;
const Level = @import("../summaries.zig").Level;
const Error = std.mem.Allocator.Error;
const zx = @import("zx");
const columns = zx.columns;
const memory = zx.memory;
const disk_layout = @import("generated_uniqueness_memo_disk_inspect");
const DiskInput = std.meta.Child(disk_layout.Input);
const DiskLayout = std.meta.Child(std.meta.Child(disk_layout.Output));

pub fn load(memo: *Memo, source: []const u8) Error!void {
    const owner = memo.arena.child_allocator;
    const layout = (try inspectDiskLayout(owner, source)) orelse return;
    const loader: Loader = .{ .owner = owner, .payload = memo.arena.allocator(), .source = source };

    try loader.settled(&memo.settled, .{ .start = layout.settled_start, .count = layout.settled_count });
    try loader.demanded(&memo.demanded, .{ .start = layout.demanded_start, .count = layout.demanded_count });
    try loader.planned(&memo.planned, .{ .start = layout.planned_start, .count = layout.planned_count });
    try loader.flowed(&memo.flowed, .{ .start = layout.flowed_start, .count = layout.flowed_count });
}

const Span = struct { start: u64, count: u32 };

fn toLevel(byte: u8) Level {
    return @bitCast(@as(u3, @intCast(byte)));
}

fn decodeLevels(allocator: std.mem.Allocator, bytes: []const u8) Error![]const Level {
    const out = try allocator.alloc(Level, bytes.len);

    for (bytes, 0..) |b, i| out[i] = toLevel(b);

    return out;
}

fn decodeBools(allocator: std.mem.Allocator, bytes: []const u8) Error![]const bool {
    const out = try allocator.alloc(bool, bytes.len);

    for (bytes, 0..) |b, i| out[i] = b != 0;

    return out;
}

const Loader = struct {
    owner: std.mem.Allocator,
    payload: std.mem.Allocator,
    source: []const u8,
    fn decodeSection(self: Loader, comptime entry: type, table: anytype, bounds: Span) Error!@typeInfo(@typeInfo(@TypeOf(entry.executeIn)).@"fn".return_type.?).error_union.payload {
        try table.ensureUnusedCapacity(self.owner, bounds.count);

        const Input = std.meta.Child(entry.Input);
        const input: Input = .{ .source = self.source, .start = bounds.start, .count = bounds.count };

        const outcome = entry.executeIn(self.payload, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            else => std.debug.panic("validated memo section could not be decoded: {s}", .{@errorName(err)}),
        };

        if (!outcome.valid) @panic("validated memo section ended early");

        return outcome;
    }
    fn settled(self: Loader, table: anytype, bounds: Span) Error!void {
        if (bounds.count == 0) return;

        const outcome = try self.decodeSection(@import("generated_uniqueness_memo_load_settlement"), table, bounds);
        var ignored = false;

        for (outcome.records) |rec| {
            const passed = try self.payload.alloc(Function.Contribution, rec.passed.len);

            for (rec.passed, 0..) |item, i| {
                passed[i] = .{ .callee = item.callee, .levels = try decodeLevels(self.payload, item.levels) };
            }

            const value: Memo.Settled = .{
                .passed = passed,
                .output = try decodeLevels(self.payload, rec.output),
                .used = false,
            };

            _ = try table.put(self.owner, rec.digest[0..32].*, value, &ignored);
        }
    }
    fn demanded(self: Loader, table: anytype, bounds: Span) Error!void {
        if (bounds.count == 0) return;

        const outcome = try self.decodeSection(@import("generated_uniqueness_memo_load_demand"), table, bounds);
        var ignored = false;

        for (outcome.records) |rec| {
            const marks = try self.payload.alloc(Function.Mark, rec.marks.len);

            for (rec.marks, 0..) |item, i| {
                marks[i] = .{ .output = item.output, .function = item.function, .slot = item.slot, .want = toLevel(item.want) };
            }

            const normalized = try self.payload.alloc(Growth.Normalized, rec.normalized.len);

            for (rec.normalized, 0..) |item, i| {
                normalized[i] = .{ .id = @fromBackingInt(item.id), .want = toLevel(item.want) };
            }

            const renewed = try self.payload.alloc(Growth.Renewed, rec.renewed.len);

            for (rec.renewed, 0..) |item, i| {
                renewed[i] = .{ .key = item.key, .want = toLevel(item.want) };
            }

            const value: Memo.Demanded = .{
                .marks = marks,
                .normalized = normalized,
                .renewed = renewed,
                .grew = rec.grew,
                .used = false,
            };

            _ = try table.put(self.owner, rec.digest[0..32].*, value, &ignored);
        }
    }
    fn planned(self: Loader, table: anytype, bounds: Span) Error!void {
        if (bounds.count == 0) return;

        const outcome = try self.decodeSection(@import("generated_uniqueness_memo_load_plan"), table, bounds);
        var ignored = false;

        for (outcome.records) |rec| {
            const value: Memo.Planned = .{
                .flags = @ptrCast(rec.flags),
                .renewals = .{ .keys = rec.renewals.keys, .paths = rec.renewals.paths },
                .transfers = rec.transfers,
                .slot_first = rec.slot_first,
                .used = false,
            };

            _ = try table.put(self.owner, rec.digest[0..32].*, value, &ignored);
        }
    }
    fn flowed(self: Loader, table: anytype, bounds: Span) Error!void {
        if (bounds.count == 0) return;

        const outcome = try self.decodeSection(@import("generated_uniqueness_memo_load_flow"), table, bounds);
        var ignored = false;

        for (outcome.records) |rec| {
            const value: Memo.Flowed = .{
                .held = try decodeBools(self.payload, rec.held),
                .text_held = try decodeBools(self.payload, rec.text_held),
                .written = try decodeBools(self.payload, rec.written),
                .used = false,
            };

            _ = try table.put(self.owner, rec.digest[0..32].*, value, &ignored);
        }
    }
};

fn inspectDiskLayout(backing: std.mem.Allocator, bytes: []const u8) std.mem.Allocator.Error!?DiskLayout {
    var scratch = std.heap.ArenaAllocator.init(backing);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var streaming = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const input: DiskInput = .{ .source = bytes };

    const layout = (columns.invoke(disk_layout.executeValue, streaming.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.IndexOutOfBounds, error.IntegerOverflow, error.Overflow => return null,
        else => std.debug.panic("memo disk inspection failed: {s}", .{@errorName(err)}),
    }) orelse return null;

    return columns.view(DiskLayout, layout);
}

const writing = @import("generated_uniqueness_memo_write");
const WriteInput = Value(writing.Input);

pub fn save(memo: *const Memo, allocator: std.mem.Allocator) Error![]u8 {
    var settled: View(@FieldType(WriteInput, "settled")) = undefined;
    var demanded: View(@FieldType(WriteInput, "demanded")) = undefined;
    var planned: View(@FieldType(WriteInput, "planned")) = undefined;
    var flowed: View(@FieldType(WriteInput, "flowed")) = undefined;
    var scratch = std.heap.ArenaAllocator.init(allocator);

    defer scratch.deinit();

    const settlements = memo.settled.values.items;
    const demands = memo.demanded.values.items;
    const plans = memo.planned.values.items;
    const flows = memo.flowed.values.items;

    const settlement_fields = .{
        .callees = memory.borrowListColumn(u32, "passed", "callee", settlements),
        .levels = memory.borrowListColumn([]const Level, "passed", "levels", settlements),
        .output = memory.borrowSliceColumn(&.{"output"}, settlements),
    };

    const demand_fields = .{
        .marks_output = memory.borrowListColumn(bool, "marks", "output", demands),
        .marks_function = memory.borrowListColumn(u32, "marks", "function", demands),
        .marks_slot = memory.borrowListColumn(u32, "marks", "slot", demands),
        .marks_want = memory.borrowListColumn(Level, "marks", "want", demands),
        .normalized_id = memory.borrowListColumn(zx.ir.ExprId, "normalized", "id", demands),
        .normalized_want = memory.borrowListColumn(Level, "normalized", "want", demands),
        .renewed_key = memory.borrowListColumn(u64, "renewed", "key", demands),
        .renewed_want = memory.borrowListColumn(Level, "renewed", "want", demands),
        .grew = memory.borrowReadColumn(bool, "grew", demands),
    };

    const plan_fields = .{
        .flags = memory.borrowSliceColumn(&.{"flags"}, plans),
        .keys = memory.borrowNestedColumn([]const u64, &.{ "renewals", "keys" }, plans),
        .paths = memory.borrowNestedColumn([]const []const u32, &.{ "renewals", "paths" }, plans),
        .transfers = memory.borrowReadColumn([]const u64, "transfers", plans),
        .slot_first = memory.borrowReadColumn([]const u32, "slot_first", plans),
    };

    const flow_fields = .{
        .held = memory.borrowSliceColumn(&.{"held"}, flows),
        .text_held = memory.borrowSliceColumn(&.{"text_held"}, flows),
        .written = memory.borrowSliceColumn(&.{"written"}, flows),
    };

    const input: WriteInput = .{
        .settled = settled.borrow(memo.settled.keys.items, settlements, &settlement_fields),
        .demanded = demanded.borrow(memo.demanded.keys.items, demands, &demand_fields),
        .planned = planned.borrow(memo.planned.keys.items, plans, &plan_fields),
        .flowed = flowed.borrow(memo.flowed.keys.items, flows, &flow_fields),
    };

    const encoded = writing.executeIn(scratch.allocator(), &input) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => std.debug.panic("memo disk write failed: {s}", .{@errorName(err)}),
    };

    return allocator.dupe(u8, encoded);
}

fn View(comptime Target: type) type {
    const Table = Value(Target);
    const Rows = Value(@FieldType(Table, "rows"));

    return struct {
        used: memory.ReadColumn,
        rows: Rows,
        table: Table,
        fn borrow(self: *@This(), keys: []const Memo.Digest, rows: anytype, fields: anytype) Target {
            self.used = memory.borrowReadColumn(bool, "used", rows);

            self.rows = .{
                .keys = std.mem.sliceAsBytes(keys),
                .used = @ptrCast(&self.used),
            };

            inline for (@typeInfo(Table).@"struct".field_names) |name| {
                @field(self.table, name) = if (comptime std.mem.eql(u8, name, "rows"))
                    if (@typeInfo(@FieldType(Table, name)) == .pointer) &self.rows else self.rows

                else if (comptime std.mem.eql(u8, name, "zx_origin"))
                    null
                else
                    @ptrCast(&@field(fields.*, name));
            }

            return if (@typeInfo(Target) == .pointer) &self.table else self.table;
        }
    };
}

fn Value(comptime T: type) type {
    return if (@typeInfo(T) == .pointer) std.meta.Child(T) else T;
}
