const std = @import("std");
const zx = @import("zx");
const Graph = @import("types.zig");
const enabled = @import("rx_options").generated_graph;
const Self = @This();
const State = if (enabled) Store else std.AutoHashMapUnmanaged(zx.ir.TypeId, Graph.Id);

state: State = if (enabled) &.{ .count = 0, .metadata = &.{}, .keys = &.{}, .values = &.{} } else .empty,
pub fn borrow(self: *const Self, comptime Table: type) Table {
    return zx.columns.view(Table, self.state.*);
}

pub fn get(self: *const Self, type_id: zx.ir.TypeId) ?Graph.Id {
    if (!enabled) return self.state.get(type_id);
    if (self.state.count == 0) return null;

    const rule = @import("generated_rx_known_lookup");
    const Input = std.meta.Child(rule.Input);

    const input: Input = .{
        .known = &self.borrow(std.meta.Child(@FieldType(Input, "known"))),
        .type_id = @backingInt(type_id),
    };

    var empty = std.heap.FixedBufferAllocator.init(&.{});
    const node = zx.columns.invoke(rule.executeValue, empty.allocator(), &input) catch unreachable;

    return @fromBackingInt(node orelse return null);
}

pub fn intern(graph: *Graph, type_id: zx.ir.TypeId, span: zx.Span) zx.Error!Graph.Id {
    if (@backingInt(type_id) >= graph.types.items.count()) return invalid(graph, span);
    if (graph.pending.known_types.get(type_id)) |node| return node;
    if (comptime enabled) return (try register(graph, &.{@backingInt(type_id)}, null, span)).node;

    const node = try graph.add(.{ .known = type_id }, span);

    errdefer graph.nodes.len -= 1;

    try graph.pending.known_types.state.put(graph.pending.allocator, type_id, node);

    return node;
}

pub fn registerMembers(graph: *Graph, types: []const u32, span: zx.Span) zx.Error!void {
    if (types.len != 0) _ = try register(graph, types, null, span);
}

pub const Registration = struct { node: Graph.Id, remaining: u64 };

pub fn registerPayload(graph: *Graph, type_id: u32, remaining: u64, span: zx.Span) zx.Error!Registration {
    return register(graph, &.{type_id}, remaining, span);
}

pub fn invalid(graph: *Graph, span: zx.Span) zx.Error {
    return graph.reporter.fail(.contract, span, "inference type is outside the shared table");
}

const registration_rule = @import("generated_rx_register_known_types");
const RegistrationInput = std.meta.Child(registration_rule.Input);
const Store = std.meta.Child(@FieldType(registration_rule.zx_pending, "store_0"));

pub const Host = struct {
    store_0: *Store,
    pub fn commit(host: *Host, pending: anytype) error{}!void {
        if (pending.store_0) |table| host.store_0.* = table;
    }
};

fn register(graph: *Graph, members: []const u32, budget: ?u64, span: zx.Span) zx.Error!Registration {
    const input: RegistrationInput = .{
        .types = &.{ .kinds = graph.types.items.kinds.items, .children = graph.types.items.first.items },
        .members = members,
        .type_id = members[0],
        .remaining = budget,
        .end = graph.nodes.len,
    };

    var table = graph.pending.known_types.state;
    var host: Host = .{ .store_0 = &table };

    const result = registration_rule.executeIn(graph.pending.allocator, &input, &host) catch |err| switch (@as(anyerror, err)) {
        error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => return @import("frontend").project.executionError(err),
    };

    try graph.nodes.ensureUnusedCapacity(graph.allocator, result.created.len);
    for (result.created) |type_id| _ = try graph.add(.{ .known = @fromBackingInt(type_id) }, span);

    graph.pending.known_types.state = table;

    if (result.failure) |failure| return if (failure == .Invalid) invalid(graph, span) else error.OutOfMemory;

    return .{ .node = @fromBackingInt(result.value), .remaining = result.remaining orelse 0 };
}
