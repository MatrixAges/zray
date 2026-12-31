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

inline fn hashBytes(bytes: []const u8) u64 {
    var h: u64 = fnv_init;

    for (bytes) |b| {
        h = (h ^ b) *% fnv_prime;
    }

    return h;
}

inline fn roundToU64(x: f64) u64 {
    if (x <= 0.0) return 0;

    return @intFromFloat(@round(x));
}

fn makePrefixedWord(allocator: std.mem.Allocator, idx: u64) ![]u8 {
    const r = mix(idx +% 0xbf58476d1ce4e5b9);
    const pid = r & 31;
    const len: usize = @intCast(4 + ((r >> 5) % 9));
    const buf = try allocator.alloc(u8, len);
    buf[0] = 'a' + @as(u8, @truncate(pid & 7));
    buf[1] = 'a' + @as(u8, @truncate((pid >> 3) & 3));

    var j: usize = 2;

    while (j < len) : (j += 1) {
        buf[j] = 'a' + @as(u8, @truncate(mix(r +% (@as(u64, j) *% 17)) & 7));
    }

    return buf;
}

fn makeMissWord(allocator: std.mem.Allocator, idx: u64) ![]u8 {
    const r = mix(idx +% 0x94d049bb133111eb);
    const len: usize = @intCast(4 + (r % 9));
    const buf = try allocator.alloc(u8, len);
    buf[0] = 'i' + @as(u8, @truncate(r % 18));

    var j: usize = 1;

    while (j < len) : (j += 1) {
        buf[j] = 'a' + @as(u8, @truncate(mix(r +% (@as(u64, j) *% 31)) % 26));
    }

    return buf;
}

fn makePrefix2(pid: u64) [2]u8 {
    return .{
        'a' + @as(u8, @truncate(pid & 7)),
        'a' + @as(u8, @truncate((pid >> 3) & 7)),
    };
}

fn commonPrefix(edge_bytes: []const u8, edge_start: u32, edge_len: u32, word: []const u8, pos: usize) u32 {
    const max_len: usize = @min(@as(usize, edge_len), word.len - pos);
    var i: usize = 0;

    while (i < max_len) : (i += 1) {
        if (edge_bytes[@as(usize, edge_start) + i] != word[pos + i]) break;
    }

    return @intCast(i);
}

const TrieNode = struct {
    edge_start: u32,
    edge_len: u32,
    first_child: u32,
    next_sibling: u32,
    val_slot: u32,
};

const RadixTrie = struct {
    nodes: std.ArrayList(TrieNode) = .empty,
    edge_bytes: std.ArrayList(u8) = .empty,
    values: std.ArrayList(?u64) = .empty,
    free_vals: std.ArrayList(u32) = .empty,
    size: u64 = 0,
    fn init(allocator: std.mem.Allocator) !RadixTrie {
        var t = RadixTrie{};

        try t.nodes.append(allocator, .{
            .edge_start = 0,
            .edge_len = 0,
            .first_child = none_u32,
            .next_sibling = none_u32,
            .val_slot = none_u32,
        });

        return t;
    }
    fn deinit(self: *RadixTrie, allocator: std.mem.Allocator) void {
        self.nodes.deinit(allocator);
        self.edge_bytes.deinit(allocator);
        self.values.deinit(allocator);
        self.free_vals.deinit(allocator);
    }
    fn allocVal(self: *RadixTrie, allocator: std.mem.Allocator, val: u64) !u32 {
        if (self.free_vals.pop()) |reused| {
            self.values.items[reused] = val;

            return reused;
        }

        const slot: u32 = @intCast(self.values.items.len);

        try self.values.append(allocator, val);

        return slot;
    }
    fn freeVal(self: *RadixTrie, allocator: std.mem.Allocator, slot: u32) !?u64 {
        const out = self.values.items[slot];

        self.values.items[slot] = null;

        try self.free_vals.append(allocator, slot);

        return out;
    }
    fn findChild(self: *const RadixTrie, parent: u32, first_byte: u8) struct { prev: u32, cur: u32 } {
        var prev: u32 = none_u32;
        var cur = self.nodes.items[parent].first_child;

        while (cur != none_u32) {
            const b = self.edge_bytes.items[self.nodes.items[cur].edge_start];

            if (b == first_byte) return .{ .prev = prev, .cur = cur };
            if (b > first_byte) return .{ .prev = prev, .cur = none_u32 };

            prev = cur;
            cur = self.nodes.items[cur].next_sibling;
        }

        return .{ .prev = prev, .cur = none_u32 };
    }
    fn insertChild(self: *RadixTrie, parent: u32, prev: u32, child: u32) void {
        if (prev == none_u32) {
            self.nodes.items[child].next_sibling = self.nodes.items[parent].first_child;
            self.nodes.items[parent].first_child = child;
        } else {
            self.nodes.items[child].next_sibling = self.nodes.items[prev].next_sibling;
            self.nodes.items[prev].next_sibling = child;
        }
    }
    fn put(self: *RadixTrie, allocator: std.mem.Allocator, key: []const u8, val: u64) !bool {
        var cur: u32 = 0;
        var pos: usize = 0;

        while (true) {
            if (pos == key.len) {
                const slot = self.nodes.items[cur].val_slot;

                if (slot != none_u32) {
                    self.values.items[slot] = val;

                    return true;
                }

                self.nodes.items[cur].val_slot = try self.allocVal(allocator, val);
                self.size += 1;

                return false;
            }

            const fc = self.findChild(cur, key[pos]);

            if (fc.cur == none_u32) {
                const e_start: u32 = @intCast(self.edge_bytes.items.len);
                const e_len: u32 = @intCast(key.len - pos);

                try self.edge_bytes.appendSlice(allocator, key[pos..]);

                const vs = try self.allocVal(allocator, val);
                const leaf: u32 = @intCast(self.nodes.items.len);

                try self.nodes.append(allocator, .{
                    .edge_start = e_start,
                    .edge_len = e_len,
                    .first_child = none_u32,
                    .next_sibling = none_u32,
                    .val_slot = vs,
                });

                self.insertChild(cur, fc.prev, leaf);

                self.size += 1;

                return false;
            }

            const child = fc.cur;
            const cnode = self.nodes.items[child];
            const matched = commonPrefix(self.edge_bytes.items, cnode.edge_start, cnode.edge_len, key, pos);

            if (matched == cnode.edge_len) {
                cur = child;
                pos += matched;

                continue;
            }

            const split: u32 = @intCast(self.nodes.items.len);
            const rem_start = cnode.edge_start + matched;
            const rem_len = cnode.edge_len - matched;

            self.nodes.items[child].edge_start = rem_start;
            self.nodes.items[child].edge_len = rem_len;
            const old_next = self.nodes.items[child].next_sibling;
            self.nodes.items[child].next_sibling = none_u32;

            var split_val: u32 = none_u32;
            const next_pos = pos + matched;

            if (next_pos == key.len) {
                split_val = try self.allocVal(allocator, val);
                self.size += 1;
            }

            try self.nodes.append(allocator, .{
                .edge_start = cnode.edge_start,
                .edge_len = matched,
                .first_child = child,
                .next_sibling = old_next,
                .val_slot = split_val,
            });

            if (fc.prev == none_u32) {
                self.nodes.items[cur].first_child = split;
            } else {
                self.nodes.items[fc.prev].next_sibling = split;
            }

            if (next_pos == key.len) return false;

            const e_start: u32 = @intCast(self.edge_bytes.items.len);
            const e_len: u32 = @intCast(key.len - next_pos);

            try self.edge_bytes.appendSlice(allocator, key[next_pos..]);

            const vs = try self.allocVal(allocator, val);
            const leaf: u32 = @intCast(self.nodes.items.len);

            try self.nodes.append(allocator, .{
                .edge_start = e_start,
                .edge_len = e_len,
                .first_child = none_u32,
                .next_sibling = none_u32,
                .val_slot = vs,
            });

            const old_b = self.edge_bytes.items[rem_start];

            if (key[next_pos] < old_b) {
                self.nodes.items[leaf].next_sibling = child;
                self.nodes.items[split].first_child = leaf;
            } else {
                self.nodes.items[child].next_sibling = leaf;
            }

            self.size += 1;

            return false;
        }
    }
    fn get(self: *const RadixTrie, key: []const u8) ?u64 {
        var cur: u32 = 0;
        var pos: usize = 0;

        while (pos < key.len) {
            const fc = self.findChild(cur, key[pos]);

            if (fc.cur == none_u32) return null;

            const cn = self.nodes.items[fc.cur];
            const matched = commonPrefix(self.edge_bytes.items, cn.edge_start, cn.edge_len, key, pos);

            if (matched < cn.edge_len) return null;

            cur = fc.cur;
            pos += matched;
        }

        const vs = self.nodes.items[cur].val_slot;

        if (vs == none_u32) return null;

        return self.values.items[vs];
    }
    fn longestPrefix(self: *const RadixTrie, text: []const u8) ?struct { len: usize, val: u64 } {
        var cur: u32 = 0;
        var pos: usize = 0;
        var best_len: usize = 0;
        var best_val: u64 = 0;
        var found = false;

        if (self.nodes.items[0].val_slot != none_u32) {
            found = true;
            best_val = self.values.items[self.nodes.items[0].val_slot].?;
        }

        while (pos < text.len) {
            const fc = self.findChild(cur, text[pos]);

            if (fc.cur == none_u32) break;

            const cn = self.nodes.items[fc.cur];
            const matched = commonPrefix(self.edge_bytes.items, cn.edge_start, cn.edge_len, text, pos);

            if (matched < cn.edge_len) break;

            pos += matched;
            cur = fc.cur;

            if (cn.val_slot != none_u32) {
                found = true;
                best_len = pos;
                best_val = self.values.items[cn.val_slot].?;
            }
        }

        if (!found) return null;

        return .{ .len = best_len, .val = best_val };
    }
    fn deleteKey(self: *RadixTrie, allocator: std.mem.Allocator, key: []const u8) !?u64 {
        var cur: u32 = 0;
        var pos: usize = 0;

        while (pos < key.len) {
            const fc = self.findChild(cur, key[pos]);

            if (fc.cur == none_u32) return null;

            const cn = self.nodes.items[fc.cur];
            const matched = commonPrefix(self.edge_bytes.items, cn.edge_start, cn.edge_len, key, pos);

            if (matched < cn.edge_len) return null;

            cur = fc.cur;
            pos += matched;
        }

        const vs = self.nodes.items[cur].val_slot;

        if (vs == none_u32) return null;

        self.nodes.items[cur].val_slot = none_u32;
        self.size -= 1;

        return try self.freeVal(allocator, vs);
    }
    fn locatePrefix(self: *const RadixTrie, prefix: []const u8) ?struct { node: u32, extra_len: usize } {
        var cur: u32 = 0;
        var pos: usize = 0;

        while (pos < prefix.len) {
            const fc = self.findChild(cur, prefix[pos]);

            if (fc.cur == none_u32) return null;

            const cn = self.nodes.items[fc.cur];
            const matched = commonPrefix(self.edge_bytes.items, cn.edge_start, cn.edge_len, prefix, pos);

            if (pos + matched == prefix.len) {
                return .{ .node = fc.cur, .extra_len = cn.edge_len - matched };
            }

            if (matched < cn.edge_len) return null;

            cur = fc.cur;
            pos += matched;
        }

        return .{ .node = cur, .extra_len = 0 };
    }
};

