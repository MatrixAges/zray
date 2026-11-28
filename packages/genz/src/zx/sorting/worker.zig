const std = @import("std");
const zx = @import("zx");
const Lower = @import("../lower.zig");
const reuse = @import("../scope/reuse.zig");
const scope = @import("../functions/scope.zig");
const rows = @import("../construction/publication.zig");
const evaluation = @import("../expressions/evaluate.zig");
const Api = evaluation.Api;
const Error = Lower.Error;
const entry = @import("generated_execute_sort_worker");
const Bindings = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));
const Snapshot = std.meta.Child(@FieldType(entry.zx_pending, "store_1"));
const snapshot = @import("../tasks/worker.zig").snapshot;

const Parameters = struct {
    parent: *Lower,
    worker: *Lower,
    store_0: *Bindings,
    store_1: *Snapshot,
    state: *std.meta.Child(Snapshot),
    pub fn commit(self: *@This(), pending: anytype) Error!void {
        if (pending.store_0) |bindings| {
            reuse.setNames(self.parent, bindings.symbols, bindings.names);

            self.worker.state_symbols.state = .{
                .count = bindings.count,
                .keys = .{ .items = bindings.keys, .storage = .plain },
                .buckets = .{ .items = bindings.buckets, .storage = .plain },
            };

            self.store_0.* = bindings;
        }

        if (pending.store_1 != null) snapshot(std.meta.Child(Snapshot), self.worker, self.state);
    }
};

pub fn buildSortComparator(allocator: std.mem.Allocator, frame: *anyopaque, id: u32, child: u32, errors: ?[]const []const u8) Error!*const Api.SortComparator {
    const self = evaluation.borrow(frame);
    const value = self.program.expression(@fromBackingInt(id)).value.transform;
    var worker = scope.inherit(self, .Sort);

    try scope.reserve(&worker, self.allocator, .Sort);

    var scratch: std.heap.ArenaAllocator = .init(self.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var memory: std.heap.BufferFirstAllocator = .init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const names = try reuse.saveNames(self, value.parameters, memory.allocator());

    defer names.restore(self);

    const Input = std.meta.Child(entry.Input);
    const Facts = std.meta.Child(@FieldType(Input, "facts"));

    const facts: Facts = .{
        .symbol_types = self.program.symbols.types,
        .queries = zx.columns.slice(@FieldType(Facts, "queries"), self.state_plan.queries),
    };

    const input: Input = .{
        .writer = @ptrCast(self),
        .lower = @ptrCast(self),
        .worker = @ptrCast(&worker),
        .worker_writer = @ptrCast(&worker),
        .parameters = @import("../../node/view.zig").slice([]const u32, value.parameters),
        .facts = &facts,
        .state_active = worker.state_active,
        .list_type = @backingInt(self.program.expression(value.target).type_id),
        .child = child,
        .body_expr = @backingInt(value.body),
        .output_type = @backingInt(self.program.expression(value.body).type_id),
        .errors = errors,
    };

    var bindings: Bindings = &.{ .symbols = &.{}, .names = &.{}, .count = 0, .keys = &.{}, .buckets = &.{} };
    var state: std.meta.Child(Snapshot) = undefined;

    snapshot(@TypeOf(state), &worker, &state);

    var observed: Snapshot = &state;
    var parameters: Parameters = .{ .parent = self, .worker = &worker, .store_0 = &bindings, .store_1 = &observed, .state = &state };
    const declaration = entry.executeIn(memory.allocator(), &input, &parameters) catch |err| return rows.failure(err);
    const result = try allocator.create(Api.SortComparator);

    result.* = .{ .declaration = declaration, .io = worker.uses_io, .process = worker.uses_process };

    return result;
}
