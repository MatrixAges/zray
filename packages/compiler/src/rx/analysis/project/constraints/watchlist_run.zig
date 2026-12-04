const std = @import("std");
const zx = @import("zx");
const Graph = @import("../../inference/types.zig");
const Watchlist = Graph.Watchlist;
const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxWatchlistPlan", "rx_watchlist_plan");
const Input = std.meta.Child(rule.Input);

fn query(allocator: std.mem.Allocator, graph: *const Graph, mode: @FieldType(Input, "mode"), ready: @FieldType(Input, "ready_items"), target: u32) std.mem.Allocator.Error!rule.Output {
    const p = &graph.pending;

    const input: Input = .{
        .mode = mode,
        .parents = graph.parents(),
        .kinds = zx.columns.slice(@FieldType(Input, "kinds"), @as([]const @import("../../inference/nodes.zig").Kind, graph.nodes.items(.kind))),
        .nonnull_sources = @ptrCast(p.nonnull.items(.source)),
        .sequence_values = @ptrCast(p.sequences.items(.value)),
        .length_targets = @ptrCast(p.lengths.items(.target)),
        .index_targets = @ptrCast(p.indexes.items(.target)),
        .index_resolved = p.indexes.items(.resolved),
        .ready_items = ready,
        .target = target,
    };

    return rule.executeIn(allocator, &input) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else unreachable;
}

pub fn init(graph: *Graph) std.mem.Allocator.Error!void {
    var arena = std.heap.ArenaAllocator.init(graph.scratch);

    defer arena.deinit();

    const plan = try query(arena.allocator(), graph, .Init, &.{}, 0);
    const alloc = graph.pending.allocator;
    const counts = [4]usize{ graph.pending.nonnull.len, graph.pending.sequences.len, graph.pending.lengths.len, graph.pending.indexes.len };
    var wl: Watchlist = .{};

    try wl.entries.ensureTotalCapacity(alloc, @intCast(plan.total));

    inline for (0..4) |lane_idx| {
        try wl.lane_ids[lane_idx].ensureTotalCapacity(alloc, counts[lane_idx]);

        for (0..counts[lane_idx]) |row| {
            wl.lane_ids[lane_idx].appendAssumeCapacity(@intCast(wl.entries.items.len));
            wl.entries.appendAssumeCapacity(.{ .lane = @enumFromInt(lane_idx), .row = @intCast(row) });
        }
    }

    for (plan.attachments) |item| wl.attach(graph.nodes.slice(), item.root, wl.lane_ids[item.lane].items[item.row]);

    graph.watchlist = wl;
}

pub fn refill(graph: *Graph, frame: anytype) void {
    const wl = &(graph.watchlist orelse return);
    const rows = graph.nodes.slice();

    if (frame.input.ready_items.len != 0) {
        var arena = std.heap.ArenaAllocator.init(graph.scratch);

        defer arena.deinit();

        const plan = query(arena.allocator(), graph, .Refill, zx.columns.slice(@FieldType(Input, "ready_items"), frame.input.ready_items), 0) catch unreachable;

        for (plan.attachments) |item| {
            const id = wl.lane_ids[item.lane].items[item.row];

            if (wl.entries.items[id].state == .idle) wl.attach(rows, item.root, id);
        }
    }

    var count: usize = 0;

    while (count < frame.ready_batch.len) : (count += 1) {
        const entry = wl.entries.items[wl.popReady() orelse break];

        frame.ready_storage[count] = .{ .lane = @enumFromInt(@intFromEnum(entry.lane)), .row = entry.row };
        frame.ready_batch[count] = &frame.ready_storage[count];
    }

    frame.input.ready_items = frame.ready_batch[0..count];
}

pub fn appendLength(graph: *Graph, row: usize, target: u32) std.mem.Allocator.Error!void {
    const wl = &(graph.watchlist orelse return);
    const alloc = graph.pending.allocator;
    const id: u32 = @intCast(wl.entries.items.len);

    try wl.entries.append(alloc, .{ .lane = .length, .row = @intCast(row) });
    try wl.lane_ids[@intFromEnum(Watchlist.Lane.length)].append(alloc, id);

    var buf: [512]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buf);
    const plan = try query(scratch.allocator(), graph, .AppendLength, &.{}, target);

    if (plan.blocked_root) |root| wl.attach(graph.nodes.slice(), root, id) else wl.enqueue(id);
}