pub fn rowTrieRadixPrefix(allocator: std.mem.Allocator) !u64 {
    const word_count: usize = 2000;
    const words = try allocator.alloc([]u8, word_count);

    defer {
        for (words) |w| allocator.free(w);

        allocator.free(words);
    }

    for (words, 0..) |*w, i| {
        w.* = try makePrefixedWord(allocator, i);
    }

    const misses = try allocator.alloc([]u8, 512);

    defer {
        for (misses) |w| allocator.free(w);

        allocator.free(misses);
    }

    for (misses, 0..) |*w, i| {
        w.* = try makeMissWord(allocator, i);
    }

    var trie = try RadixTrie.init(allocator);

    defer trie.deinit(allocator);

    var acc: u64 = fnv_init;

    for (words) |w| {
        const updated = try trie.put(allocator, w, 1);

        acc = fold(acc, if (!updated) 1 else 0);
    }

    var i: u64 = 0;

    while (i < 10000) : (i += 1) {
        const r = mix(i +% 0x9e3779b97f4a7c15);
        const q = if ((r & 3) != 3) words[(r >> 8) % word_count] else misses[(r >> 8) & 511];

        acc = fold(acc, if (trie.get(q) != null) 1 else 0);
    }

    i = 0;

    while (i < 5000) : (i += 1) {
        const r = mix(i +% 0x517cc1b727220a95);
        const q = if ((r & 1) == 0) words[(r >> 8) % word_count] else misses[(r >> 8) & 511];
        const lp = trie.longestPrefix(q);
        acc = fold(acc, if (lp) |h| h.len else 0);
    }

    var stack = std.ArrayList(struct { node: u32, len: usize }).empty;

    defer stack.deinit(allocator);

    var p: u64 = 0;

    while (p < 64) : (p += 1) {
        const pref = makePrefix2(p);
        var count: u64 = 0;
        var len_sum: u64 = 0;
        var byte_sum: u64 = 0;

        if (trie.locatePrefix(&pref)) |start| {
            stack.clearRetainingCapacity();

            try stack.append(allocator, .{ .node = start.node, .len = pref.len + start.extra_len });

            while (stack.pop()) |fr| {
                const node = trie.nodes.items[fr.node];

                if (node.val_slot != none_u32) {
                    count += 1;
                    len_sum +%= fr.len;
                    byte_sum +%= if (fr.len > 0) pref[0] else 0;
                }

                var child = node.first_child;

                while (child != none_u32) {
                    const cn = trie.nodes.items[child];

                    try stack.append(allocator, .{ .node = child, .len = fr.len + cn.edge_len });

                    child = cn.next_sibling;
                }
            }
        }

        acc = fold(acc, count);
        acc = fold(acc, len_sum);
        acc = fold(acc, byte_sum);
    }

    i = 0;

    while (i < 500) : (i += 1) {
        const removed = try trie.deleteKey(allocator, words[i * 3]);

        acc = fold(acc, if (removed != null) 1 else 0);
    }

    return fold(acc, trie.size);
}

pub fn rowTrieMapLookup(allocator: std.mem.Allocator) !u64 {
    const word_count: usize = 2000;
    const words = try allocator.alloc([]u8, word_count);

    defer {
        for (words) |w| allocator.free(w);

        allocator.free(words);
    }

    for (words, 0..) |*w, i| {
        w.* = try makePrefixedWord(allocator, i);
    }

    const misses = try allocator.alloc([]u8, 512);

    defer {
        for (misses) |w| allocator.free(w);

        allocator.free(misses);
    }

    for (misses, 0..) |*w, i| {
        w.* = try makeMissWord(allocator, i);
    }

    var tm = try RadixTrie.init(allocator);

    defer tm.deinit(allocator);

    var acc: u64 = fnv_init;

    for (words, 0..) |w, idx| {
        const val = mix(@as(u64, idx) +% 0x2545f4914f6cdd1d);
        const updated = try tm.put(allocator, w, val);

        acc = fold(acc, if (updated) 1 else 0);
    }

    var i: u64 = 0;

    while (i < 10000) : (i += 1) {
        const r = mix(i +% 0x9e3779b97f4a7c15);
        const q = if ((r & 3) != 3) words[(r >> 8) % word_count] else misses[(r >> 8) & 511];

        acc = fold(acc, tm.get(q) orelse 0);
    }

    i = 0;

    while (i < 5000) : (i += 1) {
        const r = mix(i +% 0x517cc1b727220a95);
        const q = if ((r & 1) == 0) words[(r >> 8) % word_count] else misses[(r >> 8) & 511];

        if (tm.longestPrefix(q)) |h| {
            acc = fold(acc, @as(u64, h.len) ^ h.val);
        } else {
            acc = fold(acc, 0);
        }
    }

    var stack = std.ArrayList(u32).empty;

    defer stack.deinit(allocator);

    var p: u64 = 0;

    while (p < 64) : (p += 1) {
        const pref = makePrefix2(p);
        var count: u64 = 0;
        var val_sum: u64 = 0;

        if (tm.locatePrefix(&pref)) |start| {
            stack.clearRetainingCapacity();

            try stack.append(allocator, start.node);

            while (stack.pop()) |nid| {
                const node = tm.nodes.items[nid];

                if (node.val_slot != none_u32) {
                    count += 1;
                    val_sum +%= tm.values.items[node.val_slot].?;
                }

                var child = node.first_child;

                while (child != none_u32) {
                    try stack.append(allocator, child);

                    child = tm.nodes.items[child].next_sibling;
                }
            }
        }

        acc = fold(acc, count);
        acc = fold(acc, val_sum);
    }

    i = 0;

    while (i < 500) : (i += 1) {
        const removed = try tm.deleteKey(allocator, words[i * 3]);

        acc = fold(acc, removed orelse 0);
    }

    return fold(acc, tm.size);
}

