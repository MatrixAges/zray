const std = @import("std");
const zx = @import("zx");
const Graph = @import("../../types.zig");
const Self = @This();

parents: []const u32,
representatives: []const ?u32,
pub fn init(graph: *Graph, allocator: std.mem.Allocator) zx.Error!Self {
    var index: usize = 0;

    while (index < graph.nodes.len) : (index += 1) _ = try payload(graph, @fromBackingInt(@intCast(index)));

    const parents = try allocator.alloc(u32, graph.nodes.len);
    const representatives = try allocator.alloc(?u32, parents.len);

    for (parents, 0..) |*parent, item| parent.* = @intCast(item);

    @memset(representatives, null);

    const edges = graph.pending.assignments.slice();

    for (edges.items(.value), edges.items(.expected)) |value, expected| {
        const left = root(parents, @backingInt(try payload(graph, value)));
        const right = root(parents, @backingInt(try payload(graph, expected)));

        parents[right] = left;
    }

    for (0..graph.nodes.len) |item| {
        const id: Graph.Id = @fromBackingInt(@intCast(item));
        const base = try payload(graph, id);
        const index_of_base = @backingInt(base);
        const rows = graph.nodes.slice();

        if (rows.items(.kind)[index_of_base] == .Unknown and rows.items(.allowed)[index_of_base] == null) continue;

        representatives[root(parents, @backingInt(base))] = @backingInt(base);
    }

    for (parents, 0..) |*parent, item| parent.* = root(parents, @intCast(item));

    return .{ .parents = parents, .representatives = representatives };
}

fn root(parents: []u32, index: u32) u32 {
    var current = index;

    while (parents[current] != current) {
        const grandparent = parents[parents[current]];

        parents[current] = grandparent;
        current = grandparent;
    }

    return current;
}

pub fn representative(self: Self, graph: *Graph, id: Graph.Id) zx.Error!?Graph.Id {
    return self.lookup(@backingInt(try payload(graph, id)));
}

fn lookup(self: Self, index: usize) ?Graph.Id {
    const value = self.representatives[self.parents[index]] orelse return null;

    return @fromBackingInt(value);
}

/// Unifies every root with its class representative in one pass instead of one pair per rebuilt base. A
/// representative whose payload changed during the pass waits for the next round's fresh base.
pub fn propagate(self: Self, graph: *Graph) zx.Error!void {
    for (0..self.parents.len) |index| {
        const id: Graph.Id = @fromBackingInt(@intCast(index));

        if (graph.root(id) != id) continue;

        const node = graph.nodeAt(index);

        if (node.shape == .optional or (node.shape == .known and graph.types.get(node.shape.known) == .optional)) continue;
        if (node.shape == .unknown and node.allowed == null) continue;

        const other = self.lookup(index) orelse continue;

        if (graph.root(other) == id) continue;
        if (try payload(graph, other) != graph.root(other)) continue;
        try graph.unify(id, other, node.span);
    }
}

pub const payload = @import("../../optional/seed.zig").payload;

pub fn materialize(self: Self, graph: *Graph, scratch: std.mem.Allocator) zx.Error!void {
    const depths = try @import("../depth/seed.zig").solve(graph, scratch);

    for (0..depths.len) |index| {
        const id: Graph.Id = @fromBackingInt(@intCast(index));

        if (graph.root(id) != id) continue;

        const node = graph.nodeAt(index);

        if (node.shape != .unknown or node.allowed != null) continue;
        if (@import("../../index/seed.zig").isResult(graph, id)) continue;

        const value = (try self.representative(graph, id)) orelse continue;

        try apply(graph, index, value, depths[index]);
    }
}

fn apply(graph: *Graph, index: usize, child: Graph.Id, depth: u64) zx.Error!void {
    const span = graph.nodes.items(.span)[index];
    const count = std.math.cast(usize, depth) orelse return error.OutOfMemory;
    const value = try graph.addContainers(child, .optional, count, span);

    try graph.unify(@fromBackingInt(@intCast(index)), value, span);
}

pub fn register(graph: *Graph, value: Graph.Id, expected: Graph.Id, span: zx.Span) zx.Error!void {
    const key = [2]Graph.Id{ graph.root(value), graph.root(expected) };

    if (key[0] == key[1] or graph.pending.assignment_keys.index.contains(key)) return;
    try graph.pending.assignments.ensureUnusedCapacity(graph.pending.allocator, 1);
    try graph.pending.assignment_keys.index.put(graph.pending.allocator, key, {});

    graph.pending.assignments.appendAssumeCapacity(.{ .value = key[0], .expected = key[1], .span = span });

    graph.revision += 1;
}
