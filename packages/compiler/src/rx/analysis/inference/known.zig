const std = @import("std");
const zx = @import("zx");
const Graph = @import("types.zig");
const enabled = @import("rx_options").generated_graph;
const Self = @This();
pub const Buckets = std.MultiArrayList(struct { metadata: u8, keys: u32, values: u32 });

const State = if (enabled) struct {
    buckets: Buckets.Slice = .empty,
    count: u64 = 0,
} else std.AutoHashMapUnmanaged(zx.ir.TypeId, Graph.Id);

state: State = if (enabled) .{} else .empty,
pub fn borrow(self: *const Self, comptime Table: type) Table {
    return .{
        .count = self.state.count,
        .metadata = self.state.buckets.items(.metadata),
        .keys = self.state.buckets.items(.keys),
        .values = self.state.buckets.items(.values),
    };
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

const Nodes = @import("nodes.zig");
const registration_rule = @import("generated_rx_register_known_types");
const RegistrationInput = std.meta.Child(registration_rule.Input);
const Registry = std.meta.Child(@FieldType(RegistrationInput, "view"));
const RegistryTable = std.meta.Child(@FieldType(Registry, "table"));
const Store = std.meta.Child(@FieldType(registration_rule.zx_pending, "store_0"));
const Effect = std.meta.Child(Store);
const Execution = @import("../project/workflow/execute.zig");

const Frame = struct {
    graph: *Graph,
    span: zx.Span,
    table: RegistryTable = undefined,
    registry: Registry = undefined,
    fn bind(self: *Frame) void {
        self.table = self.graph.pending.known_types.borrow(RegistryTable);
    }
};

fn register(graph: *Graph, members: []const u32, budget: ?u64, span: zx.Span) zx.Error!Registration {
    var frame: Frame = .{ .graph = graph, .span = span };

    frame.bind();

    frame.registry = .{ .table = &frame.table };

    const input: RegistrationInput = .{
        .view = &frame.registry,
        .types = &.{ .kinds = graph.types.items.kinds.items, .children = graph.types.items.first.items },
        .members = members,
        .type_id = members[0],
        .remaining = budget,
        .end = graph.nodes.len,
    };

    const Host = struct {
        frame: *Frame,
        store_0: *Store,
        pub fn commit(host: *@This(), pending: registration_rule.zx_pending) zx.Error!void {
            const command = pending.store_0 orelse return;
            const current = host.frame;

            switch (command.step) {
                .Overflow => return error.OutOfMemory,
                .Insert => try commitKnownNode(current, command.slot.?, command.tag.?, command.type_id.?),
                .Replace => try replaceKnownIndex(current, command.buckets.?),
                .Reject => return invalid(current.graph, current.span),
            }
        }
    };

    const initial = Execution.snapshot(Effect, .{ .step = .Insert });
    var store: Store = &initial;
    var host: Host = .{ .frame = &frame, .store_0 = &store };
    var arena = std.heap.ArenaAllocator.init(graph.scratch);

    defer arena.deinit();

    var bytes: [512]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&bytes, arena.allocator());

    const result = registration_rule.executeIn(scratch.allocator(), &input, &host) catch |err| switch (@as(anyerror, err)) {
        error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => return @import("frontend").project.executionError(err),
    };

    return .{ .node = @fromBackingInt(result.value), .remaining = result.remaining orelse 0 };
}

fn commitKnownNode(frame: *Frame, slot: u64, tag: u8, type_id: u32) std.mem.Allocator.Error!void {
    const graph = frame.graph;

    const created = Nodes.append(graph, .{ .known = @fromBackingInt(type_id) }, frame.span) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    const node = @backingInt(created);
    const table = &graph.pending.known_types;
    const index: usize = @intCast(slot);

    table.state.buckets.items(.metadata)[index] = tag;
    table.state.buckets.items(.keys)[index] = type_id;
    table.state.buckets.items(.values)[index] = node;

    table.state.count += 1;

    frame.bind();
}

fn replaceKnownIndex(frame: *Frame, result: anytype) std.mem.Allocator.Error!void {
    const table = &frame.graph.pending.known_types;
    const allocator = frame.graph.pending.allocator;
    const size = std.math.cast(u32, result.keys.len) orelse return error.OutOfMemory;

    if (size > std.math.maxInt(usize) / Buckets.capacityInBytes(1)) return error.OutOfMemory;

    var fresh: Buckets = .empty;

    try fresh.setCapacity(allocator, size);

    fresh.len = size;

    const rows = fresh.toOwnedSlice();

    @memcpy(rows.items(.metadata), result.metadata);
    @memcpy(rows.items(.keys), result.keys);
    @memcpy(rows.items(.values), result.values);
    table.state.buckets.deinit(allocator);

    table.state.buckets = rows;

    frame.bind();
}