fn saBuild(allocator: std.mem.Allocator, text: []const u8) !struct { sa: []u32, lcp: []u32 } {
    const n = text.len;
    const sa = try allocator.alloc(u32, n);
    const tmp_sa = try allocator.alloc(u32, n);

    defer allocator.free(tmp_sa);

    const rank = try allocator.alloc(u32, n);
    const next_rank = try allocator.alloc(u32, n);

    defer allocator.free(next_rank);

    var max_class: usize = 256;
    const cnt = try allocator.alloc(u32, @max(n + 2, 258));

    defer allocator.free(cnt);

    for (0..n) |i| {
        sa[i] = @intCast(i);
        rank[i] = text[i];
    }

    var k: usize = 1;

    while (k < n) : (k <<= 1) {
        const buckets = max_class + 1;

        @memset(cnt[0..buckets], 0);

        for (0..n) |i| {
            const idx = sa[i];
            const key2: usize = if (idx + k < n) @as(usize, rank[idx + k]) + 1 else 0;

            cnt[key2] += 1;
        }

        for (1..buckets) |i| cnt[i] += cnt[i - 1];

        var i = n;

        while (i > 0) {
            i -= 1;
            const idx = sa[i];
            const key2: usize = if (idx + k < n) @as(usize, rank[idx + k]) + 1 else 0;
            cnt[key2] -= 1;
            tmp_sa[cnt[key2]] = idx;
        }

        @memset(cnt[0..buckets], 0);

        for (0..n) |j| {
            cnt[rank[tmp_sa[j]]] += 1;
        }

        for (1..buckets) |j| cnt[j] += cnt[j - 1];

        i = n;

        while (i > 0) {
            i -= 1;
            const idx = tmp_sa[i];
            const key1 = rank[idx];
            cnt[key1] -= 1;
            sa[cnt[key1]] = idx;
        }

        next_rank[sa[0]] = 0;

        var classes: u32 = 1;

        for (1..n) |j| {
            const prev = sa[j - 1];
            const cur = sa[j];
            const r1_prev = rank[prev];
            const r1_cur = rank[cur];
            const r2_prev: u32 = if (prev + k < n) rank[prev + k] + 1 else 0;
            const r2_cur: u32 = if (cur + k < n) rank[cur + k] + 1 else 0;

            if (r1_prev != r1_cur or r2_prev != r2_cur) classes += 1;

            next_rank[cur] = classes - 1;
        }

        @memcpy(rank, next_rank);

        max_class = @as(usize, classes) + 1;

        if (classes == n) break;
    }

    const lcp = try allocator.alloc(u32, n);

    @memset(lcp, 0);

    var h: usize = 0;

    for (0..n) |i| {
        const r = rank[i];

        if (r == 0) {
            h = 0;

            continue;
        }

        const prev = sa[r - 1];

        while (i + h < n and prev + h < n and text[i + h] == text[prev + h]) {
            h += 1;
        }

        lcp[r] = @intCast(h);

        if (h > 0) h -= 1;
    }

    allocator.free(rank);

    return .{ .sa = sa, .lcp = lcp };
}

fn saCmp(text: []const u8, suffix_start: usize, pat: []const u8) std.math.Order {
    const avail = text.len - suffix_start;
    const len = @min(avail, pat.len);

    for (0..len) |i| {
        const a = text[suffix_start + i];
        const b = pat[i];

        if (a < b) return .lt;
        if (a > b) return .gt;
    }

    if (avail < pat.len) return .lt;

    return .eq;
}

fn saLowerBound(text: []const u8, sa: []const u32, pat: []const u8) usize {
    var lo: usize = 0;
    var hi: usize = sa.len;

    while (lo < hi) {
        const mid = lo + ((hi - lo) >> 1);

        if (saCmp(text, sa[mid], pat) == .lt) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }

    return lo;
}

fn saUpperBound(text: []const u8, sa: []const u32, pat: []const u8) usize {
    var lo: usize = 0;
    var hi: usize = sa.len;

    while (lo < hi) {
        const mid = lo + ((hi - lo) >> 1);

        if (saCmp(text, sa[mid], pat) != .gt) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }

    return lo;
}

fn makeSaPattern(pid: u64, buf: *[5]u8) []const u8 {
    const r = mix(pid +% 0x6a09e667f3bcc908);
    const len: usize = @intCast(3 + (r % 3));

    for (0..len) |j| {
        buf[j] = 'a' + @as(u8, @truncate(mix((pid *% 17) +% @as(u64, j) +% 0x2222) & 7));
    }

    return buf[0..len];
}

pub fn rowSuffixArrayLcp(allocator: std.mem.Allocator) !u64 {
    const text_len: usize = 4096;
    const text = try allocator.alloc(u8, text_len);

    defer allocator.free(text);

    for (text, 0..) |*ch, i| {
        ch.* = 'a' + @as(u8, @truncate(mix(i) & 7));
    }

    const built = try saBuild(allocator, text);

    defer allocator.free(built.sa);
    defer allocator.free(built.lcp);

    var acc: u64 = fnv_init;
    var pat_buf: [5]u8 = undefined;

    for (0..256) |p| {
        const pat = makeSaPattern(p, &pat_buf);
        const lo = saLowerBound(text, built.sa, pat);
        const hi = saUpperBound(text, built.sa, pat);

        acc = fold(acc, if (hi > lo) 1 else 0);
        acc = fold(acc, hi - lo);
    }

    for (0..32) |p| {
        const pat = makeSaPattern(p, &pat_buf);
        const lo = saLowerBound(text, built.sa, pat);
        const hi = saUpperBound(text, built.sa, pat);
        var off_sum: u64 = 0;

        for (lo..hi) |idx| {
            off_sum +%= built.sa[idx];
        }

        acc = fold(acc, hi - lo);
        acc = fold(acc, off_sum);
    }

    var best_len: u32 = 0;
    var lcp_sum: u64 = 0;

    for (0..built.lcp.len) |i| {
        lcp_sum +%= built.lcp[i];

        if (i > 0 and built.lcp[i] > best_len) best_len = built.lcp[i];
    }

    acc = fold(acc, best_len);

    return fold(acc, lcp_sum);
}

fn gallopFind(slice: []const u32, start: usize, target: u32) usize {
    if (start >= slice.len or slice[start] >= target) return start;

    var step: usize = 1;
    var hi = start + step;

    while (hi < slice.len and slice[hi] < target) {
        step <<= 1;
        hi = start + step;
    }

    var lo = start + (step >> 1);

    if (hi > slice.len) hi = slice.len;

    while (lo < hi) {
        const mid = lo + ((hi - lo) >> 1);

        if (slice[mid] < target) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }

    return lo;
}

fn foldIds(acc0: u64, ids: []const u32) u64 {
    var x: u64 = 0;

    for (ids) |id| x ^= id;

    return fold(fold(acc0, ids.len), x);
}

pub fn rowInvertedIndexGallop(allocator: std.mem.Allocator) !u64 {
    const vocab_size: usize = 128;
    const doc_count: usize = 1000;
    var raw_lists: [vocab_size]std.ArrayList(u32) = undefined;

    for (&raw_lists) |*lst| lst.* = .empty;

    defer {
        for (&raw_lists) |*lst| lst.deinit(allocator);
    }

    for (0..doc_count) |d| {
        for (0..16) |j| {
            const raw = mix((@as(u64, d) *% 31) +% @as(u64, j) +% 0x41c6ce57) & 255;
            const tid: usize = @intCast((raw * raw) >> 9);

            try raw_lists[tid].append(allocator, @intCast(d));
        }
    }

    var spans: [vocab_size]struct { start: usize, len: usize } = undefined;
    var postings = std.ArrayList(u32).empty;

    defer postings.deinit(allocator);

    for (0..vocab_size) |tid| {
        const lst = &raw_lists[tid];

        std.mem.sort(u32, lst.items, {}, std.sort.asc(u32));

        const start = postings.items.len;
        var last: u32 = none_u32;

        for (lst.items) |doc_id| {
            if (doc_id != last) {
                try postings.append(allocator, doc_id);

                last = doc_id;
            }
        }

        spans[tid] = .{ .start = start, .len = postings.items.len - start };
    }

    var acc: u64 = fnv_init;
    var buf_a = std.ArrayList(u32).empty;

    defer buf_a.deinit(allocator);

    var buf_b = std.ArrayList(u32).empty;

    defer buf_b.deinit(allocator);

    for (0..2000) |q| {
        const r = mix(@as(u64, q) +% 0x9e3779b97f4a7c15);
        const three = ((r >> 16) & 1) != 0;

        const t_ids: [3]usize = .{
            @intCast(r & 127),
            @intCast((r >> 8) & 127),
            @intCast((r >> 24) & 127),
        };

        const t_len: usize = if (three) 3 else 2;
        var order: [3]usize = .{ 0, 1, 2 };

        for (1..t_len) |i| {
            var j = i;

            while (j > 0 and spans[t_ids[order[j]]].len < spans[t_ids[order[j - 1]]].len) {
                const tmp = order[j];
                order[j] = order[j - 1];
                order[j - 1] = tmp;
                j -= 1;
            }
        }

        buf_a.clearRetainingCapacity();

        const first_sp = spans[t_ids[order[0]]];

        try buf_a.appendSlice(allocator, postings.items[first_sp.start .. first_sp.start + first_sp.len]);

        for (1..t_len) |oi| {
            if (buf_a.items.len == 0) break;

            const sp = spans[t_ids[order[oi]]];
            const plist = postings.items[sp.start .. sp.start + sp.len];

            buf_b.clearRetainingCapacity();

            var pos: usize = 0;

            for (buf_a.items) |target| {
                pos = gallopFind(plist, pos, target);

                if (pos >= plist.len) break;

                if (plist[pos] == target) {
                    try buf_b.append(allocator, target);

                    pos += 1;
                }
            }

            std.mem.swap(std.ArrayList(u32), &buf_a, &buf_b);
        }

        acc = foldIds(acc, buf_a.items);
    }

    for (0..500) |q| {
        const r = mix(@as(u64, q) +% 0x517cc1b727220a95);
        const s0 = spans[@intCast(r & 127)];
        const s1 = spans[@intCast((r >> 8) & 127)];
        const a = postings.items[s0.start .. s0.start + s0.len];
        const b = postings.items[s1.start .. s1.start + s1.len];

        buf_a.clearRetainingCapacity();

        var ia: usize = 0;
        var ib: usize = 0;

        while (ia < a.len and ib < b.len) {
            if (a[ia] < b[ib]) {
                try buf_a.append(allocator, a[ia]);

                ia += 1;
            } else if (a[ia] > b[ib]) {
                try buf_a.append(allocator, b[ib]);

                ib += 1;
            } else {
                try buf_a.append(allocator, a[ia]);

                ia += 1;
                ib += 1;
            }
        }

        try buf_a.appendSlice(allocator, a[ia..]);
        try buf_a.appendSlice(allocator, b[ib..]);

        acc = foldIds(acc, buf_a.items);
    }

    for (0..500) |q| {
        const r = mix(@as(u64, q) +% 0x2545f4914f6cdd1d);
        const s0 = spans[@intCast(r & 127)];
        const s1 = spans[@intCast((r >> 8) & 127)];
        const sx = spans[@intCast((r >> 16) & 127)];
        const a = postings.items[s0.start .. s0.start + s0.len];
        const b = postings.items[s1.start .. s1.start + s1.len];
        const exc = postings.items[sx.start .. sx.start + sx.len];

        buf_a.clearRetainingCapacity();

        var pos: usize = 0;

        for (a) |target| {
            pos = gallopFind(b, pos, target);

            if (pos >= b.len) break;

            if (b[pos] == target) {
                try buf_a.append(allocator, target);

                pos += 1;
            }
        }

        buf_b.clearRetainingCapacity();

        var epos: usize = 0;

        for (buf_a.items) |target| {
            epos = gallopFind(exc, epos, target);

            if (epos < exc.len and exc[epos] == target) continue;
            try buf_b.append(allocator, target);
        }

        acc = foldIds(acc, buf_b.items);
    }

    return acc;
}

