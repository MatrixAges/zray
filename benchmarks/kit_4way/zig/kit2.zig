const std = @import("std");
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

pub fn rowCircularBufferRing(allocator: std.mem.Allocator) !u64 {
    const cap: usize = 512;
    const items = try allocator.alloc(?u64, cap);

    defer allocator.free(items);

    @memset(items, null);

    var head: usize = 0;
    var count: usize = 0;
    var acc: u64 = fnv_init;
    var i: u64 = 0;

    while (i < 200000) : (i += 1) {
        const r = mix(i +% 0x9e3779b97f4a7c15);

        if ((r & 7) == 0) {
            if (count > 0) {
                const popped = items[head];

                items[head] = null;
                head = (head + 1) % cap;
                count -= 1;

                if (popped) |v| acc = fold(acc, v);
            }
        } else {
            if (count == cap) {
                const evicted = items[head];
                items[head] = r;
                head = (head + 1) % cap;

                if (evicted) |v| acc = fold(acc, v);
            } else {
                items[(head + count) % cap] = r;

                count += 1;
            }
        }

        if ((i & 31) == 0 and count > 0) {
            const idx: usize = @intCast((r >> 20) % count);
            acc = fold(acc, items[(head + idx) % cap] orelse 0);
        }
    }

    var j: usize = 0;

    while (j < count) : (j += 1) {
        if (items[(head + j) % cap]) |v| acc = fold(acc, v);
    }

    return fold(acc, count);
}

const LhmNode = struct {
    prev: u32,
    next: u32,
    active: bool,
};

