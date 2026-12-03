const Nodes = @import("../nodes.zig");

pub fn wake(wl: anytype, rows: Nodes.Storage.Slice, node: u32) void {
    const heads = rows.items(.watch_head);
    var cur = heads[node];

    if (cur == Nodes.no_watch) return;

    heads[node], rows.items(.watch_tail)[node] = .{ Nodes.no_watch, Nodes.no_watch };

    while (cur != Nodes.no_watch) {
        const entry = &wl.entries.items[cur];
        const next = entry.next;

        entry.next = Nodes.no_watch;

        if (entry.state == .waiting) enqueue(wl, cur);

        cur = next;
    }
}

pub fn enqueue(wl: anytype, id: u32) void {
    const entry = &wl.entries.items[id];

    if (entry.state == .resolved or entry.state == .ready) return;

    entry.state, entry.next = .{ .ready, Nodes.no_watch };

    if (wl.ready_head == Nodes.no_watch) wl.ready_head = id else wl.entries.items[wl.ready_tail].next = id;

    wl.ready_tail = id;
}

pub fn onMerge(wl: anytype, rows: Nodes.Storage.Slice, parent: u32, child: u32, prev_p: Nodes.Kind, prev_c: Nodes.Kind, next: Nodes.Kind) void {
    if (parent != child and (next == .Unknown or (prev_p == .Sequence and prev_c == .Sequence and next == .Sequence))) {
        wl.splice(rows, parent, child);

        return;
    }

    if (prev_p == .Unknown or (prev_p == .Sequence and next != .Sequence)) wake(wl, rows, parent);
    if (parent != child and (prev_c == .Unknown or (prev_c == .Sequence and next != .Sequence))) wake(wl, rows, child);
}

pub fn markResolved(wl: anytype, lane_idx: usize, row: usize) void {
    const ids = wl.lane_ids[lane_idx].items;

    if (row < ids.len) wl.entries.items[ids[row]].state = .resolved;
}