fn makeSymWord(allocator: std.mem.Allocator, idx: u64) ![]u8 {
    const r = mix(idx +% 0xbf58476d1ce4e5b9);
    const len: usize = @intCast(5 + (r % 5));
    const buf = try allocator.alloc(u8, len);

    for (0..len) |j| {
        buf[j] = 'a' + @as(u8, @truncate(mix(r +% (@as(u64, j) *% 29)) % 26));
    }

    return buf;
}

fn mutateSymWord(base: []const u8, seed: u64, out_buf: *[16]u8) []const u8 {
    const n = base.len;
    const mode = mix(seed +% 1) % 3;
    const pos: usize = @intCast(mix(seed +% 3) % (n - 1));
    var out_len: usize = 0;

    for (0..n) |j| {
        if (mode == 1 and j == pos) continue;

        const ch = if (mode == 0 and j == pos)
            'a' + @as(u8, @truncate(mix(seed +% 5) % 26))

        else if (mode == 2 and j == pos)
            base[pos + 1]
        else if (mode == 2 and j == pos + 1)
            base[pos]
        else
            base[j];

        out_buf[out_len] = ch;
        out_len += 1;
    }

    if ((mix(seed +% 11) & 1) != 0) {
        const pos2: usize = @intCast(mix(seed +% 13) % out_len);

        out_buf[pos2] = 'a' + @as(u8, @truncate(mix(seed +% 19) % 26));
    }

    return out_buf[0..out_len];
}

fn damerauDistance(raw_a: []const u8, raw_b: []const u8, max_dist: u32) u32 {
    const swap = raw_a.len < raw_b.len;
    const s_a = if (swap) raw_b else raw_a;
    const s_b = if (swap) raw_a else raw_b;
    const la = s_a.len;
    const lb = s_b.len;
    const too_far = max_dist + 1;

    if (la - lb > max_dist) return too_far;
    if (lb == 0) return if (la <= max_dist) @intCast(la) else too_far;

    const stride = lb + 1;
    var buf: [3 * 65]u32 = undefined;
    var o2: usize = 0;
    var o1: usize = stride;
    var o0: usize = stride * 2;

    for (0..stride) |j| {
        buf[stride + j] = if (j <= max_dist) @intCast(j) else too_far;
    }

    for (1..la + 1) |i| {
        const ch_a = s_a[i - 1];
        const first_cost = @min(buf[o1] + 1, too_far);

        buf[o0] = first_cost;

        var row_min = first_cost;

        for (1..lb + 1) |j| {
            const ch_b = s_b[j - 1];
            const del_c = @min(buf[o1 + j] + 1, too_far);
            const ins_c = @min(buf[o0 + j - 1] + 1, too_far);
            const diag = buf[o1 + j - 1];
            const rep_c = if (ch_a == ch_b) diag else @min(diag + 1, too_far);
            var best = @min(del_c, @min(ins_c, rep_c));

            if (i > 1 and j > 1 and ch_a == s_b[j - 2] and s_a[i - 2] == ch_b) {
                best = @min(best, @min(buf[o2 + j - 2] + 1, too_far));
            }

            buf[o0 + j] = best;

            if (best < row_min) row_min = best;
        }

        if (row_min > max_dist) return too_far;

        const old = o2;

        o2 = o1;
        o1 = o0;
        o0 = old;
    }

    return buf[o1 + lb];
}

fn genDeletes(allocator: std.mem.Allocator, word: []const u8, max_edit: u32) !std.ArrayList([]u8) {
    var out = std.ArrayList([]u8).empty;
    var queue = std.ArrayList(struct { s: []u8, d: u32 }).empty;

    defer queue.deinit(allocator);

    var seen = std.StringHashMap(void).init(allocator);

    defer seen.deinit();

    const w0 = try allocator.dupe(u8, word);

    try queue.append(allocator, .{ .s = w0, .d = 0 });

    var head: usize = 0;

    while (head < queue.items.len) {
        const cur = queue.items[head];
        head += 1;

        for (0..cur.s.len) |pos| {
            const del = try allocator.alloc(u8, cur.s.len - 1);

            @memcpy(del[0..pos], cur.s[0..pos]);
            @memcpy(del[pos..], cur.s[pos + 1 ..]);

            if (!seen.contains(del)) {
                try seen.put(del, {});
                try out.append(allocator, del);

                if (cur.d + 1 < max_edit) {
                    try queue.append(allocator, .{ .s = del, .d = cur.d + 1 });
                }
            } else {
                allocator.free(del);
            }
        }
    }

    allocator.free(w0);

    return out;
}

