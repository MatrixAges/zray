const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Flow = @import("../flow.zig");
const Slots = @import("../slots.zig");
const Memo = @import("../memo.zig");
const entry = @import("generated_uniqueness_flow_solve");
const Error = std.mem.Allocator.Error;
const Input = std.meta.Child(entry.Input);
const MemoView = std.meta.Child(std.meta.Child(@FieldType(Input, "memo")));

const Request = struct {
    allocator: std.mem.Allocator,
    workspace: std.mem.Allocator,
    program: *const ir.Program,
    slots: Slots,
    texts: []const bool,
    contents: []const Memo.Digest,
    types: Memo.Digest,
    memo: ?*Memo,
};

pub fn solve(options: Request) Error!Flow {
    var arena = std.heap.ArenaAllocator.init(options.workspace);

    defer arena.deinit();

    var state: entry.State = .{ .arena = &arena };

    defer state.deinit();
    state.initialize() catch |err| return allocationError(err);

    var request = state.request();

    defer request.deinit();

    const allocator = arena.allocator();
    const functions = &options.program.functions;
    const slots = options.slots;
    const memo = if (options.memo) |cache| try memoView(allocator, cache, &options.types, options.contents) else null;

    const input: Input = .{
        .functions = &zx.columns.view(std.meta.Child(@FieldType(Input, "functions")), functions.*),
        .environment = &.{
            .layout = &.{ .offsets = slots.offsets, .members = @ptrCast(slots.members), .unwrapped = @ptrCast(slots.unwrapped) },
            .type_kinds = slots.types.kinds,
            .type_first = slots.types.first,
            .counts = slots.counts,
        },
        .initial = &.{
            .input_types = functions.input_types,
            .output_types = functions.output_types,
            .texts = options.texts,
        },
        .memo = if (memo) |*value| value else null,
        // The pinned bootstrap can generate this entry with the older Store companion.
        .prepared_columns = @hasDecl(entry.State.Request, "zxApplyPreparedEdits"),
    };

    const output = request.execute(&input) catch |err| return allocationError(err);

    if (options.memo) |cache| try publishMemo(cache, output);

    return .{
        .held = try retain(options.allocator, output.held),
        .text_held = try retain(options.allocator, output.text_held),
        .written = try retain(options.allocator, output.written),
        .mutable = {},
    };
}

fn memoView(allocator: std.mem.Allocator, memo: *const Memo, types: *const Memo.Digest, contents: []const Memo.Digest) Error!MemoView {
    const table = &memo.flowed;

    return .{
        .keys = std.mem.sliceAsBytes(table.keys.items),
        .buckets = table.buckets,
        .limit = table.limit,
        .rows = try zx.columns.pointers(@FieldType(MemoView, "rows"), allocator, table.values.items),
        .types = types,
        .contents = std.mem.sliceAsBytes(contents),
        .little_endian = @import("builtin").cpu.arch.endian() == .little,
    };
}

fn publishMemo(memo: *Memo, output: entry.Output) Error!void {
    const table = &memo.flowed;

    if (output.publication) |batch| {
        if (batch.reserved) |reserve| try table.installCapacity(memo.arena.child_allocator, reserve.limit, reserve.buckets);

        const owner = memo.arena.allocator();

        for (output.publish, batch.placements) |record, slot| {
            const rows = record.rows;
            const value = try @import("../row_output.zig").Retain.flow(owner, rows.held, rows.text_held, rows.written);

            table.install(record.key[0..@sizeOf(Memo.Digest)].*, value, slot);

            memo.changed = true;
        }
    }

    for (output.keep) |row| table.values.items[row].used = true;
}

fn retain(allocator: std.mem.Allocator, source: []const []const bool) Error![]const []const bool {
    const rows = try allocator.alloc([]const bool, source.len);

    for (rows, source) |*row, values| row.* = try allocator.dupe(bool, values);

    return rows;
}

fn allocationError(err: anyerror) Error {
    return switch (err) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
        else => unreachable,
    };
}
