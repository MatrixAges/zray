const std = @import("std");
const kit2 = @import("kit2.zig");
const kit3 = @import("kit3.zig");
const kit4 = @import("kit4.zig");
const kit5 = @import("kit5.zig");
const fnv_init: u64 = 0xcbf29ce484222325;
const fnv_prime: u64 = 0x100000001b3;
const none_u32: u32 = std.math.maxInt(u32);

inline fn mix(x0: u64) u64 {
    var x = x0;
    x = (x ^ (x >> 30)) *% 0xbf58476d1ce4e5b9;
    x = (x ^ (x >> 27)) *% 0x94d049bb133111eb;

    return x ^ (x >> 31);
}

inline fn fold(acc: u64, x: u64) u64 {
    return (acc ^ x) *% fnv_prime;
}

const LinkNode = struct {
    prev: u32,
    next: u32,
    active: bool,
};

fn LinkedList(comptime T: type) type {
    return struct {
        const Self = @This();

        nodes: std.ArrayList(LinkNode) = .empty,
        values: std.ArrayList(?T) = .empty,
        free: std.ArrayList(u32) = .empty,
        head: u32 = none_u32,
        tail: u32 = none_u32,
        count: u64 = 0,
        fn deinit(self: *Self, allocator: std.mem.Allocator) void {
            self.nodes.deinit(allocator);
            self.values.deinit(allocator);
            self.free.deinit(allocator);
        }
        fn allocSlot(self: *Self, allocator: std.mem.Allocator, value: T) !u32 {
            if (self.free.pop()) |slot| {
                self.nodes.items[slot] = .{ .prev = none_u32, .next = none_u32, .active = true };
                self.values.items[slot] = value;

                return slot;
            }

            const slot: u32 = @intCast(self.nodes.items.len);

            try self.nodes.append(allocator, .{ .prev = none_u32, .next = none_u32, .active = true });
            try self.values.append(allocator, value);

            return slot;
        }
        fn unlink(self: *Self, slot: u32) void {
            const node = self.nodes.items[slot];

            if (node.prev == none_u32) {
                self.head = node.next;
            } else {
                self.nodes.items[node.prev].next = node.next;
            }

            if (node.next == none_u32) {
                self.tail = node.prev;
            } else {
                self.nodes.items[node.next].prev = node.prev;
            }

            self.nodes.items[slot].prev = none_u32;
            self.nodes.items[slot].next = none_u32;
        }
        fn linkHead(self: *Self, slot: u32) void {
            const old_head = self.head;

            self.nodes.items[slot].prev = none_u32;
            self.nodes.items[slot].next = old_head;

            if (old_head == none_u32) {
                self.tail = slot;
            } else {
                self.nodes.items[old_head].prev = slot;
            }

            self.head = slot;
        }
        fn linkTail(self: *Self, slot: u32) void {
            const old_tail = self.tail;

            self.nodes.items[slot].prev = old_tail;
            self.nodes.items[slot].next = none_u32;

            if (old_tail == none_u32) {
                self.head = slot;
            } else {
                self.nodes.items[old_tail].next = slot;
            }

            self.tail = slot;
        }
        fn pushBack(self: *Self, allocator: std.mem.Allocator, value: T) !u32 {
            const slot = try self.allocSlot(allocator, value);

            self.linkTail(slot);

            self.count += 1;

            return slot;
        }
        fn pushFront(self: *Self, allocator: std.mem.Allocator, value: T) !u32 {
            const slot = try self.allocSlot(allocator, value);

            self.linkHead(slot);

            self.count += 1;

            return slot;
        }
        fn moveToFront(self: *Self, slot: u32) void {
            if (slot >= self.nodes.items.len or !self.nodes.items[slot].active) return;
            if (self.head == slot) return;

            self.unlink(slot);
            self.linkHead(slot);
        }
        fn remove(self: *Self, allocator: std.mem.Allocator, slot: u32) !?T {
            if (slot >= self.nodes.items.len or !self.nodes.items[slot].active) return null;

            self.unlink(slot);

            const value = self.values.items[slot];

            self.values.items[slot] = null;
            self.nodes.items[slot].active = false;

            try self.free.append(allocator, slot);

            self.count -= 1;

            return value;
        }
    };
}