pub fn rowSymspellLookup(allocator: std.mem.Allocator) !u64 {
    const word_count: usize = 500;
    const words = try allocator.alloc([]u8, word_count);

    defer {
        for (words) |w| allocator.free(w);

        allocator.free(words);
    }

    for (words, 0..) |*w, i| w.* = try makeSymWord(allocator, i);

    var dict_words = std.ArrayList([]const u8).empty;

    defer dict_words.deinit(allocator);

    var freqs = std.ArrayList(u64).empty;

    defer freqs.deinit(allocator);

    var word_index = std.StringHashMap(u32).init(allocator);

    defer word_index.deinit();

    var del_head = std.StringHashMap(u32).init(allocator);

    defer {
        var it = del_head.keyIterator();

        while (it.next()) |k| allocator.free(k.*);

        del_head.deinit();
    }

    var del_word = std.ArrayList(u32).empty;

    defer del_word.deinit(allocator);

    var del_next = std.ArrayList(u32).empty;

    defer del_next.deinit(allocator);

    for (words, 0..) |w, i| {
        const freq = 1 + (mix(@as(u64, i) +% 0x7f4a7c159e3779b9) & 1023);

        if (word_index.get(w)) |wid| {
            freqs.items[wid] += freq;

            continue;
        }

        const wid: u32 = @intCast(dict_words.items.len);

        try dict_words.append(allocator, w);
        try freqs.append(allocator, freq);
        try word_index.put(w, wid);

        var dels = try genDeletes(allocator, w, 2);

        defer dels.deinit(allocator);

        for (dels.items) |del| {
            const gop = try del_head.getOrPut(del);

            if (!gop.found_existing) {
                gop.value_ptr.* = none_u32;
            } else {
                allocator.free(del);
            }

            const node: u32 = @intCast(del_word.items.len);

            try del_word.append(allocator, wid);
            try del_next.append(allocator, gop.value_ptr.*);

            gop.value_ptr.* = node;
        }
    }

    const Sug = struct { word: []const u8, dist: u32, freq: u64 };
    var seen = try allocator.alloc(bool, dict_words.items.len);

    defer allocator.free(seen);

    var hits = std.ArrayList(Sug).empty;

    defer hits.deinit(allocator);

    var touched = std.ArrayList(u32).empty;

    defer touched.deinit(allocator);

    var mut_buf: [16]u8 = undefined;
    var acc: u64 = fnv_init;

    @memset(seen, false);

    for (0..200) |q| {
        const r = mix(@as(u64, q) +% 0x3c6ef372fe94f82b);
        const q_word = mutateSymWord(words[r % word_count], r, &mut_buf);

        hits.clearRetainingCapacity();
        touched.clearRetainingCapacity();

        var dels = try genDeletes(allocator, q_word, 2);

        defer {
            for (dels.items) |d| allocator.free(d);

            dels.deinit(allocator);
        }

        const total_keys = 1 + dels.items.len;

        for (0..total_keys) |ki| {
            const key = if (ki == 0) q_word else dels.items[ki - 1];

            if (word_index.get(key)) |eid| {
                if (!seen[eid]) {
                    seen[eid] = true;

                    try touched.append(allocator, eid);

                    const dist = damerauDistance(q_word, dict_words.items[eid], 2);

                    if (dist <= 2) {
                        try hits.append(allocator, .{ .word = dict_words.items[eid], .dist = dist, .freq = freqs.items[eid] });
                    }
                }
            }

            var node = del_head.get(key) orelse none_u32;

            while (node != none_u32) {
                const wid = del_word.items[node];

                if (!seen[wid]) {
                    seen[wid] = true;

                    try touched.append(allocator, wid);

                    const dist = damerauDistance(q_word, dict_words.items[wid], 2);

                    if (dist <= 2) {
                        try hits.append(allocator, .{ .word = dict_words.items[wid], .dist = dist, .freq = freqs.items[wid] });
                    }
                }

                node = del_next.items[node];
            }
        }

        for (touched.items) |wid| seen[wid] = false;

        std.mem.sort(Sug, hits.items, {}, struct {
            fn lt(_: void, a: Sug, b: Sug) bool {
                if (a.dist != b.dist) return a.dist < b.dist;
                if (a.freq != b.freq) return a.freq > b.freq;

                return std.mem.order(u8, a.word, b.word) == .lt;
            }
        }.lt);

        const take = @min(hits.items.len, 5);
        var d_sum: u64 = 0;
        var f_sum: u64 = 0;
        var b_sum: u64 = 0;

        for (hits.items[0..take]) |h| {
            d_sum +%= h.dist;
            f_sum +%= h.freq;
            b_sum +%= if (h.word.len > 0) h.word[0] else 0;
        }

        acc = fold(acc, take);
        acc = fold(acc, d_sum);
        acc = fold(acc, f_sum);
        acc = fold(acc, b_sum);
    }

    return acc;
}

fn makeFuzzyKey(allocator: std.mem.Allocator, idx: u64) ![]u8 {
    const r = mix(idx +% 0xbf58476d1ce4e5b9);
    const len: usize = @intCast(5 + (r % 8));
    const buf = try allocator.alloc(u8, len);

    for (0..len) |j| {
        buf[j] = 'a' + @as(u8, @truncate(mix(r +% (@as(u64, j) *% 23)) % 26));
    }

    return buf;
}

fn mutateFuzzyKey(base: []const u8, seed: u64, out_buf: *[16]u8) []const u8 {
    const n = base.len;
    const mode = mix(seed +% 1) % 3;
    const pos: usize = @intCast(mix(seed +% 3) % n);
    var out_len: usize = 0;

    for (0..n) |j| {
        if (mode == 1 and j == pos) continue;

        const ch = if (mode == 0 and j == pos)
            'a' + @as(u8, @truncate(mix(seed +% 7) % 26))

        else
            base[j];

        out_buf[out_len] = ch;
        out_len += 1;
    }

    if ((mix(seed +% 11) & 1) != 0) {
        const pos2: usize = @intCast(mix(seed +% 13) % out_len);

        out_buf[pos2] = 'a' + @as(u8, @truncate(mix(seed +% 17) % 26));
    }

    return out_buf[0..out_len];
}

fn myersDistance(raw_a: []const u8, raw_b: []const u8) u32 {
    const swap = raw_a.len > raw_b.len;
    const pat = if (swap) raw_b else raw_a;
    const txt = if (swap) raw_a else raw_b;

    if (pat.len == 0) return @intCast(txt.len);

    var peq: [256]u64 = undefined;

    @memset(&peq, 0);

    for (pat, 0..) |ch, i| {
        peq[ch] |= (@as(u64, 1) << @as(u6, @intCast(i)));
    }

    const last_bit: u64 = @as(u64, 1) << @as(u6, @intCast(pat.len - 1));
    var pv: u64 = std.math.maxInt(u64);
    var mv: u64 = 0;
    var score: u32 = @intCast(pat.len);

    for (txt) |ch| {
        const eq = peq[ch];
        const xv = eq | mv;
        const eq_pv = eq & pv;
        const xh = ((eq_pv +% pv) ^ pv) | eq;
        const ph = mv | ~(xh | pv);
        const mh = pv & xh;

        if ((ph & last_bit) != 0) score += 1;
        if ((mh & last_bit) != 0) score -= 1;

        const ph_s = (ph << 1) | 1;
        const mh_s = mh << 1;
        pv = mh_s | ~(xv | ph_s);
        mv = ph_s & xv;
    }

    return score;
}

pub fn rowFuzzyMapMyers(allocator: std.mem.Allocator) !u64 {
    const key_count: usize = 500;
    const keys = try allocator.alloc([]u8, key_count);

    defer {
        for (keys) |k| allocator.free(k);

        allocator.free(keys);
    }

    for (keys, 0..) |*k, i| k.* = try makeFuzzyKey(allocator, i);

    var fm_keys = std.ArrayList([]const u8).empty;

    defer fm_keys.deinit(allocator);

    var fm_vals = std.ArrayList(u64).empty;

    defer fm_vals.deinit(allocator);

    var exact = std.StringHashMap(u32).init(allocator);

    defer exact.deinit();

    var gram_head = std.AutoHashMap(u32, u32).init(allocator);

    defer gram_head.deinit();

    var gram_entry = std.ArrayList(u32).empty;

    defer gram_entry.deinit(allocator);

    var gram_next = std.ArrayList(u32).empty;

    defer gram_next.deinit(allocator);

    var acc: u64 = fnv_init;

    for (keys, 0..) |k, i| {
        const val = mix(@as(u64, i) +% 0x94d049bb133111eb);

        if (exact.get(k)) |eid| {
            fm_vals.items[eid] = val;
            acc = fold(acc, 1);

            continue;
        }

        const eid: u32 = @intCast(fm_keys.items.len);

        try fm_keys.append(allocator, k);
        try fm_vals.append(allocator, val);
        try exact.put(k, eid);

        var local_grams: [16]u32 = undefined;
        var ng: usize = 0;

        if (k.len >= 3) {
            for (0..k.len - 2) |j| {
                const g = (@as(u32, k[j]) << 16) | (@as(u32, k[j + 1]) << 8) | k[j + 2];
                var dup = false;

                for (local_grams[0..ng]) |prev_g| {
                    if (prev_g == g) {
                        dup = true;

                        break;
                    }
                }

                if (!dup) {
                    local_grams[ng] = g;
                    ng += 1;
                    const gop = try gram_head.getOrPut(g);

                    if (!gop.found_existing) gop.value_ptr.* = none_u32;

                    const node: u32 = @intCast(gram_entry.items.len);

                    try gram_entry.append(allocator, eid);
                    try gram_next.append(allocator, gop.value_ptr.*);

                    gop.value_ptr.* = node;
                }
            }
        }

        acc = fold(acc, 0);
    }

    const Hit = struct { key: []const u8, val: u64, dist: u32 };
    var seen = try allocator.alloc(bool, fm_keys.items.len);

    defer allocator.free(seen);
    @memset(seen, false);

    var touched = std.ArrayList(u32).empty;

    defer touched.deinit(allocator);

    var hits = std.ArrayList(Hit).empty;

    defer hits.deinit(allocator);

    var mut_buf: [16]u8 = undefined;

    for (0..400) |q| {
        const r = mix(@as(u64, q) +% 0x517cc1b727220a95);
        const query = mutateFuzzyKey(keys[r % key_count], r, &mut_buf);
        const scan_all = query.len < 3 or 2 > (query.len - 3) / 3;

        hits.clearRetainingCapacity();

        if (scan_all) {
            for (fm_keys.items, 0..) |k, i| {
                const dist = myersDistance(query, k);

                if (dist <= 2) {
                    try hits.append(allocator, .{ .key = k, .val = fm_vals.items[i], .dist = dist });
                }
            }
        } else {
            touched.clearRetainingCapacity();

            if (exact.get(query)) |eid| {
                seen[eid] = true;

                try touched.append(allocator, eid);
                try hits.append(allocator, .{ .key = fm_keys.items[eid], .val = fm_vals.items[eid], .dist = 0 });
            }

            for (0..query.len - 2) |j| {
                const g = (@as(u32, query[j]) << 16) | (@as(u32, query[j + 1]) << 8) | query[j + 2];
                var node = gram_head.get(g) orelse none_u32;

                while (node != none_u32) {
                    const eid = gram_entry.items[node];

                    if (!seen[eid]) {
                        seen[eid] = true;

                        try touched.append(allocator, eid);

                        const dist = myersDistance(query, fm_keys.items[eid]);

                        if (dist <= 2) {
                            try hits.append(allocator, .{ .key = fm_keys.items[eid], .val = fm_vals.items[eid], .dist = dist });
                        }
                    }

                    node = gram_next.items[node];
                }
            }

            for (touched.items) |eid| seen[eid] = false;
        }

        std.mem.sort(Hit, hits.items, {}, struct {
            fn lt(_: void, a: Hit, b: Hit) bool {
                if (a.dist != b.dist) return a.dist < b.dist;

                return std.mem.order(u8, a.key, b.key) == .lt;
            }
        }.lt);

        const take = @min(hits.items.len, 3);
        var d_sum: u64 = 0;
        var v_sum: u64 = 0;

        for (hits.items[0..take]) |h| {
            d_sum +%= h.dist;
            v_sum +%= h.val;
        }

        acc = fold(acc, take);
        acc = fold(acc, d_sum);
        acc = fold(acc, v_sum);
    }

    for (0..200) |q| {
        const r = mix(@as(u64, q) +% 0x2545f4914f6cdd1d);
        const base = keys[r % key_count];
        const q_key = if ((q & 1) == 0) base else mutateFuzzyKey(base, r, &mut_buf);
        const found: u64 = if (exact.get(q_key)) |eid| fm_vals.items[eid] else 0;
        acc = fold(acc, found);
    }

    return acc;
}

