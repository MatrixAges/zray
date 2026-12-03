const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Flow = @import("../flow.zig");
const Slots = @import("../slots.zig");
const Memo = @import("../memo.zig");
const Retain = @import("../row_output.zig").Retain;
const entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "UniquenessFlowSolve", "uniqueness_flow_solve");
const retaining = zx.facade.Operation(@import("generated_genz_analysis_facade"), "UniquenessRetainFlow", "uniqueness_retain_flow");
const Error = std.mem.Allocator.Error;
const Input = std.meta.Child(entry.Input);
const MemoView = std.meta.Child(std.meta.Child(@FieldType(Input, "memo")));
const Retention = @typeInfo(@TypeOf(retaining.executeValue)).@"fn".param_types[1].?;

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
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer arena.deinit();

    const functions = &options.program.functions;
    const slots = options.slots;

    var input: Input = .{
        .functions = &zx.columns.view(std.meta.Child(@FieldType(Input, "functions")), functions.*),
        .environment = &.{
            .layout = &.{ .offsets = slots.offsets, .members = @ptrCast(slots.members), .unwrapped = @ptrCast(slots.unwrapped) },
            .type_kinds = slots.types.kinds,
            .type_first = slots.types.first,
            .counts = slots.counts,
        },
        .initial = &.{ .input_types = functions.input_types, .output_types = functions.output_types, .texts = options.texts },
        .batch = null,
        .memo = null,
    };

    const output = entry.executeIn(arena.allocator(), &input) catch |err| return allocationError(err);
    const Tables = std.meta.Child(std.meta.Child(@FieldType(Retention, "tables")));
    const tables = zx.columns.view(Tables, output.*);
    const retained = (try Retain.retain(retaining, options.allocator, Retention{ .tables = &tables, .publication = null })).tables.?;
    const held = try options.allocator.dupe([]const bool, retained.held);
    const text_held = try options.allocator.dupe([]const bool, retained.text_held);
    const written = try options.allocator.dupe([]const bool, retained.written);
    var step_arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer step_arena.deinit();

    if (output.plan) |plan| {
        var memo_arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

        defer memo_arena.deinit();

        var memo_view: MemoView = undefined;
        var memo_dirty = options.memo != null;
        var layer_start: usize = 0;

        for (plan.ends) |end_u64| {
            const layer_end: usize = @intCast(end_u64);
            var first = layer_start;

            while (first < layer_end) : (first += 64) {
                if (options.memo) |cache| {
                    if (memo_dirty) {
                        _ = memo_arena.reset(.{ .retain_with_limit = 1 << 20 });
                        memo_view = try memoView(memo_arena.allocator(), cache, &options.types, options.contents);
                    }

                    input.memo = &memo_view;
                }

                const res = try runBatch(options.allocator, &step_arena, &input, plan.order, first, @min(first + 64, layer_end), held, text_held, written);

                if (options.memo) |cache| {
                    memo_dirty = res.out.publication != null;

                    try publishMemo(cache, res.out);
                }

                _ = step_arena.reset(.{ .retain_with_limit = 1 << 20 });
            }

            layer_start = layer_end;
        }
    } else if (output.queue) |queue| {
        var stack: std.ArrayList(u32) = .empty;

        try stack.appendSlice(arena.allocator(), queue.indices[0..@intCast(queue.count)]);

        const queued = try arena.allocator().alloc(bool, held.len);

        @memset(queued, false);

        for (stack.items) |id| queued[id] = true;

        var ops: usize = 0;
        var single: [1]u32 = undefined;

        while (stack.pop()) |id| {
            queued[id] = false;

            if (std.mem.allEqual(bool, held[id], true) and std.mem.allEqual(bool, text_held[id], true) and std.mem.allEqual(bool, written[id], true)) continue;

            single[0] = id;
            const res = try runBatch(options.allocator, &step_arena, &input, &single, 0, 1, held, text_held, written);

            if (res.changed) for (queue.items[@intCast(queue.first[id])..@intCast(queue.first[id + 1])]) |caller| {
                if (!queued[caller]) {
                    queued[caller] = true;

                    try stack.append(arena.allocator(), caller);
                }
            };

            ops += 1;

            if (ops & 63 == 0) _ = step_arena.reset(.{ .retain_with_limit = 1 << 20 });
        }
    }

    return .{ .held = held, .text_held = text_held, .written = written };
}

fn dupeFlags(allocator: std.mem.Allocator, row: []const bool) Error![]const bool {
    return if (row.len == 0) &.{} else allocator.dupe(bool, row);
}

fn runBatch(allocator: std.mem.Allocator, step_arena: *std.heap.ArenaAllocator, input: *Input, order: []const u32, first: usize, end: usize, held: [][]const bool, text_held: [][]const bool, written: [][]const bool) Error!struct { out: entry.Output, changed: bool } {
    const Batch = std.meta.Child(@typeInfo(@FieldType(Input, "batch")).optional.child);
    const RowsView = std.meta.Child(@FieldType(Batch, "rows"));
    const rows: RowsView = .{ .held = held, .text_held = text_held, .written = written };
    const batch: Batch = .{ .order = order, .first = first, .end = end, .rows = &rows };
    input.batch = &batch;

    const out = entry.executeIn(step_arena.allocator(), input) catch |err| return allocationError(err);
    var changed = false;

    for (out.visits) |v| {
        if (!v.rows.changed and !v.rows.hit) continue;

        const idx: usize = @intCast(v.index);
        held[idx] = try dupeFlags(allocator, v.rows.held);
        text_held[idx] = try dupeFlags(allocator, v.rows.text_held);
        written[idx] = try dupeFlags(allocator, v.rows.written);
        changed = changed or v.rows.changed;
    }

    return .{ .out = out, .changed = changed };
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
        const Publication = std.meta.Child(@typeInfo(@FieldType(Retention, "publication")).optional.child);

        const retained = try Retain.retain(retaining, memo.arena.allocator(), Retention{
            .tables = null,
            .publication = &zx.columns.view(Publication, &.{ .records = output.publish, .placements = batch.placements }),
        });

        if (batch.reserved) |reserve| try table.installCapacity(memo.arena.child_allocator, reserve.limit, reserve.buckets);

        for (retained.writes) |record| {
            table.install(record.key[0..@sizeOf(Memo.Digest)].*, zx.columns.view(Memo.Flowed, record.rows), record.slot);
        }

        memo.changed = true;
    }

    for (output.keep) |row| table.values.items[row].used = true;
}

fn allocationError(err: anyerror) Error {
    return switch (err) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
        else => unreachable,
    };
}