fn Deque(comptime T: type) type {
    return struct {
        const Self = @This();

        items: []?T = &.{},
        head: usize = 0,
        count: usize = 0,
        fn deinit(self: *Self, allocator: std.mem.Allocator) void {
            if (self.items.len > 0) allocator.free(self.items);
        }
        fn ensureCapacity(self: *Self, allocator: std.mem.Allocator) !void {
            if (self.count < self.items.len) return;

            const new_cap: usize = if (self.items.len == 0) 8 else self.items.len * 2;
            const new_items = try allocator.alloc(?T, new_cap);

            @memset(new_items, null);

            const mask = self.items.len -% 1;
            var i: usize = 0;

            while (i < self.count) : (i += 1) {
                new_items[i] = self.items[(self.head + i) & mask];
            }

            if (self.items.len > 0) allocator.free(self.items);

            self.items = new_items;
            self.head = 0;
        }
        fn pushBack(self: *Self, allocator: std.mem.Allocator, value: T) !void {
            try self.ensureCapacity(allocator);

            const mask = self.items.len - 1;

            self.items[(self.head + self.count) & mask] = value;

            self.count += 1;
        }
        fn pushFront(self: *Self, allocator: std.mem.Allocator, value: T) !void {
            try self.ensureCapacity(allocator);

            const mask = self.items.len - 1;

            self.head = (self.head -% 1) & mask;
            self.items[self.head] = value;
            self.count += 1;
        }

        fn popFront(self: *Self) ?T {
            if (self.count == 0) return null;

            const mask = self.items.len - 1;
            const value = self.items[self.head];

            self.items[self.head] = null;
            self.head = (self.head + 1) & mask;
            self.count -= 1;

            return value;
        }
        fn popBack(self: *Self) ?T {
            if (self.count == 0) return null;

            const mask = self.items.len - 1;
            self.count -= 1;
            const idx = (self.head + self.count) & mask;
            const value = self.items[idx];

            self.items[idx] = null;

            return value;
        }
        fn get(self: *const Self, idx: usize) ?T {
            if (idx >= self.count) return null;

            const mask = self.items.len - 1;

            return self.items[(self.head + idx) & mask];
        }
    };
}

const LruNode = struct {
    prev: u32,
    next: u32,
    entry_bytes: u64,
    active: bool,
};

fn LruCache(comptime K: type, comptime V: type) type {
    return struct {
        const Self = @This();

        index: std.AutoArrayHashMapUnmanaged(K, u32) = .empty,
        nodes: std.ArrayList(LruNode) = .empty,
        keys: std.ArrayList(?K) = .empty,
        values: std.ArrayList(?V) = .empty,
        free: std.ArrayList(u32) = .empty,
        head: u32 = none_u32,
        tail: u32 = none_u32,
        count: u64 = 0,
        bytes: u64 = 0,
        max_entries: u64,
        max_bytes: u64,
        evictions: u64 = 0,
        fn init(max_entries: u64, max_bytes: u64) Self {
            return .{
                .max_entries = max_entries,
                .max_bytes = max_bytes,
            };
        }
        fn deinit(self: *Self, allocator: std.mem.Allocator) void {
            self.index.deinit(allocator);
            self.nodes.deinit(allocator);
            self.keys.deinit(allocator);
            self.values.deinit(allocator);
            self.free.deinit(allocator);
        }

        fn unlink(self: *Self, slot: u32) void {
            const node = self.nodes.items[slot];

            if (node.prev == none_u32) {
                self.head = node.next;
            } else {
                self.nodes.items[node.prev].next = node.next;
            }

            if (node.next == none_u32) {
                self.tail = node.prev;
            } else {
                self.nodes.items[node.next].prev = node.prev;
            }

            self.nodes.items[slot].prev = none_u32;
            self.nodes.items[slot].next = none_u32;
        }
        fn linkHead(self: *Self, slot: u32) void {
            const old_head = self.head;

            self.nodes.items[slot].prev = none_u32;
            self.nodes.items[slot].next = old_head;

            if (old_head == none_u32) {
                self.tail = slot;
            } else {
                self.nodes.items[old_head].prev = slot;
            }

            self.head = slot;
        }

        fn get(self: *Self, key: K) ?V {
            const slot = self.index.get(key) orelse return null;

            if (self.head != slot) {
                self.unlink(slot);
                self.linkHead(slot);
            }

            return self.values.items[slot];
        }
        fn evictExcess(self: *Self, allocator: std.mem.Allocator) !void {
            while (self.tail != none_u32 and (self.count > self.max_entries or self.bytes > self.max_bytes)) {
                const ev_slot = self.tail;
                const ev_key = self.keys.items[ev_slot].?;

                self.unlink(ev_slot);

                self.bytes -= self.nodes.items[ev_slot].entry_bytes;
                self.nodes.items[ev_slot].entry_bytes = 0;
                self.nodes.items[ev_slot].active = false;
                self.keys.items[ev_slot] = null;
                self.values.items[ev_slot] = null;
                _ = self.index.swapRemove(ev_key);

                try self.free.append(allocator, ev_slot);

                self.count -= 1;
                self.evictions += 1;
            }
        }
        fn put(self: *Self, allocator: std.mem.Allocator, key: K, value: V, entry_bytes: u64) !bool {
            if (self.index.get(key)) |slot| {
                self.bytes = self.bytes - self.nodes.items[slot].entry_bytes + entry_bytes;
                self.nodes.items[slot].entry_bytes = entry_bytes;
                self.values.items[slot] = value;

                if (self.head != slot) {
                    self.unlink(slot);
                    self.linkHead(slot);
                }

                try self.evictExcess(allocator);

                return true;
            }

            const slot: u32 = if (self.free.pop()) |reused| blk: {
                self.nodes.items[reused] = .{
                    .prev = none_u32,
                    .next = none_u32,
                    .entry_bytes = entry_bytes,
                    .active = true,
                };

                self.keys.items[reused] = key;
                self.values.items[reused] = value;

                break :blk reused;
            } else blk: {
                const idx: u32 = @intCast(self.nodes.items.len);

                try self.nodes.append(allocator, .{
                    .prev = none_u32,
                    .next = none_u32,
                    .entry_bytes = entry_bytes,
                    .active = true,
                });

                try self.keys.append(allocator, key);
                try self.values.append(allocator, value);

                break :blk idx;
            };

            try self.index.put(allocator, key, slot);

            self.linkHead(slot);

            self.count += 1;
            self.bytes += entry_bytes;

            try self.evictExcess(allocator);

            return false;
        }
    };
}