pub fn rowIntervalTreeStab(allocator: std.mem.Allocator) !u64 {
    const n: usize = 4096;
    const Item = struct { lo: f64, hi: f64, orig: u32 };
    const items = try allocator.alloc(Item, n);

    defer allocator.free(items);

    for (items, 0..) |*it, i| {
        const r = mix(@as(u64, i) +% 0x9e3779b97f4a7c15);
        const lo: f64 = @floatFromInt(r & 16383);
        const hi: f64 = lo + @as(f64, @floatFromInt((r >> 16) & 511));
        it.* = .{ .lo = lo, .hi = hi, .orig = @intCast(i) };
    }

    std.mem.sort(Item, items, {}, struct {
        fn lt(_: void, a: Item, b: Item) bool {
            if (a.lo != b.lo) return a.lo < b.lo;
            if (a.hi != b.hi) return a.hi < b.hi;

            return a.orig < b.orig;
        }
    }.lt);

    const lows = try allocator.alloc(f64, n);

    defer allocator.free(lows);

    const highs = try allocator.alloc(f64, n);

    defer allocator.free(highs);

    const max_highs = try allocator.alloc(f64, n);

    defer allocator.free(max_highs);

    const origs = try allocator.alloc(u32, n);

    defer allocator.free(origs);

    const lefts = try allocator.alloc(u32, n);

    defer allocator.free(lefts);

    const rights = try allocator.alloc(u32, n);

    defer allocator.free(rights);

    for (items, 0..) |it, i| {
        lows[i] = it.lo;
        highs[i] = it.hi;
        max_highs[i] = it.hi;
        origs[i] = it.orig;
        lefts[i] = none_u32;
        rights[i] = none_u32;
    }

    const Frame = struct { lo: usize, hi: usize, parent: u32, is_left: bool };
    var build_stack = std.ArrayList(Frame).empty;

    defer build_stack.deinit(allocator);

    var order = std.ArrayList(u32).empty;

    defer order.deinit(allocator);

    try build_stack.append(allocator, .{ .lo = 0, .hi = n, .parent = none_u32, .is_left = false });

    var root: u32 = none_u32;

    while (build_stack.pop()) |fr| {
        if (fr.lo >= fr.hi) continue;

        const mid = fr.lo + ((fr.hi - fr.lo) >> 1);
        const m_u32: u32 = @intCast(mid);

        if (fr.parent == none_u32) {
            root = m_u32;
        } else if (fr.is_left) {
            lefts[fr.parent] = m_u32;
        } else {
            rights[fr.parent] = m_u32;
        }

        try order.append(allocator, m_u32);
        try build_stack.append(allocator, .{ .lo = mid + 1, .hi = fr.hi, .parent = m_u32, .is_left = false });
        try build_stack.append(allocator, .{ .lo = fr.lo, .hi = mid, .parent = m_u32, .is_left = true });
    }

    var oi = order.items.len;

    while (oi > 0) {
        oi -= 1;
        const node = order.items[oi];
        var mh = highs[node];
        const l = lefts[node];
        const r = rights[node];

        if (l != none_u32 and max_highs[l] > mh) mh = max_highs[l];
        if (r != none_u32 and max_highs[r] > mh) mh = max_highs[r];

        max_highs[node] = mh;
    }

    var q_stack = std.ArrayList(u32).empty;

    defer q_stack.deinit(allocator);

    var acc: u64 = fnv_init;

    for (0..5000) |q| {
        const pt: f64 = @floatFromInt(mix(@as(u64, q) +% 0x517cc1b727220a95) & 16383);
        var count: u64 = 0;
        var xr: u64 = 0;

        q_stack.clearRetainingCapacity();

        try q_stack.append(allocator, root);

        while (q_stack.pop()) |node| {
            if (max_highs[node] < pt) continue;

            if (lows[node] <= pt and pt <= highs[node]) {
                count += 1;
                xr ^= origs[node];
            }

            const l = lefts[node];
            const r = rights[node];

            if (r != none_u32 and lows[node] <= pt) try q_stack.append(allocator, r);
            if (l != none_u32 and max_highs[l] >= pt) try q_stack.append(allocator, l);
        }

        acc = fold(fold(acc, count), xr);
    }

    for (0..2000) |q| {
        const r = mix(@as(u64, q) +% 0x2545f4914f6cdd1d);
        const q_lo: f64 = @floatFromInt(r & 16383);
        const q_hi: f64 = q_lo + @as(f64, @floatFromInt(1 + ((r >> 16) & 63)));
        var count: u64 = 0;
        var xr: u64 = 0;

        q_stack.clearRetainingCapacity();

        try q_stack.append(allocator, root);

        while (q_stack.pop()) |node| {
            if (max_highs[node] < q_lo) continue;

            if (lows[node] <= q_hi and highs[node] >= q_lo) {
                count += 1;
                xr ^= origs[node];
            }

            const l = lefts[node];
            const rn = rights[node];

            if (rn != none_u32 and lows[node] <= q_hi) try q_stack.append(allocator, rn);
            if (l != none_u32 and max_highs[l] >= q_lo) try q_stack.append(allocator, l);
        }

        acc = fold(fold(acc, count), xr);
    }

    return acc;
}

fn quickselect2d(indices: []u32, xs: []const f64, ys: []const f64, lo0: usize, hi0: usize, target: usize, axis: u8) void {
    var lo = lo0;
    var hi = hi0;

    while (lo < hi) {
        const mid = lo + ((hi - lo) >> 1);
        const pivot = if (axis == 0) xs[indices[mid]] else ys[indices[mid]];

        std.mem.swap(u32, &indices[mid], &indices[hi]);

        var store = lo;
        var i = lo;

        while (i < hi) : (i += 1) {
            const v = if (axis == 0) xs[indices[i]] else ys[indices[i]];

            if (v < pivot) {
                std.mem.swap(u32, &indices[store], &indices[i]);

                store += 1;
            }
        }

        std.mem.swap(u32, &indices[store], &indices[hi]);

        if (store == target) return;

        if (store < target) {
            lo = store + 1;
        } else {
            if (store == 0) return;

            hi = store - 1;
        }
    }
}

fn kdEarlier(ad: f64, ao: u32, bd: f64, bo: u32) bool {
    if (ad < bd) return true;

    return ad == bd and ao < bo;
}

