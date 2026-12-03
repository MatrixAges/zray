const std = @import("std");
const Graph = @import("../../inference/types.zig");
const Watchlist = Graph.Watchlist;
const Target = @import("watchlist_target.zig");
pub const appendLength = Target.appendLength;

pub fn init(graph: *Graph) std.mem.Allocator.Error!void {
    const alloc = graph.pending.allocator;
    var wl: Watchlist = .{};
    const total = Target.countRows(graph, .non_null) + Target.countRows(graph, .sequence) + Target.countRows(graph, .length) + Target.countRows(graph, .index);

    try wl.entries.ensureTotalCapacity(alloc, total);

    const rows = graph.nodes.slice();

    inline for (0..4) |lane_idx| {
        const lane: Watchlist.Lane = @enumFromInt(lane_idx);
        const ids = &wl.lane_ids[lane_idx];

        try ids.ensureTotalCapacity(alloc, Target.countRows(graph, lane));

        for (0..Target.countRows(graph, lane)) |row| {
            const id: u32 = @intCast(wl.entries.items.len);

            wl.entries.appendAssumeCapacity(.{ .lane = lane, .row = @intCast(row) });
            ids.appendAssumeCapacity(id);
            if (Target.rootIfBlocked(graph, lane, row)) |root| wl.attach(rows, root, id);
        }
    }

    graph.watchlist = wl;
}

pub fn refill(graph: *Graph, frame: anytype) void {
    const wl = &(graph.watchlist orelse return);
    const rows = graph.nodes.slice();

    for (frame.input.ready_items) |item| {
        const lane: Watchlist.Lane = @enumFromInt(@intFromEnum(item.lane));
        const row: usize = @intCast(item.row);
        const id = wl.lane_ids[@intFromEnum(lane)].items[row];

        if (wl.entries.items[id].state == .idle) if (Target.rootIfBlocked(graph, lane, row)) |root| wl.attach(rows, root, id);
    }

    var count: usize = 0;

    while (count < frame.ready_batch.len) : (count += 1) {
        const entry = wl.entries.items[wl.popReady() orelse break];

        frame.ready_storage[count] = .{ .lane = @enumFromInt(@intFromEnum(entry.lane)), .row = entry.row };
        frame.ready_batch[count] = &frame.ready_storage[count];
    }

    frame.input.ready_items = frame.ready_batch[0..count];
}
