const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const view = @import("../../node/view.zig");
const Lower = @import("../lower.zig");
const rows = @import("../construction/publication.zig");
const reuse = @import("../scope/reuse.zig");
const scope = @import("../functions/scope.zig");
const entry = @import("generated_execute_task_worker");
const Captures = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));
const Snapshot = std.meta.Child(@FieldType(entry.zx_pending, "store_1"));

const CaptureNames = struct {
    lowering: *Lower,
    worker: *const Lower,
    store_0: *Captures,
    store_1: *Snapshot,
    state: *std.meta.Child(Snapshot),
    pub fn commit(self: *@This(), pending: anytype) Lower.Error!void {
        if (pending.store_0) |captures| {
            const names = self.lowering.builder.nodes.field_columns.fields.name.values.items;

            reuse.setNames(self.lowering, captures.symbols, names[captures.first..][0..captures.symbols.len]);

            self.store_0.* = captures;
        }

        if (pending.store_1 != null) snapshot(std.meta.Child(Snapshot), self.worker, self.state);
    }
};

pub fn lower(self: *Lower, id: ir.ExprId, process: bool) Lower.Error!node.ExpressionId {
    if (!@import("genz_options").generated_analysis) return @import("worker_seed.zig").lower(self, id, process);

    const expression = self.program.expression(id);
    const task = expression.value.task;
    const task_type = self.program.typeOf(expression.type_id).task;
    const Input = std.meta.Child(entry.Input);
    var scratch: std.heap.ArenaAllocator = .init(self.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var memory: std.heap.BufferFirstAllocator = .init(&buffer, scratch.allocator());

    defer scratch.deinit();

    var worker = scope.inherit(self, .Task);

    try scope.reserve(&worker, scratch.allocator(), .Task);

    const names = try reuse.saveNames(self, task.captures, memory.allocator());

    defer names.restore(self);

    const input: Input = .{
        .worker = @ptrCast(&worker),
        .lower = @ptrCast(self),
        .writer = @ptrCast(self),
        .captures = view.slice(@FieldType(Input, "captures"), task.captures),
        .symbol_types = self.program.symbols.types,
        .body_expr = @backingInt(task.body),
        .result_type = @backingInt(task_type.result),
        .errors = self.program.typeOf(task_type.errors).error_set,
        .process = process,
    };

    var captures: Captures = &.{ .symbols = &.{}, .first = 0 };
    var state: std.meta.Child(Snapshot) = undefined;

    snapshot(@TypeOf(state), &worker, &state);

    var observed: Snapshot = &state;
    var bindings: CaptureNames = .{ .lowering = self, .worker = &worker, .store_0 = &captures, .store_1 = &observed, .state = &state };
    const result = entry.executeIn(memory.allocator(), &input, &bindings) catch |err| return rows.failure(err);

    return @fromBackingInt(result);
}

pub fn snapshot(comptime SnapshotType: type, worker: *const Lower, body: *SnapshotType) void {
    body.* = .{
        .uses_allocator = worker.uses_allocator,
        .uses_io = worker.uses_io,
        .uses_process = worker.uses_process,
        .used = worker.used,
        .names = worker.names,
        .references = worker.reference_storage.items,
    };
}