pub fn rowKdTreeKnn(allocator: std.mem.Allocator) !u64 {
    const n: usize = 4096;
    const raw_x = try allocator.alloc(f64, n);

    defer allocator.free(raw_x);

    const raw_y = try allocator.alloc(f64, n);

    defer allocator.free(raw_y);

    const indices = try allocator.alloc(u32, n);

    defer allocator.free(indices);

    for (0..n) |i| {
        const r = mix(@as(u64, i) +% 0x9e3779b97f4a7c15);

        raw_x[i] = @floatFromInt(r & 4095);
        raw_y[i] = @floatFromInt((r >> 12) & 4095);
        indices[i] = @intCast(i);
    }

    const t_x = try allocator.alloc(f64, n);

    defer allocator.free(t_x);

    const t_y = try allocator.alloc(f64, n);

    defer allocator.free(t_y);

    const t_orig = try allocator.alloc(u32, n);

    defer allocator.free(t_orig);

    const t_axis = try allocator.alloc(u8, n);

    defer allocator.free(t_axis);

    const t_left = try allocator.alloc(u32, n);

    defer allocator.free(t_left);

    const t_right = try allocator.alloc(u32, n);

    defer allocator.free(t_right);

    @memset(t_left, none_u32);
    @memset(t_right, none_u32);

    const BuildFrame = struct { lo: usize, hi: usize, depth: u32, parent: u32, is_left: bool };
    var bstack = std.ArrayList(BuildFrame).empty;

    defer bstack.deinit(allocator);

    try bstack.append(allocator, .{ .lo = 0, .hi = n, .depth = 0, .parent = none_u32, .is_left = false });

    var root: u32 = none_u32;
    var node_count: u32 = 0;

    while (bstack.pop()) |fr| {
        if (fr.lo >= fr.hi) continue;

        const axis: u8 = @intCast(fr.depth & 1);
        const mid = fr.lo + ((fr.hi - fr.lo) >> 1);

        quickselect2d(indices, raw_x, raw_y, fr.lo, fr.hi - 1, mid, axis);

        const orig = indices[mid];
        const nid = node_count;
        node_count += 1;
        t_x[nid] = raw_x[orig];
        t_y[nid] = raw_y[orig];
        t_orig[nid] = orig;
        t_axis[nid] = axis;

        if (fr.parent == none_u32) {
            root = nid;
        } else if (fr.is_left) {
            t_left[fr.parent] = nid;
        } else {
            t_right[fr.parent] = nid;
        }

        if (mid + 1 < fr.hi) {
            try bstack.append(allocator, .{ .lo = mid + 1, .hi = fr.hi, .depth = fr.depth + 1, .parent = nid, .is_left = false });
        }

        if (fr.lo < mid) {
            try bstack.append(allocator, .{ .lo = fr.lo, .hi = mid, .depth = fr.depth + 1, .parent = nid, .is_left = true });
        }
    }

    var qstack = std.ArrayList(struct { node: u32, min_sq: f64 }).empty;

    defer qstack.deinit(allocator);

    var acc: u64 = fnv_init;

    for (0..2000) |q| {
        const r = mix(@as(u64, q) +% 0x517cc1b727220a95);
        const qx: f64 = @floatFromInt(r & 4095);
        const qy: f64 = @floatFromInt((r >> 12) & 4095);
        var best_d: f64 = std.math.floatMax(f64);
        var best_o: u32 = none_u32;

        qstack.clearRetainingCapacity();

        try qstack.append(allocator, .{ .node = root, .min_sq = 0.0 });

        while (qstack.pop()) |fr| {
            if (best_o != none_u32 and fr.min_sq > best_d) continue;

            const nid = fr.node;
            const dx = qx - t_x[nid];
            const dy = qy - t_y[nid];
            const d_sq = dx * dx + dy * dy;
            const orig = t_orig[nid];

            if (best_o == none_u32 or kdEarlier(d_sq, orig, best_d, best_o)) {
                best_d = d_sq;
                best_o = orig;
            }

            const diff = if (t_axis[nid] == 0) dx else dy;
            const plane_sq = diff * diff;
            const near_c = if (diff <= 0.0) t_left[nid] else t_right[nid];
            const far_c = if (diff <= 0.0) t_right[nid] else t_left[nid];

            if (far_c != none_u32 and plane_sq <= best_d) {
                try qstack.append(allocator, .{ .node = far_c, .min_sq = plane_sq });
            }

            if (near_c != none_u32) {
                try qstack.append(allocator, .{ .node = near_c, .min_sq = 0.0 });
            }
        }

        acc = fold(fold(acc, best_o), roundToU64(best_d));
    }

    for (0..500) |q| {
        const r = mix(@as(u64, q) +% 0x2545f4914f6cdd1d);
        const qx: f64 = @floatFromInt(r & 4095);
        const qy: f64 = @floatFromInt((r >> 12) & 4095);
        var top_d: [5]f64 = undefined;
        var top_o: [5]u32 = undefined;
        var top_len: usize = 0;

        qstack.clearRetainingCapacity();

        try qstack.append(allocator, .{ .node = root, .min_sq = 0.0 });

        while (qstack.pop()) |fr| {
            if (top_len == 5 and fr.min_sq > top_d[4]) continue;

            const nid = fr.node;
            const dx = qx - t_x[nid];
            const dy = qy - t_y[nid];
            const d_sq = dx * dx + dy * dy;
            const orig = t_orig[nid];

            if (top_len < 5 or kdEarlier(d_sq, orig, top_d[4], top_o[4])) {
                var pos: usize = if (top_len < 5) top_len else 4;

                if (top_len < 5) top_len += 1;

                top_d[pos] = d_sq;
                top_o[pos] = orig;

                while (pos > 0 and kdEarlier(top_d[pos], top_o[pos], top_d[pos - 1], top_o[pos - 1])) {
                    std.mem.swap(f64, &top_d[pos], &top_d[pos - 1]);
                    std.mem.swap(u32, &top_o[pos], &top_o[pos - 1]);

                    pos -= 1;
                }
            }

            const diff = if (t_axis[nid] == 0) dx else dy;
            const plane_sq = diff * diff;
            const near_c = if (diff <= 0.0) t_left[nid] else t_right[nid];
            const far_c = if (diff <= 0.0) t_right[nid] else t_left[nid];

            if (far_c != none_u32 and (top_len < 5 or plane_sq <= top_d[4])) {
                try qstack.append(allocator, .{ .node = far_c, .min_sq = plane_sq });
            }

            if (near_c != none_u32) {
                try qstack.append(allocator, .{ .node = near_c, .min_sq = 0.0 });
            }
        }

        for (0..top_len) |j| {
            acc = fold(fold(acc, top_o[j]), roundToU64(top_d[j]));
        }
    }

    var rstack = std.ArrayList(u32).empty;

    defer rstack.deinit(allocator);

    const rad_sq: f64 = 128.0 * 128.0;

    for (0..500) |q| {
        const r = mix(@as(u64, q) +% 0x3c6ef372fe94f82b);
        const qx: f64 = @floatFromInt(r & 4095);
        const qy: f64 = @floatFromInt((r >> 12) & 4095);
        var count: u64 = 0;
        var xr: u64 = 0;

        rstack.clearRetainingCapacity();

        try rstack.append(allocator, root);

        while (rstack.pop()) |nid| {
            const dx = qx - t_x[nid];
            const dy = qy - t_y[nid];

            if (dx * dx + dy * dy <= rad_sq) {
                count += 1;
                xr ^= t_orig[nid];
            }

            const diff = if (t_axis[nid] == 0) dx else dy;
            const near_c = if (diff <= 0.0) t_left[nid] else t_right[nid];
            const far_c = if (diff <= 0.0) t_right[nid] else t_left[nid];

            if (far_c != none_u32 and diff * diff <= rad_sq) try rstack.append(allocator, far_c);
            if (near_c != none_u32) try rstack.append(allocator, near_c);
        }

        acc = fold(fold(acc, count), xr);
    }

    return acc;
}

inline fn makeClusterHash(idx: u64, seed: u64) u64 {
    const base = mix((idx & 15) +% 0x9e3779b97f4a7c15);
    const r = mix(idx +% seed);
    const f0 = @as(u64, 1) << @as(u6, @truncate(r));
    const f1 = @as(u64, 1) << @as(u6, @truncate(r >> 8));
    const f2 = @as(u64, 1) << @as(u6, @truncate(r >> 16));
    const f3 = @as(u64, 1) << @as(u6, @truncate(r >> 24));

    return base ^ f0 ^ f1 ^ f2 ^ f3;
}

pub fn rowBkTreeHamming(allocator: std.mem.Allocator) !u64 {
    const n: usize = 2048;
    const keys = try allocator.alloc(u64, n);

    defer allocator.free(keys);

    const vals = try allocator.alloc(u64, n);

    defer allocator.free(vals);

    const first_edge = try allocator.alloc(u32, n);

    defer allocator.free(first_edge);

    const edge_dist = try allocator.alloc(u32, n);

    defer allocator.free(edge_dist);

    const edge_child = try allocator.alloc(u32, n);

    defer allocator.free(edge_child);

    const edge_next = try allocator.alloc(u32, n);

    defer allocator.free(edge_next);

    var node_count: u32 = 0;
    var edge_count: u32 = 0;
    var acc: u64 = fnv_init;

    for (0..n) |i| {
        const key = makeClusterHash(i, 0x1122334455667788);

        if (node_count == 0) {
            keys[0] = key;
            vals[0] = i;
            first_edge[0] = none_u32;
            node_count = 1;
            acc = fold(acc, 0);

            continue;
        }

        var cur: u32 = 0;
        var updated = false;

        while (true) {
            const d: u32 = @popCount(key ^ keys[cur]);

            if (d == 0) {
                vals[cur] = i;
                updated = true;

                break;
            }

            var e = first_edge[cur];
            var found: u32 = none_u32;

            while (e != none_u32) {
                if (edge_dist[e] == d) {
                    found = edge_child[e];

                    break;
                }

                e = edge_next[e];
            }

            if (found != none_u32) {
                cur = found;
            } else {
                const nid = node_count;
                node_count += 1;
                keys[nid] = key;
                vals[nid] = i;
                first_edge[nid] = none_u32;
                const eid = edge_count;
                edge_count += 1;
                edge_dist[eid] = d;
                edge_child[eid] = nid;
                edge_next[eid] = first_edge[cur];
                first_edge[cur] = eid;

                break;
            }
        }

        acc = fold(acc, if (updated) 1 else 0);
    }

    var stack = std.ArrayList(u32).empty;

    defer stack.deinit(allocator);

    for (0..1000) |q| {
        const query = makeClusterHash(q, 0x7766554433221100);
        var count: u64 = 0;
        var xr: u64 = 0;

        stack.clearRetainingCapacity();

        try stack.append(allocator, 0);

        while (stack.pop()) |nid| {
            const d: u32 = @popCount(query ^ keys[nid]);

            if (d <= 8) {
                count += 1;
                xr ^= (@as(u64, d) ^ vals[nid]);
            }

            const lo: u32 = if (d > 8) d - 8 else 0;
            const hi: u32 = d + 8;
            var e = first_edge[nid];

            while (e != none_u32) {
                const ed = edge_dist[e];

                if (ed >= lo and ed <= hi) try stack.append(allocator, edge_child[e]);

                e = edge_next[e];
            }
        }

        acc = fold(fold(acc, count), xr);
    }

    return acc;
}

