const std = @import("std");
const Memo = @import("../memo.zig");
const Function = @import("../function.zig");
const row_output = @import("../row_output.zig");
const Level = @import("../summaries.zig").Level;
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
            const stored = try materialize(std.meta.Elem(@TypeOf(table.values.items)), payload, record);

            if (slot.bucket) |bucket| {
                table.keys.appendAssumeCapacity(record.digest[0..32].*);
                table.values.appendAssumeCapacity(stored);
                table.buckets[@intCast(bucket)] = slot.row + 1;
            } else {
                table.values.items[slot.row] = stored;
            }
        }
    }
}

fn levels(bytes: []const u8) []const Level {
    return std.mem.bytesAsSlice(Level, bytes);
}

fn materialize(comptime Record: type, payload: std.mem.Allocator, record: anytype) Error!Record {
    if (Record == Memo.Settled) {
        const passed = try payload.alloc(Function.Contribution, record.passed.len);

        for (passed, record.passed) |*target, item| {
            target.* = .{ .callee = item.callee, .levels = levels(item.levels) };
        }

        return .{ .passed = passed, .output = levels(record.output), .used = false };
    }

    if (Record == Memo.Demanded) {
        const marks = try row_output.marks(payload, record.marks);
        const growth = try row_output.growth(payload, record.growth);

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
    const settled = Ordered.Settled.init(&.{}, memo.settled.values.items);
    const demanded = Ordered.Demanded.init(&.{}, memo.demanded.values.items);
    const planned = Ordered.Planned.init(&.{}, memo.planned.values.items);
    const Demand = row_output.Target(row_output.Target(WriteInput, "demanded"), "values");
    var demand: Ordered.Demanded.Binding(Demand) = undefined;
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
        .settled = &.{ .rows = &headers[0], .values = &settled.view(row_output.Target(row_output.Target(WriteInput, "settled"), "values")) },
        .demanded = &.{ .rows = &headers[1], .values = &demand.init(&demanded) },
        .planned = &.{ .rows = &headers[2], .values = &planned.view(row_output.Target(row_output.Target(WriteInput, "planned"), "values")) },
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