const LinkedHashMapU64 = struct {
    index: std.AutoArrayHashMapUnmanaged(u64, u32) = .empty,
    nodes: std.ArrayList(LhmNode) = .empty,
    keys: std.ArrayList(?u64) = .empty,
    values: std.ArrayList(?u64) = .empty,
    free: std.ArrayList(u32) = .empty,
    head: u32 = none_u32,
    tail: u32 = none_u32,
    count: u64 = 0,
    fn deinit(self: *LinkedHashMapU64, allocator: std.mem.Allocator) void {
        self.index.deinit(allocator);
        self.nodes.deinit(allocator);
        self.keys.deinit(allocator);
        self.values.deinit(allocator);
        self.free.deinit(allocator);
    }
    fn unlink(self: *LinkedHashMapU64, slot: u32) void {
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

    fn linkTail(self: *LinkedHashMapU64, slot: u32) void {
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
    fn set(self: *LinkedHashMapU64, allocator: std.mem.Allocator, key: u64, value: u64) !?u64 {
        if (self.index.get(key)) |slot| {
            const old = self.values.items[slot];

            self.values.items[slot] = value;

            return old;
        }

        const slot: u32 = if (self.free.pop()) |reused| blk: {
            self.nodes.items[reused] = .{ .prev = none_u32, .next = none_u32, .active = true };
            self.keys.items[reused] = key;
            self.values.items[reused] = value;

            break :blk reused;
        } else blk: {
            const idx: u32 = @intCast(self.nodes.items.len);

            try self.nodes.append(allocator, .{ .prev = none_u32, .next = none_u32, .active = true });
            try self.keys.append(allocator, key);
            try self.values.append(allocator, value);

            break :blk idx;
        };

        self.linkTail(slot);

        try self.index.put(allocator, key, slot);

        self.count += 1;

        return null;
    }
    fn deleteKey(self: *LinkedHashMapU64, allocator: std.mem.Allocator, key: u64) !?u64 {
        const slot = self.index.get(key) orelse return null;
        const out = self.values.items[slot];

        self.unlink(slot);

        self.keys.items[slot] = null;
        self.values.items[slot] = null;
        self.nodes.items[slot] = .{ .prev = none_u32, .next = none_u32, .active = false };
        _ = self.index.swapRemove(key);
        self.count -= 1;

        try self.free.append(allocator, slot);

        return out;
    }
    fn popSlot(self: *LinkedHashMapU64, allocator: std.mem.Allocator, slot: u32) !?[2]u64 {
        if (slot == none_u32) return null;

        const key = self.keys.items[slot] orelse return null;
        const val = (try self.deleteKey(allocator, key)) orelse return null;

        return .{ key, val };
    }
};

pub fn rowLinkedHashMapOrder(allocator: std.mem.Allocator) !u64 {
    var map: LinkedHashMapU64 = .{};

    defer map.deinit(allocator);

    var acc: u64 = fnv_init;
    var i: u64 = 0;

    while (i < 100000) : (i += 1) {
        const r = mix(i +% 0x2545f4914f6cdd1d);
        const key = (r >> 8) & 1023;
        const op = r & 15;

        if (op < 7) {
            if (try map.set(allocator, key, r)) |prev| acc = fold(acc, prev);
        } else if (op < 11) {
            if (map.index.get(key)) |slot| {
                if (map.values.items[slot]) |hit| acc = fold(acc, hit);
            }
        } else if (op < 13) {
            if (try map.deleteKey(allocator, key)) |del| acc = fold(acc, del);
        } else if (op == 13) {
            if (try map.popSlot(allocator, map.head)) |pair| acc = fold(acc, pair[0] ^ pair[1]);
        } else {
            if (try map.popSlot(allocator, map.tail)) |pair| acc = fold(acc, pair[0] ^ pair[1]);
        }
    }

    var cur = map.head;

    while (cur != none_u32) {
        const k = map.keys.items[cur].?;
        const v = map.values.items[cur].?;
        acc = fold(acc, k ^ v);
        cur = map.nodes.items[cur].next;
    }

    return fold(acc, map.count);
}

const TopKEntry = struct {
    score: f64,
    seq: u64,
    slot: u32,
};

inline fn tkIsWorse(a: TopKEntry, b: TopKEntry) bool {
    return if (a.score != b.score) a.score < b.score else a.seq > b.seq;
}

fn tkDescBefore(_: void, a: TopKEntry, b: TopKEntry) bool {
    if (a.score != b.score) return a.score > b.score;

    return a.seq < b.seq;
}

pub fn rowTopKStream(allocator: std.mem.Allocator) !u64 {
    const k: usize = 64;
    var entries: std.ArrayList(TopKEntry) = .empty;

    defer entries.deinit(allocator);

    var values: std.ArrayList(u64) = .empty;

    defer values.deinit(allocator);

    try entries.ensureTotalCapacity(allocator, k);
    try values.ensureTotalCapacity(allocator, k);

    var next_seq: u64 = 0;
    var accepted: u64 = 0;
    var acc: u64 = fnv_init;
    var i: u64 = 0;

    while (i < 200000) : (i += 1) {
        const r = mix(i +% 0x94d049bb133111eb);
        const score: f64 = @floatFromInt((r & 1023) + (i >> 10));
        const seq = next_seq;

        next_seq += 1;

        if (entries.items.len < k) {
            var pos = entries.items.len;
            const slot: u32 = @intCast(values.items.len);

            values.appendAssumeCapacity(r);
            entries.appendAssumeCapacity(.{ .score = score, .seq = seq, .slot = slot });

            while (pos > 0) {
                const parent = (pos - 1) >> 1;

                if (tkIsWorse(entries.items[pos], entries.items[parent])) {
                    const tmp = entries.items[pos];

                    entries.items[pos] = entries.items[parent];
                    entries.items[parent] = tmp;
                    pos = parent;
                } else {
                    break;
                }
            }

            accepted += 1;
        } else if (score > entries.items[0].score) {
            const root_slot = entries.items[0].slot;
            entries.items[0] = .{ .score = score, .seq = seq, .slot = root_slot };
            values.items[root_slot] = r;

            var pos: usize = 0;
            const len = entries.items.len;

            while (true) {
                const left = (pos << 1) + 1;

                if (left >= len) break;

                var pick = left;
                const right = left + 1;

                if (right < len and tkIsWorse(entries.items[right], entries.items[left])) {
                    pick = right;
                }

                if (tkIsWorse(entries.items[pick], entries.items[pos])) {
                    const tmp = entries.items[pos];

                    entries.items[pos] = entries.items[pick];
                    entries.items[pick] = tmp;
                    pos = pick;
                } else {
                    break;
                }
            }

            accepted += 1;
        }
    }

    acc = fold(acc, accepted);

    std.mem.sort(TopKEntry, entries.items, {}, tkDescBefore);

    for (entries.items) |e| {
        const score_u64: u64 = @intFromFloat(e.score);

        acc = fold(acc, score_u64);
        acc = fold(acc, values.items[e.slot]);
    }

    return fold(acc, entries.items.len);
}

const KeySpan = struct {
    head: u32,
    tail: u32,
    count: u32,
};

pub fn rowMultiMapChains(allocator: std.mem.Allocator) !u64 {
    var spans: std.AutoArrayHashMapUnmanaged(u64, KeySpan) = .empty;

    defer spans.deinit(allocator);

    var next_slot: std.ArrayList(u32) = .empty;

    defer next_slot.deinit(allocator);

    var values: std.ArrayList(u64) = .empty;

    defer values.deinit(allocator);

    var free: std.ArrayList(u32) = .empty;

    defer free.deinit(allocator);

    var total: u64 = 0;
    var acc: u64 = fnv_init;
    var i: u64 = 0;

    while (i < 120000) : (i += 1) {
        const r = mix(i +% 0xbf58476d1ce4e5b9);
        const key = (r >> 8) & 1023;
        const op = r & 7;

        if (op < 5) {
            const slot: u32 = if (free.pop()) |reused| blk: {
                next_slot.items[reused] = none_u32;
                values.items[reused] = r;

                break :blk reused;
            } else blk: {
                const idx: u32 = @intCast(next_slot.items.len);

                try next_slot.append(allocator, none_u32);
                try values.append(allocator, r);

                break :blk idx;
            };

            if (spans.getPtr(key)) |sp| {
                next_slot.items[sp.tail] = slot;
                sp.tail = slot;
                sp.count += 1;
            } else {
                try spans.put(allocator, key, .{ .head = slot, .tail = slot, .count = 1 });
            }

            total += 1;
        } else if (op < 7) {
            const cnt: u64 = if (spans.get(key)) |sp| sp.count else 0;
            acc = fold(acc, cnt);
        } else {
            if (spans.fetchSwapRemove(key)) |kv| {
                var cur = kv.value.head;

                while (cur != none_u32) {
                    const nxt = next_slot.items[cur];

                    values.items[cur] = 0;
                    next_slot.items[cur] = none_u32;

                    try free.append(allocator, cur);

                    cur = nxt;
                }

                total -|= kv.value.count;
                acc = fold(acc, kv.value.count);
            } else {
                acc = fold(acc, 0);
            }
        }
    }

    var k: u64 = 0;

    while (k < 1024) : (k += 16) {
        if (spans.get(k)) |sp| {
            var cur = sp.head;

            while (cur != none_u32) {
                acc = fold(acc, values.items[cur]);
                cur = next_slot.items[cur];
            }
        }
    }

    return fold(acc, total);
}

const MultiSetU64 = struct {
    counts: std.AutoArrayHashMapUnmanaged(u64, u64) = .empty,
    total: u64 = 0,
    fn deinit(self: *MultiSetU64, allocator: std.mem.Allocator) void {
        self.counts.deinit(allocator);
    }
    fn countOf(self: *const MultiSetU64, key: u64) u64 {
        return self.counts.get(key) orelse 0;
    }
    fn addCount(self: *MultiSetU64, allocator: std.mem.Allocator, key: u64, delta: u64) !u64 {
        const cur = self.countOf(key);

        if (delta == 0) return cur;

        const next = cur + delta;

        try self.counts.put(allocator, key, next);

        self.total += delta;

        return next;
    }
    fn removeCount(self: *MultiSetU64, key: u64, delta: u64) u64 {
        const cur = self.countOf(key);

        if (cur == 0 or delta == 0) return cur;

        const rem = @min(delta, cur);
        const next = cur - rem;

        if (next == 0) {
            _ = self.counts.swapRemove(key);
        } else {
            self.counts.putAssumeCapacity(key, next);
        }

        self.total -|= rem;

        return next;
    }
};

pub fn rowMultiSetOps(allocator: std.mem.Allocator) !u64 {
    var a: MultiSetU64 = .{};

    defer a.deinit(allocator);

    var b: MultiSetU64 = .{};

    defer b.deinit(allocator);

    var acc: u64 = fnv_init;
    var i: u64 = 0;

    while (i < 120000) : (i += 1) {
        const r = mix(i +% 0x517cc1b727220a95);
        const key = (r >> 8) & 1023;
        const delta = 1 + ((r >> 20) & 7);
        const op = r & 7;

        if (op < 3) {
            acc = fold(acc, try a.addCount(allocator, key, delta));
        } else if (op < 6) {
            acc = fold(acc, try b.addCount(allocator, key, delta));
        } else if (op == 6) {
            acc = fold(acc, a.removeCount(key, delta));
        } else {
            acc = fold(acc, b.removeCount(key, delta));
        }
    }

    var merged: MultiSetU64 = .{};

    defer merged.deinit(allocator);

    var common: MultiSetU64 = .{};

    defer common.deinit(allocator);

    var only_a: MultiSetU64 = .{};

    defer only_a.deinit(allocator);

    var ait = a.counts.iterator();

    while (ait.next()) |e| {
        const k = e.key_ptr.*;
        const av = e.value_ptr.*;
        const bv = b.countOf(k);
        const best = @max(av, bv);

        if (best > 0) _ = try merged.addCount(allocator, k, best);
        if (bv > 0) _ = try common.addCount(allocator, k, @min(av, bv));
        if (av > bv) _ = try only_a.addCount(allocator, k, av - bv);
    }

    var bit = b.counts.iterator();

    while (bit.next()) |e| {
        const k = e.key_ptr.*;

        if (!a.counts.contains(k)) {
            const bv = e.value_ptr.*;

            if (bv > 0) _ = try merged.addCount(allocator, k, bv);
        }
    }

    acc = fold(acc, merged.total);
    acc = fold(acc, common.total);
    acc = fold(acc, only_a.total);

    var k: u64 = 0;

    while (k < 1024) : (k += 8) {
        acc = fold(acc, merged.countOf(k));
        acc = fold(acc, common.countOf(k));
        acc = fold(acc, only_a.countOf(k));
    }

    return acc;
}

pub fn rowBiMapChurn(allocator: std.mem.Allocator) !u64 {
    var forward: std.AutoArrayHashMapUnmanaged(u64, u64) = .empty;

    defer forward.deinit(allocator);

    var inverse: std.AutoArrayHashMapUnmanaged(u64, u64) = .empty;

    defer inverse.deinit(allocator);

    var acc: u64 = fnv_init;
    var i: u64 = 0;

    while (i < 100000) : (i += 1) {
        const r = mix(i +% 0x2545f4914f6cdd1d);
        const left = (r >> 8) & 1023;
        const right = ((r >> 20) & 1023) + 10000;
        const op = r & 7;

        if (op < 4) {
            if (forward.get(left)) |old_r| _ = inverse.swapRemove(old_r);
            if (inverse.get(right)) |old_l| _ = forward.swapRemove(old_l);
            try forward.put(allocator, left, right);
            try inverse.put(allocator, right, left);
        } else if (op == 4) {
            if (forward.get(left)) |v| acc = fold(acc, v);
        } else if (op == 5) {
            if (inverse.get(right)) |v| acc = fold(acc, v);
        } else if (op == 6) {
            if (forward.fetchSwapRemove(left)) |kv| {
                _ = inverse.swapRemove(kv.value);
                acc = fold(acc, kv.value);
            }
        } else {
            if (inverse.fetchSwapRemove(right)) |kv| {
                _ = forward.swapRemove(kv.value);
                acc = fold(acc, kv.value);
            }
        }
    }

    var live: u64 = 0;
    var k: u64 = 0;

    while (k < 1024) : (k += 1) {
        if (forward.get(k)) |v| {
            live += 1;
            acc = fold(acc, (k << 16) ^ v);
        }
    }

    acc = fold(acc, forward.count());
    acc = fold(acc, inverse.count());

    return fold(acc, live);
}

fn dsFind(parent: []u32, x: u32) u32 {
    var cur = x;

    while (parent[cur] != cur) {
        const p = parent[cur];
        const gp = parent[p];
        parent[cur] = gp;
        cur = gp;
    }

    return cur;
}

pub fn rowDisjointSetUf(allocator: std.mem.Allocator) !u64 {
    const n: usize = 16384;
    const parent = try allocator.alloc(u32, n);

    defer allocator.free(parent);

    const sizes = try allocator.alloc(u32, n);

    defer allocator.free(sizes);

    for (0..n) |idx| {
        parent[idx] = @intCast(idx);
        sizes[idx] = 1;
    }

    var merges: u64 = 0;
    var acc: u64 = fnv_init;
    var i: u64 = 0;

    while (i < 200000) : (i += 1) {
        const r = mix(i +% 0x9e3779b97f4a7c15);
        const a: u32 = @truncate(r & 16383);
        const b: u32 = @truncate((r >> 16) & 16383);
        const op = (r >> 32) & 15;

        if (op == 0) {
            const ra = dsFind(parent, a);
            const rb = dsFind(parent, b);

            if (ra != rb) {
                if (sizes[ra] < sizes[rb]) {
                    parent[ra] = rb;
                    sizes[rb] += sizes[ra];
                } else {
                    parent[rb] = ra;
                    sizes[ra] += sizes[rb];
                }

                merges += 1;
            }
        } else if (op < 9) {
            if (dsFind(parent, a) == dsFind(parent, b)) acc = fold(acc, a);
        } else {
            acc = fold(acc, sizes[dsFind(parent, a)]);
        }
    }

    acc = fold(acc, merges);

    var roots: u64 = 0;

    for (0..n) |x| {
        const node: u32 = @intCast(x);

        if (dsFind(parent, node) == node) {
            roots += 1;
            acc = fold(acc, sizes[dsFind(parent, node)]);
        }
    }

    return fold(acc, roots);
}

pub fn rowSparseSetOps(allocator: std.mem.Allocator) !u64 {
    const cap: usize = 8192;
    const dense = try allocator.alloc(u32, cap);

    defer allocator.free(dense);

    const sparse = try allocator.alloc(u32, cap);

    defer allocator.free(sparse);

    @memset(sparse, none_u32);

    var count: usize = 0;
    var cursor: usize = 0;
    var acc: u64 = fnv_init;
    var i: u64 = 0;

    while (i < 200000) : (i += 1) {
        const r = mix(i +% 0x94d049bb133111eb);
        const val: u32 = @truncate((r >> 8) & 8191);

        if ((i & 16383) == 0 and i != 0) {
            count = 0;
            cursor = 0;
            acc = fold(acc, i);
        } else {
            const op = r & 7;
            const pos = sparse[val];
            const present = pos < count and dense[pos] == val;

            if (op < 4) {
                if (!present) {
                    dense[count] = val;
                    sparse[val] = @intCast(count);
                    count += 1;
                    acc = fold(acc, val);
                }
            } else if (op < 6) {
                if (present) acc = fold(acc, val);
            } else if (op == 6) {
                if (present) {
                    const last_pos = count - 1;
                    const last_val = dense[last_pos];
                    dense[pos] = last_val;
                    sparse[last_val] = pos;
                    count = last_pos;

                    if (cursor > count) cursor = count;

                    acc = fold(acc, val);
                }
            } else {
                if (cursor < count) {
                    acc = fold(acc, dense[cursor]);
                    cursor += 1;
                }
            }
        }
    }

    for (dense[0..count]) |v| acc = fold(acc, v);

    return fold(acc, count);
}

pub fn rowSparseMapOps(allocator: std.mem.Allocator) !u64 {
    const cap: usize = 8192;
    const dense = try allocator.alloc(u32, cap);

    defer allocator.free(dense);

    const sparse = try allocator.alloc(u32, cap);

    defer allocator.free(sparse);

    const values = try allocator.alloc(?u64, cap);

    defer allocator.free(values);

    @memset(sparse, none_u32);
    @memset(values, null);

    var count: usize = 0;
    var acc: u64 = fnv_init;
    var i: u64 = 0;

    while (i < 200000) : (i += 1) {
        const r = mix(i +% 0xbf58476d1ce4e5b9);
        const key: u32 = @truncate((r >> 8) & 8191);

        if ((i & 16383) == 0 and i != 0) {
            @memset(values[0..count], null);

            count = 0;
            acc = fold(acc, i);
        } else {
            const op = r & 7;
            const pos = sparse[key];
            const present = pos < count and dense[pos] == key;

            if (op < 4) {
                if (present) {
                    values[pos] = r;
                    acc = fold(acc, key);
                } else {
                    dense[count] = key;
                    sparse[key] = @intCast(count);
                    values[count] = r;
                    count += 1;
                }
            } else if (op < 7) {
                if (present) {
                    if (values[pos]) |v| acc = fold(acc, v);
                }
            } else {
                if (present) {
                    const rem = values[pos];
                    const last_pos = count - 1;

                    if (pos != last_pos) {
                        const last_key = dense[last_pos];
                        dense[pos] = last_key;
                        sparse[last_key] = pos;
                        values[pos] = values[last_pos];
                    }

                    values[last_pos] = null;
                    count = last_pos;

                    if (rem) |v| acc = fold(acc, v);
                }
            }
        }
    }

    for (0..count) |j| {
        if (values[j]) |v| acc = fold(acc, @as(u64, dense[j]) ^ v);
    }

    return fold(acc, count);
}

fn bvRank1(words: []const u64, blocks: []const u64, bit_len: usize, limit: usize) u64 {
    const clamped = @min(limit, bit_len);

    if (clamped == 0) return 0;

    const full_word = clamped >> 6;
    const rem: u6 = @intCast(clamped & 63);
    const block_idx = full_word >> 3;
    var sum = blocks[block_idx];
    var w = block_idx << 3;

    while (w < full_word) : (w += 1) sum += @popCount(words[w]);
    if (rem == 0) return sum;

    const mask: u64 = (@as(u64, 1) << rem) - 1;

    return sum + @popCount(words[full_word] & mask);
}

fn bvSelect1(words: []const u64, blocks: []const u64, bit_len: usize, target: u64) u64 {
    const block_count = blocks.len - 1;

    if (target >= blocks[block_count]) return 0;

    var lo: usize = 0;
    var hi: usize = block_count;

    while (lo + 1 < hi) {
        const mid = lo + ((hi - lo) >> 1);

        if (blocks[mid] <= target) lo = mid else hi = mid;
    }

    var w = lo << 3;
    const end_w = @min(w + 8, words.len);
    var rem = target - blocks[lo];

    while (w < end_w) : (w += 1) {
        const word = words[w];
        const pop: u64 = @popCount(word);

        if (rem < pop) {
            var x = word;

            while (rem > 0) : (rem -= 1) x &= x - 1;

            const pos = (w << 6) + @ctz(x);

            return if (pos < bit_len) @intCast(pos) else 0;
        }

        rem -= pop;
    }

    return 0;
}

pub fn rowBitVectorRankSelect(allocator: std.mem.Allocator) !u64 {
    const bits: usize = 65536;
    const word_len = (bits + 63) >> 6;
    const words = try allocator.alloc(u64, word_len);

    defer allocator.free(words);
    @memset(words, 0);

    for (0..bits) |i| {
        const r = mix(@as(u64, @intCast(i)) +% 0x517cc1b727220a95);

        if ((r & 3) == 0) {
            words[i >> 6] |= @as(u64, 1) << @intCast(i & 63);
        } else if ((r & 31) == 4 and i >= 16) {
            const p = i - 16;
            words[p >> 6] &= ~(@as(u64, 1) << @intCast(p & 63));
        }
    }

    const block_count = (word_len + 7) >> 3;
    const blocks = try allocator.alloc(u64, block_count + 1);

    defer allocator.free(blocks);

    blocks[0] = 0;

    var sum: u64 = 0;

    for (0..block_count) |b| {
        const start = b << 3;
        const end = @min(start + 8, word_len);

        for (start..end) |w| sum += @popCount(words[w]);

        blocks[b + 1] = sum;
    }

    const total_ones = bvRank1(words, blocks, bits, bits);
    var acc: u64 = fold(fnv_init, total_ones);
    var i: u64 = 0;

    while (i < 100000) : (i += 1) {
        const r = mix(i +% 0x2545f4914f6cdd1d);
        const limit: usize = @intCast(r & 65535);
        const r1 = bvRank1(words, blocks, bits, limit);
        const r0 = @as(u64, limit) -| r1;

        acc = fold(acc, r1);
        acc = fold(acc, r0);

        if (total_ones > 0) {
            const target = (r >> 20) % total_ones;

            acc = fold(acc, bvSelect1(words, blocks, bits, target));
        }
    }

    return acc;
}

pub fn rowBloomFilterBlocked(allocator: std.mem.Allocator) !u64 {
    const num_blocks: u64 = 2048;
    const k_hashes: u64 = 7;
    const words = try allocator.alloc(u64, @intCast(num_blocks << 3));

    defer allocator.free(words);

    @memset(words, 0);

    var i: u64 = 0;

    while (i < 16384) : (i += 1) {
        const key = mix(i +% 0x9e3779b97f4a7c15);
        const h1 = mix(key +% 0x9e3779b97f4a7c15);
        const h2 = mix(key ^ 0x517cc1b727220a95) | 1;
        const base: usize = @intCast((h1 % num_blocks) << 3);
        var j: u64 = 0;

        while (j < k_hashes) : (j += 1) {
            const bit = ((h1 +% (j *% h2)) >> 23) & 511;
            const wi = base + @as(usize, @intCast(bit >> 6));
            words[wi] |= @as(u64, 1) << @intCast(bit & 63);
        }
    }

    var acc: u64 = fnv_init;
    var hits: u64 = 0;
    i = 0;

    while (i < 200000) : (i += 1) {
        const r = mix(i +% 0x94d049bb133111eb);
        const key = if ((i & 1) == 0) mix((r & 16383) +% 0x9e3779b97f4a7c15) else r;
        const h1 = mix(key +% 0x9e3779b97f4a7c15);
        const h2 = mix(key ^ 0x517cc1b727220a95) | 1;
        const base: usize = @intCast((h1 % num_blocks) << 3);
        var found = true;
        var j: u64 = 0;

        while (j < k_hashes) : (j += 1) {
            const bit = ((h1 +% (j *% h2)) >> 23) & 511;
            const wi = base + @as(usize, @intCast(bit >> 6));

            if ((words[wi] & (@as(u64, 1) << @intCast(bit & 63))) == 0) {
                found = false;

                break;
            }
        }

        if (found) {
            hits += 1;

            if ((i & 15) == 0) acc = fold(acc, i);
        }
    }

    return fold(acc, hits);
}
