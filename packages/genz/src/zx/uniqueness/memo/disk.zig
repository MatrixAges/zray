const std = @import("std");
const Memo = @import("../memo.zig");
const Function = @import("../function.zig");
const row_output = @import("../row_output.zig");
const Error = std.mem.Allocator.Error;
const zx = @import("zx");
const memory = zx.memory;
const reading = @import("generated_uniqueness_memo_disk_inspect");
const ReadInput = std.meta.Child(reading.Input);
const kinds = .{ "settled", "demanded", "planned", "flowed" };

pub fn load(memo: *Memo, source: []const u8) Error!void {
    const owner = memo.arena.child_allocator;
    const payload = memo.arena.allocator();
    const Index = std.meta.Child(@FieldType(ReadInput, "settled"));
    var indices: [kinds.len]Index = undefined;
    var input: ReadInput = undefined;

    input.source = source;

    inline for (kinds, &indices) |kind, *index| {
        const table = &@field(memo, kind);

        index.* = .{ .keys = std.mem.sliceAsBytes(table.keys.items), .buckets = table.buckets, .limit = table.limit };

        @field(input, kind) = index;
    }

    const loaded = (reading.executeIn(payload, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.IndexOutOfBounds, error.IntegerOverflow, error.Overflow => return,
        else => std.debug.panic("memo disk read failed: {s}", .{@errorName(err)}),
    }) orelse return;

    inline for (kinds) |kind| {
        const batch = @field(loaded, kind ++ "_index");
        const table = &@field(memo, kind);

        if (batch.reserved) |reserve| try table.installCapacity(owner, reserve.limit, reserve.buckets);

        for (@field(loaded, kind), batch.placements) |record, slot| {
            const stored = materialize(std.meta.Elem(@TypeOf(table.values.items)), record);

            table.install(record.digest[0..@sizeOf(Memo.Digest)].*, stored, slot);
        }
    }
}

fn materialize(comptime Record: type, record: anytype) Record {
    if (Record == Memo.Settled) {
        return .{ .passed = zx.columns.view(@FieldType(Record, "passed"), record.passed), .output = std.mem.bytesAsSlice(@import("../summaries.zig").Level, record.levels), .used = false };
    }

    if (Record == Memo.Demanded) {
        const marks = zx.columns.view(Function.MarkColumns, record.marks);
        const growth = zx.columns.view(row_output.Growth.Rows, record.growth);

        return .{ .marks = marks, .normalized = growth.normalized, .renewed = growth.renewed, .grew = record.grew, .used = false };
    }

    if (Record == Memo.Planned) {
        var plan = Memo.Planned.fromPlan(Function.Plan.fromColumns(record));

        plan.used = false;

        return plan;
    }

    return .{ .held = record.held, .text_held = record.text_held, .written = record.written, .used = false };
}

const writing = @import("generated_uniqueness_memo_write");
const WriteInput = std.meta.Child(writing.Input);
const Rows = row_output.Target(row_output.Target(WriteInput, "settled"), "rows");

pub fn save(memo: *const Memo, allocator: std.mem.Allocator) Error![]u8 {
    const Ordered = @import("../trace.zig").OrderedRows;
    var settled: Ordered.Binding(.settled) = undefined;
    var demanded: Ordered.Binding(.demanded) = undefined;
    var planned: Ordered.Binding(.planned) = undefined;
    var headers: [kinds.len]Rows = undefined;
    var used: [kinds.len]memory.ReadColumn = undefined;

    inline for (kinds, &headers, &used) |kind, *rows, *used_column| {
        const table = &@field(memo, kind);
        used_column.* = memory.borrowReadColumn(bool, "used", table.values.items);
        rows.* = .{ .keys = std.mem.sliceAsBytes(table.keys.items), .used = @ptrCast(used_column) };
    }

    const flows = memo.flowed.values.items;
    const held = memory.borrowSliceColumn(&.{"held"}, flows);
    const text_held = memory.borrowSliceColumn(&.{"text_held"}, flows);
    const written = memory.borrowSliceColumn(&.{"written"}, flows);

    const input: WriteInput = .{
        .settled = &.{ .rows = &headers[0], .values = &settled.bind(row_output.Target(row_output.Target(WriteInput, "settled"), "values"), &.{}, memo.settled.values.items) },
        .demanded = &.{ .rows = &headers[1], .values = &demanded.bind(row_output.Target(row_output.Target(WriteInput, "demanded"), "values"), &.{}, memo.demanded.values.items) },
        .planned = &.{ .rows = &headers[2], .values = &planned.bind(row_output.Target(row_output.Target(WriteInput, "planned"), "values"), &.{}, memo.planned.values.items) },
        .flowed = &.{ .rows = &headers[3], .values = &.{ .held = @ptrCast(&held), .text_held = @ptrCast(&text_held), .written = @ptrCast(&written) } },
    };

    var scratch = std.heap.ArenaAllocator.init(allocator);

    defer scratch.deinit();

    const encoded = writing.executeIn(scratch.allocator(), &input) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => std.debug.panic("memo disk write failed: {s}", .{@errorName(err)}),
    };

    return allocator.dupe(u8, encoded);
}