const HeapEntry = struct {
    priority: f64,
    slot: u32,
};

fn HeapPopItem(comptime T: type) type {
    return struct {
        slot: u32,
        priority: f64,
        value: T,
    };
}

inline fn heapLess(a: HeapEntry, b: HeapEntry) bool {
    if (a.priority != b.priority) return a.priority < b.priority;

    return a.slot < b.slot;
}

fn MinHeap(comptime T: type) type {
    return struct {
        const Self = @This();

        entries: std.ArrayList(HeapEntry) = .empty,
        pos_by_slot: std.ArrayList(u32) = .empty,
        values: std.ArrayList(?T) = .empty,
        free: std.ArrayList(u32) = .empty,
        fn deinit(self: *Self, allocator: std.mem.Allocator) void {
            self.entries.deinit(allocator);
            self.pos_by_slot.deinit(allocator);
            self.values.deinit(allocator);
            self.free.deinit(allocator);
        }
        fn siftUp(self: *Self, start: usize) void {
            var pos = start;
            const item = self.entries.items[pos];

            while (pos > 0) {
                const parent = (pos - 1) >> 2;
                const p_item = self.entries.items[parent];

                if (!heapLess(item, p_item)) break;

                self.entries.items[pos] = p_item;
                self.pos_by_slot.items[p_item.slot] = @intCast(pos);
                pos = parent;
            }

            self.entries.items[pos] = item;
            self.pos_by_slot.items[item.slot] = @intCast(pos);
        }
        fn siftDown(self: *Self, start: usize) void {
            const len = self.entries.items.len;
            var pos = start;
            const item = self.entries.items[pos];

            while (true) {
                const base = (pos << 2) + 1;

                if (base >= len) break;

                var best = base;
                var best_item = self.entries.items[base];
                const end = @min(base + 4, len);
                var c = base + 1;

                while (c < end) : (c += 1) {
                    const cand = self.entries.items[c];

                    if (heapLess(cand, best_item)) {
                        best = c;
                        best_item = cand;
                    }
                }

                if (!heapLess(best_item, item)) break;

                self.entries.items[pos] = best_item;
                self.pos_by_slot.items[best_item.slot] = @intCast(pos);
                pos = best;
            }

            self.entries.items[pos] = item;
            self.pos_by_slot.items[item.slot] = @intCast(pos);
        }

        fn push(self: *Self, allocator: std.mem.Allocator, priority: f64, value: T) !u32 {
            const slot: u32 = if (self.free.pop()) |reused| blk: {
                self.values.items[reused] = value;

                break :blk reused;
            } else blk: {
                const idx: u32 = @intCast(self.values.items.len);

                try self.values.append(allocator, value);
                try self.pos_by_slot.append(allocator, none_u32);

                break :blk idx;
            };

            const pos = self.entries.items.len;

            try self.entries.append(allocator, .{ .priority = priority, .slot = slot });

            self.pos_by_slot.items[slot] = @intCast(pos);

            self.siftUp(pos);

            return slot;
        }
        fn pop(self: *Self, allocator: std.mem.Allocator) !?HeapPopItem(T) {
            if (self.entries.items.len == 0) return null;

            const root = self.entries.items[0];
            const val = self.values.items[root.slot].?;

            self.values.items[root.slot] = null;
            self.pos_by_slot.items[root.slot] = none_u32;

            try self.free.append(allocator, root.slot);

            const last = self.entries.pop().?;

            if (self.entries.items.len > 0) {
                self.entries.items[0] = last;
                self.pos_by_slot.items[last.slot] = 0;

                self.siftDown(0);
            }

            return .{ .slot = root.slot, .priority = root.priority, .value = val };
        }
        fn updatePriority(self: *Self, slot: u32, new_priority: f64) void {
            if (slot >= self.pos_by_slot.items.len) return;

            const pos = self.pos_by_slot.items[slot];

            if (pos == none_u32) return;

            const old_priority = self.entries.items[pos].priority;

            self.entries.items[pos].priority = new_priority;

            if (new_priority < old_priority) {
                self.siftUp(pos);
            } else if (new_priority > old_priority) {
                self.siftDown(pos);
            }
        }
    };
}