inline fn l1Dist4(coords: []const f64, idx: usize, q0: f64, q1: f64, q2: f64, q3: f64) f64 {
    const b = idx * 4;

    return @abs(coords[b] - q0) + @abs(coords[b + 1] - q1) + @abs(coords[b + 2] - q2) + @abs(coords[b + 3] - q3);
}

fn quickselectVp(indices: []u32, dists: []f64, lo0: usize, hi0: usize, target: usize) void {
    var lo = lo0;
    var hi = hi0;

    while (lo < hi) {
        const mid = lo + ((hi - lo) >> 1);
        const pivot = dists[mid];

        std.mem.swap(u32, &indices[mid], &indices[hi]);
        std.mem.swap(f64, &dists[mid], &dists[hi]);

        var store = lo;
        var i = lo;

        while (i < hi) : (i += 1) {
            if (dists[i] < pivot) {
                std.mem.swap(u32, &indices[store], &indices[i]);
                std.mem.swap(f64, &dists[store], &dists[i]);

                store += 1;
            }
        }

        std.mem.swap(u32, &indices[store], &indices[hi]);
        std.mem.swap(f64, &dists[store], &dists[hi]);

        if (store == target) return;

        if (store < target) {
            lo = store + 1;
        } else {
            if (store == 0) return;

            hi = store - 1;
        }
    }
}

pub fn rowVpTreeMetric(allocator: std.mem.Allocator) !u64 {
    const n: usize = 2048;
    const coords = try allocator.alloc(f64, n * 4);

    defer allocator.free(coords);

    const indices = try allocator.alloc(u32, n);

    defer allocator.free(indices);

    const dists = try allocator.alloc(f64, n);

    defer allocator.free(dists);

    for (0..n) |i| {
        const r = mix(@as(u64, i) +% 0x9e3779b97f4a7c15);
        const b = i * 4;
        coords[b] = @floatFromInt(r & 255);
        coords[b + 1] = @floatFromInt((r >> 8) & 255);
        coords[b + 2] = @floatFromInt((r >> 16) & 255);
        coords[b + 3] = @floatFromInt((r >> 24) & 255);
        indices[i] = @intCast(i);
    }

    const vp_orig = try allocator.alloc(u32, n);

    defer allocator.free(vp_orig);

    const vp_tau = try allocator.alloc(f64, n);

    defer allocator.free(vp_tau);

    const vp_left = try allocator.alloc(u32, n);

    defer allocator.free(vp_left);

    const vp_right = try allocator.alloc(u32, n);

    defer allocator.free(vp_right);

    @memset(vp_left, none_u32);
    @memset(vp_right, none_u32);

    const Frame = struct { lo: usize, hi: usize, parent: u32, is_left: bool };
    var bstack = std.ArrayList(Frame).empty;

    defer bstack.deinit(allocator);

    try bstack.append(allocator, .{ .lo = 0, .hi = n, .parent = none_u32, .is_left = false });

    var root: u32 = none_u32;
    var node_count: u32 = 0;

    while (bstack.pop()) |fr| {
        if (fr.lo >= fr.hi) continue;

        const orig = indices[fr.lo];
        const nid = node_count;
        node_count += 1;
        vp_orig[nid] = orig;
        vp_tau[nid] = 0.0;

        if (fr.parent == none_u32) {
            root = nid;
        } else if (fr.is_left) {
            vp_left[fr.parent] = nid;
        } else {
            vp_right[fr.parent] = nid;
        }

        const rest_lo = fr.lo + 1;

        if (rest_lo >= fr.hi) continue;

        const b = @as(usize, orig) * 4;
        const p0 = coords[b];
        const p1 = coords[b + 1];
        const p2 = coords[b + 2];
        const p3 = coords[b + 3];

        for (rest_lo..fr.hi) |i| {
            dists[i] = l1Dist4(coords, indices[i], p0, p1, p2, p3);
        }

        const mid = rest_lo + ((fr.hi - rest_lo) >> 1);

        quickselectVp(indices, dists, rest_lo, fr.hi - 1, mid);

        vp_tau[nid] = dists[mid];

        if (mid < fr.hi) {
            try bstack.append(allocator, .{ .lo = mid, .hi = fr.hi, .parent = nid, .is_left = false });
        }

        if (rest_lo < mid) {
            try bstack.append(allocator, .{ .lo = rest_lo, .hi = mid, .parent = nid, .is_left = true });
        }
    }

    var qstack = std.ArrayList(u32).empty;

    defer qstack.deinit(allocator);

    var acc: u64 = fnv_init;

    for (0..500) |q| {
        const r = mix(@as(u64, q) +% 0x517cc1b727220a95);
        const q0: f64 = @floatFromInt(r & 255);
        const q1: f64 = @floatFromInt((r >> 8) & 255);
        const q2: f64 = @floatFromInt((r >> 16) & 255);
        const q3: f64 = @floatFromInt((r >> 24) & 255);
        var top_d: [5]f64 = undefined;
        var top_o: [5]u32 = undefined;
        var top_len: usize = 0;

        qstack.clearRetainingCapacity();

        try qstack.append(allocator, root);

        while (qstack.pop()) |nid| {
            const orig = vp_orig[nid];
            const d = l1Dist4(coords, orig, q0, q1, q2, q3);

            if (top_len < 5 or kdEarlier(d, orig, top_d[4], top_o[4])) {
                var pos: usize = if (top_len < 5) top_len else 4;

                if (top_len < 5) top_len += 1;

                top_d[pos] = d;
                top_o[pos] = orig;

                while (pos > 0 and kdEarlier(top_d[pos], top_o[pos], top_d[pos - 1], top_o[pos - 1])) {
                    std.mem.swap(f64, &top_d[pos], &top_d[pos - 1]);
                    std.mem.swap(u32, &top_o[pos], &top_o[pos - 1]);

                    pos -= 1;
                }
            }

            const l = vp_left[nid];
            const rn = vp_right[nid];

            if (l == none_u32 and rn == none_u32) continue;

            const tau = vp_tau[nid];
            const bound = if (top_len == 5) top_d[4] else std.math.floatMax(f64);

            if (d < tau) {
                if (rn != none_u32 and (top_len < 5 or d + bound >= tau)) try qstack.append(allocator, rn);
                if (l != none_u32 and (top_len < 5 or d - bound <= tau)) try qstack.append(allocator, l);
            } else {
                if (l != none_u32 and (top_len < 5 or d - bound <= tau)) try qstack.append(allocator, l);
                if (rn != none_u32 and (top_len < 5 or d + bound >= tau)) try qstack.append(allocator, rn);
            }
        }

        for (0..top_len) |j| {
            acc = fold(fold(acc, top_o[j]), roundToU64(top_d[j]));
        }
    }

    for (0..500) |q| {
        const r = mix(@as(u64, q) +% 0x2545f4914f6cdd1d);
        const q0: f64 = @floatFromInt(r & 255);
        const q1: f64 = @floatFromInt((r >> 8) & 255);
        const q2: f64 = @floatFromInt((r >> 16) & 255);
        const q3: f64 = @floatFromInt((r >> 24) & 255);
        const radius: f64 = 120.0;
        var count: u64 = 0;
        var xr: u64 = 0;

        qstack.clearRetainingCapacity();

        try qstack.append(allocator, root);

        while (qstack.pop()) |nid| {
            const orig = vp_orig[nid];
            const d = l1Dist4(coords, orig, q0, q1, q2, q3);

            if (d <= radius) {
                count += 1;
                xr ^= orig;
            }

            const l = vp_left[nid];
            const rn = vp_right[nid];
            const tau = vp_tau[nid];

            if (rn != none_u32 and d + radius >= tau) try qstack.append(allocator, rn);
            if (l != none_u32 and d - radius <= tau) try qstack.append(allocator, l);
        }

        acc = fold(fold(acc, count), xr);
    }

    return acc;
}
