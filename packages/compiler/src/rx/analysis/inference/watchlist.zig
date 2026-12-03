const std = @import("std");
const Nodes = @import("nodes.zig");
const Wake = @import("watchlist/wake.zig");
const Self = @This();
pub const no_watch: u32 = Nodes.no_watch;
pub const Lane = enum(u8) { non_null, sequence, length, index };
pub const State = enum(u8) { idle, waiting, ready, resolved };
pub const Entry = struct { lane: Lane, row: u32, next: u32 = no_watch, state: State = .idle };

entries: std.ArrayList(Entry) = .empty,
lane_ids: [4]std.ArrayList(u32) = .{ .empty, .empty, .empty, .empty },
ready_head: u32 = no_watch,
ready_tail: u32 = no_watch,
pub const wake = Wake.wake;
pub const enqueue = Wake.enqueue;
pub const onMerge = Wake.onMerge;

pub fn markResolved(self: *Self, lane: Lane, row: usize) void { Wake.markResolved(self, @intFromEnum(lane), row); }

pub fn attach(self: *Self, rows: Nodes.Storage.Slice, root: u32, id: u32) void {
    const entry = &self.entries.items[id];

    if (entry.state != .idle) return;

    entry.state, entry.next = .{ .waiting, no_watch };

    const heads, const tails = .{ rows.items(.watch_head), rows.items(.watch_tail) };

    if (heads[root] == no_watch) heads[root] = id else self.entries.items[tails[root]].next = id;

    tails[root] = id;
}

pub fn splice(self: *Self, rows: Nodes.Storage.Slice, parent: u32, child: u32) void {
    const heads, const tails = .{ rows.items(.watch_head), rows.items(.watch_tail) };
    const head = heads[child];

    if (parent == child or head == no_watch) return;
    if (heads[parent] == no_watch) heads[parent] = head else self.entries.items[tails[parent]].next = head;

    tails[parent] = tails[child];
    heads[child], tails[child] = .{ no_watch, no_watch };
}

pub fn popReady(self: *Self) ?u32 {
    const head = self.ready_head;

    if (head == no_watch) return null;

    const entry = &self.entries.items[head];

    self.ready_head = entry.next;

    if (self.ready_head == no_watch) self.ready_tail = no_watch;

    entry.next = no_watch;

    if (entry.state == .ready) entry.state = .idle;

    return head;
}