fn rowLinkedListChurn(allocator: std.mem.Allocator) !u64 {
    const n_ops: u64 = 120000;
    const slots_cap: usize = 1024;
    var active_slots: std.ArrayList(u32) = .empty;

    defer active_slots.deinit(allocator);

    var list: LinkedList(u64) = .{};

    defer list.deinit(allocator);

    var acc: u64 = fnv_init;
    var i: u64 = 0;

    while (i < n_ops) : (i += 1) {
        const r = mix(i +% 0x9e3779b97f4a7c15);
        const op = r & 3;

        if (active_slots.items.len < 256 or (op < 2 and active_slots.items.len < slots_cap)) {
            const val = r >> 8;

            const slot = if ((r & 1) == 0)
                try list.pushBack(allocator, val)
            else
                try list.pushFront(allocator, val);
            try active_slots.append(allocator, slot);

            acc = fold(acc, slot);
        } else if (op == 2) {
            const idx: usize = @intCast((r >> 16) % active_slots.items.len);
            const slot = active_slots.items[idx];

            list.moveToFront(slot);

            acc = fold(acc, slot);
        } else {
            const idx: usize = @intCast((r >> 16) % active_slots.items.len);
            const slot = active_slots.items[idx];
            const last = active_slots.items[active_slots.items.len - 1];
            active_slots.items[idx] = last;
            _ = active_slots.pop();
            const removed = try list.remove(allocator, slot);
            acc = fold(acc, removed orelse 0);
        }
    }

    var cur = list.head;

    while (cur != none_u32) {
        if (list.values.items[cur]) |v| acc = fold(acc, v);

        cur = list.nodes.items[cur].next;
    }

    return fold(acc, list.count);
}

fn rowDequeWindow(allocator: std.mem.Allocator) !u64 {
    const n_ops: u64 = 200000;
    const win: usize = 512;
    var dq: Deque(u64) = .{};

    defer dq.deinit(allocator);

    var acc: u64 = fnv_init;
    var i: u64 = 0;

    while (i < n_ops) : (i += 1) {
        const r = mix(i +% 0x517cc1b727220a95);

        if (dq.count < win) {
            if ((r & 1) == 0) {
                try dq.pushBack(allocator, r);
            } else {
                try dq.pushFront(allocator, r);
            }
        } else {
            const popped = if ((r & 2) == 0) dq.popFront() else dq.popBack();

            acc = fold(acc, popped orelse 0);

            if ((r & 1) == 0) {
                try dq.pushBack(allocator, r);
            } else {
                try dq.pushFront(allocator, r);
            }
        }

        if ((i & 15) == 0 and dq.count > 0) {
            const g = dq.get(@intCast((r >> 20) % dq.count));

            acc = fold(acc, g orelse 0);
        }
    }

    var idx: usize = 0;

    while (idx < dq.count) : (idx += 1) {
        if (dq.get(idx)) |v| acc = fold(acc, v);
    }

    return fold(acc, dq.count);
}

