const std = @import("std");
const Graph = @import("../../inference/types.zig");
const Watchlist = Graph.Watchlist;

pub fn rootIfBlocked(graph: *const Graph, lane: Watchlist.Lane, row: usize) ?u32 {
    const node = switch (lane) {
        .non_null => graph.pending.nonnull.items(.source)[row],
        .sequence => graph.pending.sequences.items(.value)[row],
        .length => graph.pending.lengths.items(.target)[row],
        .index => if (graph.pending.indexes.items(.resolved)[row]) return null else graph.pending.indexes.items(.target)[row],
    };

    const root = @backingInt(graph.root(node));
    const tag = graph.nodes.items(.kind)[root];

    if (tag == .Unknown or (lane != .non_null and tag == .Sequence)) return root;

    return null;
}

pub fn countRows(graph: *const Graph, lane: Watchlist.Lane) usize {
    return switch (lane) {
        .non_null => graph.pending.nonnull.len,
        .sequence => graph.pending.sequences.len,
        .length => graph.pending.lengths.len,
        .index => graph.pending.indexes.len,
    };
}

pub fn appendLength(graph: *Graph, row: usize, target: u32) std.mem.Allocator.Error!void {
    const wl = &(graph.watchlist orelse return);
    const alloc = graph.pending.allocator;
    const id: u32 = @intCast(wl.entries.items.len);

    try wl.entries.append(alloc, .{ .lane = .length, .row = @intCast(row) });
    try wl.lane_ids[@intFromEnum(Watchlist.Lane.length)].append(alloc, id);

    const root = @backingInt(graph.root(@fromBackingInt(target)));
    const tag = graph.nodes.items(.kind)[root];

    if (tag == .Unknown or tag == .Sequence) wl.attach(graph.nodes.slice(), root, id) else wl.enqueue(id);
}
