const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Slots = @import("slots.zig");
const Memo = @import("memo.zig");
const Retain = @import("row_output.zig").Retain;
const entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "UniquenessFlowSolve", "uniqueness_flow_solve");
const retaining = @import("generated_genz_exports").uniqueness_retain_flow;
const Input = std.meta.Child(entry.Input);
const MemoView = std.meta.Child(std.meta.Child(@FieldType(Input, "memo")));
const Retention = std.meta.Child(@typeInfo(@TypeOf(retaining)).@"fn".param_types[1].?);
const Self = @This();

/// Which input slots of each function its output may hold and its updates may write in place.
held: []const []const bool,
text_held: []const []const bool,
written: []const []const bool,
pub fn create(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, slots: Slots, texts: []const bool, contents: []const [32]u8, types: [32]u8, memo: ?*Memo) std.mem.Allocator.Error!Self {
    var arena = std.heap.ArenaAllocator.init(workspace);

    defer arena.deinit();

    const scratch = arena.allocator();
    const functions = &program.functions;
    var memo_view: MemoView = undefined;

    if (memo) |cache| {
        const table = &cache.flowed;

        memo_view = .{
            .keys = std.mem.sliceAsBytes(table.keys.items),
            .buckets = table.buckets,
            .limit = table.limit,
            .rows = try zx.columns.pointers(@FieldType(MemoView, "rows"), scratch, table.values.items),
            .types = &types,
            .contents = std.mem.sliceAsBytes(contents),
            .little_endian = @import("builtin").cpu.arch.endian() == .little,
        };
    }

    const input: Input = .{
        .functions = &zx.columns.view(std.meta.Child(@FieldType(Input, "functions")), functions.*),
        .environment = &.{
            .layout = &.{ .offsets = slots.offsets, .members = @ptrCast(slots.members), .unwrapped = @ptrCast(slots.unwrapped) },
            .type_kinds = slots.types.kinds,
            .type_first = slots.types.first,
            .counts = slots.counts,
        },
        .initial = &.{ .input_types = functions.input_types, .output_types = functions.output_types, .texts = texts },
        .memo = if (memo != null) &memo_view else null,
    };

    const output = entry.executeIn(scratch, &input) catch |err| return switch (err) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
        else => unreachable,
    };

    if (memo) |cache| {
        const table = &cache.flowed;

        if (output.publication) |batch| {
            const Publication = std.meta.Child(@typeInfo(@FieldType(Retention, "publication")).optional.child);

            const retained = try Retain.retain(retaining, cache.arena.allocator(), Retention{
                .tables = null,
                .publication = &zx.columns.view(Publication, &.{ .records = output.publish, .placements = batch.placements }),
            });

            if (batch.reserved) |reserve| try table.installCapacity(cache.arena.child_allocator, reserve.limit, reserve.buckets);
            for (retained.writes) |record| table.install(record.key[0..@sizeOf(Memo.Digest)].*, zx.columns.view(Memo.Flowed, record.rows), record.slot);

            cache.changed = true;
        }

        for (output.keep) |row| table.values.items[row].used = true;
    }

    const Tables = std.meta.Child(std.meta.Child(@FieldType(Retention, "tables")));
    const tables = zx.columns.view(Tables, output.*);
    const retained = (try Retain.retain(retaining, allocator, Retention{ .tables = &tables, .publication = null })).tables.?;

    return .{ .held = retained.held, .text_held = retained.text_held, .written = retained.written };
}