fn rowLruDualBound(allocator: std.mem.Allocator) !u64 {
    const n_ops: u64 = 120000;
    var cache = LruCache(u64, u64).init(1024, 16384);

    defer cache.deinit(allocator);

    var acc: u64 = fnv_init;
    var i: u64 = 0;

    while (i < n_ops) : (i += 1) {
        const r = mix(i +% 0x2545f4914f6cdd1d);
        const key = if ((r % 10) < 7) (r & 511) else ((r >> 12) & 4095);

        if ((r & 3) == 0) {
            const eb = 8 + ((r >> 24) & 31);
            const replaced = try cache.put(allocator, key, r, eb);

            acc = fold(acc, if (replaced) 1 else 0);
        } else if (cache.get(key)) |hit| {
            acc = fold(acc, hit);
        } else {
            const eb = 8 + ((r >> 24) & 31);

            _ = try cache.put(allocator, key, r ^ key, eb);
            acc = fold(acc, key);
        }
    }

    var cur = cache.head;

    while (cur != none_u32) {
        const k = cache.keys.items[cur].?;
        const v = cache.values.items[cur].?;
        acc = fold(acc, k ^ v);
        cur = cache.nodes.items[cur].next;
    }

    acc = fold(acc, cache.count);
    acc = fold(acc, cache.bytes);

    return fold(acc, cache.evictions);
}

fn rowHeapD4Update(allocator: std.mem.Allocator) !u64 {
    const n_items: usize = 4096;
    const n_updates: u64 = 120000;
    var heap: MinHeap(u64) = .{};

    defer heap.deinit(allocator);

    var slots: std.ArrayList(u32) = .empty;

    defer slots.deinit(allocator);

    var acc: u64 = fnv_init;
    var init_i: u64 = 0;

    while (init_i < n_items) : (init_i += 1) {
        const r = mix(init_i +% 0x94d049bb133111eb);
        const prio: f64 = @floatFromInt(r & 1048575);
        const slot = try heap.push(allocator, prio, r);

        try slots.append(allocator, slot);
    }

    var i: u64 = 0;

    while (i < n_updates) : (i += 1) {
        const r = mix(i +% 0xbf58476d1ce4e5b9);
        const idx: usize = @intCast((r >> 16) % n_items);
        const new_prio: f64 = @floatFromInt(r & 1048575);

        heap.updatePriority(slots.items[idx], new_prio);

        if ((i & 31) == 0) {
            const top = (try heap.pop(allocator)).?;
            acc = fold(acc, @as(u64, top.slot) ^ top.value);
            const new_slot = try heap.push(allocator, new_prio + 1.0, r);

            slots.items[idx] = new_slot;
        }
    }

    while (try heap.pop(allocator)) |item| {
        acc = fold(acc, @as(u64, item.slot) ^ item.value);
    }

    return acc;
}

fn nowNs(io: std.Io) u64 {
    const ts = std.Io.Timestamp.now(io, .awake).nanoseconds;

    return if (ts > 0) @intCast(ts) else 0;
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const args = try init.minimal.args.toSlice(allocator);

    if (args.len < 2) return error.MissingRowName;

    const name = args[1];
    var ck: u64 = 0;
    var times: [5]u64 = undefined;

    if (std.mem.eql(u8, name, "linked_list_churn")) {
        ck = try rowLinkedListChurn(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try rowLinkedListChurn(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "deque_window")) {
        ck = try rowDequeWindow(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try rowDequeWindow(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "lru_dual_bound")) {
        ck = try rowLruDualBound(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try rowLruDualBound(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "heap_d4_update")) {
        ck = try rowHeapD4Update(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try rowHeapD4Update(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "circular_buffer_ring")) {
        ck = try kit2.rowCircularBufferRing(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit2.rowCircularBufferRing(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "linked_hash_map_order")) {
        ck = try kit2.rowLinkedHashMapOrder(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit2.rowLinkedHashMapOrder(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "top_k_stream")) {
        ck = try kit2.rowTopKStream(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit2.rowTopKStream(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "multi_map_chains")) {
        ck = try kit2.rowMultiMapChains(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit2.rowMultiMapChains(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "multi_set_ops")) {
        ck = try kit2.rowMultiSetOps(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit2.rowMultiSetOps(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "bi_map_churn")) {
        ck = try kit2.rowBiMapChurn(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit2.rowBiMapChurn(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "disjoint_set_uf")) {
        ck = try kit2.rowDisjointSetUf(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit2.rowDisjointSetUf(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "sparse_set_ops")) {
        ck = try kit2.rowSparseSetOps(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit2.rowSparseSetOps(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "sparse_map_ops")) {
        ck = try kit2.rowSparseMapOps(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit2.rowSparseMapOps(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "bit_vector_rank_select")) {
        ck = try kit2.rowBitVectorRankSelect(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit2.rowBitVectorRankSelect(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "bloom_filter_blocked")) {
        ck = try kit2.rowBloomFilterBlocked(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit2.rowBloomFilterBlocked(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "ordered_map_btree")) {
        ck = try kit3.rowOrderedMapBtree(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit3.rowOrderedMapBtree(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "ordered_set_rank")) {
        ck = try kit3.rowOrderedSetRank(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit3.rowOrderedSetRank(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "skip_list_ordered")) {
        ck = try kit3.rowSkipListOrdered(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit3.rowSkipListOrdered(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "fenwick_prefix")) {
        ck = try kit3.rowFenwickPrefix(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit3.rowFenwickPrefix(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "segment_tree_lazy")) {
        ck = try kit3.rowSegmentTreeLazy(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit3.rowSegmentTreeLazy(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "matrix_ikj_mul")) {
        ck = try kit3.rowMatrixIkjMul(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit3.rowMatrixIkjMul(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "trie_radix_prefix")) {
        ck = try kit4.rowTrieRadixPrefix(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit4.rowTrieRadixPrefix(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "trie_map_lookup")) {
        ck = try kit4.rowTrieMapLookup(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit4.rowTrieMapLookup(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "suffix_array_lcp")) {
        ck = try kit4.rowSuffixArrayLcp(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit4.rowSuffixArrayLcp(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "inverted_index_gallop")) {
        ck = try kit4.rowInvertedIndexGallop(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit4.rowInvertedIndexGallop(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "symspell_lookup")) {
        ck = try kit4.rowSymspellLookup(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit4.rowSymspellLookup(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "fuzzy_map_myers")) {
        ck = try kit4.rowFuzzyMapMyers(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit4.rowFuzzyMapMyers(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "interval_tree_stab")) {
        ck = try kit4.rowIntervalTreeStab(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit4.rowIntervalTreeStab(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "kd_tree_knn")) {
        ck = try kit4.rowKdTreeKnn(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit4.rowKdTreeKnn(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "bk_tree_hamming")) {
        ck = try kit4.rowBkTreeHamming(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit4.rowBkTreeHamming(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "vp_tree_metric")) {
        ck = try kit4.rowVpTreeMetric(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit4.rowVpTreeMetric(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "graph_csr_algos")) {
        ck = try kit5.rowGraphCsrAlgos(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit5.rowGraphCsrAlgos(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "persistent_map_hamt")) {
        ck = try kit5.rowPersistentMapHamt(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit5.rowPersistentMapHamt(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "persistent_set_hamt")) {
        ck = try kit5.rowPersistentSetHamt(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit5.rowPersistentSetHamt(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "persistent_vec_trie")) {
        ck = try kit5.rowPersistentVecTrie(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit5.rowPersistentVecTrie(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "persistent_stack_share")) {
        ck = try kit5.rowPersistentStackShare(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit5.rowPersistentStackShare(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else if (std.mem.eql(u8, name, "history_time_travel")) {
        ck = try kit5.rowHistoryTimeTravel(allocator);

        for (&times) |*slot| {
            const t0 = nowNs(init.io);

            ck = try kit5.rowHistoryTimeTravel(allocator);

            const t1 = nowNs(init.io);

            slot.* = if (t1 > t0) t1 - t0 else 1;
        }
    } else {
        return error.UnknownRow;
    }

    std.mem.sort(u64, &times, {}, std.sort.asc(u64));

    var stdout_buf: [256]u8 = undefined;
    var stdout_file = std.Io.File.Writer.initStreaming(.stdout(), init.io, &stdout_buf);

    try stdout_file.interface.print("ROW {s} {d} {d} {d}\n", .{ name, ck, times[2], times[0] });
    try stdout_file.interface.flush();
}
