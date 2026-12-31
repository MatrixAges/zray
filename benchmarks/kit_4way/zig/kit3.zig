const std = @import("std");
const fnv_init: u64 = 0xcbf29ce484222325;
const fnv_prime: u64 = 0x100000001b3;
const none_node: u32 = std.math.maxInt(u32);
const max_keys: u32 = 15;
const min_keys: u32 = 7;
const key_stride: usize = 15;
const child_stride: usize = 16;
const skip_max_level: usize = 16;

inline fn mix(x0: u64) u64 {
    var x = x0;
    x = (x ^ (x >> 30)) *% 0xbf58476d1ce4e5b9;
    x = (x ^ (x >> 27)) *% 0x94d049bb133111eb;

    return x ^ (x >> 31);
}

inline fn fold(acc: u64, x: u64) u64 {
    return (acc ^ x) *% fnv_prime;
}

inline fn signedToU64(x: i64) u64 {
    return @bitCast(x);
}

inline fn keyShiftU64(k: i64) u64 {
    return @intCast(k + 65536);
}

const BNodeMeta = struct {
    len: u32,
    subtree_size: u32,
    is_leaf: bool,
};

fn bFindPos(keys: []const i64, node: u32, len: u32, key: i64) u32 {
    const base = @as(usize, node) * key_stride;
    var lo: u32 = 0;
    var hi: u32 = len;

    while (lo < hi) {
        const mid = lo + ((hi - lo) >> 1);

        if (keys[base + mid] < key) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }

    return lo;
}

fn bFindUpper(keys: []const i64, node: u32, len: u32, key: i64) u32 {
    const base = @as(usize, node) * key_stride;
    var lo: u32 = 0;
    var hi: u32 = len;

    while (lo < hi) {
        const mid = lo + ((hi - lo) >> 1);

        if (keys[base + mid] <= key) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }

    return lo;
}

const OrderedMapU64 = struct {
    node_meta: std.ArrayList(BNodeMeta) = .empty,
    node_keys: std.ArrayList(i64) = .empty,
    node_vals: std.ArrayList(u32) = .empty,
    node_children: std.ArrayList(u32) = .empty,
    free_nodes: std.ArrayList(u32) = .empty,
    values: std.ArrayList(?u64) = .empty,
    free_vals: std.ArrayList(u32) = .empty,
    root: u32 = none_node,
    size: u64 = 0,
    fn deinit(self: *OrderedMapU64, allocator: std.mem.Allocator) void {
        self.node_meta.deinit(allocator);
        self.node_keys.deinit(allocator);
        self.node_vals.deinit(allocator);
        self.node_children.deinit(allocator);
        self.free_nodes.deinit(allocator);
        self.values.deinit(allocator);
        self.free_vals.deinit(allocator);
    }
    fn allocNode(self: *OrderedMapU64, allocator: std.mem.Allocator, is_leaf: bool) !u32 {
        if (self.free_nodes.pop()) |reused| {
            self.node_meta.items[reused] = .{ .len = 0, .subtree_size = 0, .is_leaf = is_leaf };

            const kb = @as(usize, reused) * key_stride;
            const cb = @as(usize, reused) * child_stride;

            @memset(self.node_keys.items[kb .. kb + key_stride], 0);
            @memset(self.node_vals.items[kb .. kb + key_stride], none_node);
            @memset(self.node_children.items[cb .. cb + child_stride], none_node);

            return reused;
        }

        const idx: u32 = @intCast(self.node_meta.items.len);

        try self.node_meta.append(allocator, .{ .len = 0, .subtree_size = 0, .is_leaf = is_leaf });
        try self.node_keys.appendNTimes(allocator, 0, key_stride);
        try self.node_vals.appendNTimes(allocator, none_node, key_stride);
        try self.node_children.appendNTimes(allocator, none_node, child_stride);

        return idx;
    }
    fn allocVal(self: *OrderedMapU64, allocator: std.mem.Allocator, value: u64) !u32 {
        if (self.free_vals.pop()) |reused| {
            self.values.items[reused] = value;

            return reused;
        }

        const idx: u32 = @intCast(self.values.items.len);

        try self.values.append(allocator, value);

        return idx;
    }
    fn freeVal(self: *OrderedMapU64, allocator: std.mem.Allocator, vslot: u32) !?u64 {
        if (vslot == none_node) return null;

        const out = self.values.items[vslot];

        self.values.items[vslot] = null;

        try self.free_vals.append(allocator, vslot);

        return out;
    }
    fn recomputeSize(self: *OrderedMapU64, node: u32) void {
        const meta = &self.node_meta.items[node];
        var total: u32 = meta.len;

        if (!meta.is_leaf) {
            const cb = @as(usize, node) * child_stride;
            var i: u32 = 0;

            while (i <= meta.len) : (i += 1) {
                const c = self.node_children.items[cb + i];

                if (c != none_node) total += self.node_meta.items[c].subtree_size;
            }
        }

        meta.subtree_size = total;
    }
    fn splitChild(self: *OrderedMapU64, allocator: std.mem.Allocator, parent: u32, idx: u32) !void {
        const pb = @as(usize, parent) * key_stride;
        const pc = @as(usize, parent) * child_stride;
        const left = self.node_children.items[pc + idx];
        const right = try self.allocNode(allocator, self.node_meta.items[left].is_leaf);
        const lb = @as(usize, left) * key_stride;
        const lc = @as(usize, left) * child_stride;
        const rb = @as(usize, right) * key_stride;
        const rc = @as(usize, right) * child_stride;
        const mid = min_keys;
        var j: u32 = 0;

        while (j < min_keys) : (j += 1) {
            self.node_keys.items[rb + j] = self.node_keys.items[lb + mid + 1 + j];
            self.node_vals.items[rb + j] = self.node_vals.items[lb + mid + 1 + j];
            self.node_keys.items[lb + mid + 1 + j] = 0;
            self.node_vals.items[lb + mid + 1 + j] = none_node;
        }

        if (!self.node_meta.items[left].is_leaf) {
            j = 0;

            while (j <= min_keys) : (j += 1) {
                self.node_children.items[rc + j] = self.node_children.items[lc + mid + 1 + j];
                self.node_children.items[lc + mid + 1 + j] = none_node;
            }
        }

        const promoted_k = self.node_keys.items[lb + mid];
        const promoted_v = self.node_vals.items[lb + mid];

        self.node_keys.items[lb + mid] = 0;
        self.node_vals.items[lb + mid] = none_node;
        self.node_meta.items[left].len = min_keys;
        self.node_meta.items[right].len = min_keys;
        const plen = self.node_meta.items[parent].len;
        var s: u32 = plen;

        while (s > idx) : (s -= 1) {
            self.node_keys.items[pb + s] = self.node_keys.items[pb + s - 1];
            self.node_vals.items[pb + s] = self.node_vals.items[pb + s - 1];
            self.node_children.items[pc + s + 1] = self.node_children.items[pc + s];
        }

        self.node_keys.items[pb + idx] = promoted_k;
        self.node_vals.items[pb + idx] = promoted_v;
        self.node_children.items[pc + idx + 1] = right;
        self.node_meta.items[parent].len = plen + 1;

        self.recomputeSize(left);
        self.recomputeSize(right);
        self.recomputeSize(parent);
    }
    fn get(self: *const OrderedMapU64, key: i64) ?u64 {
        var cur = self.root;

        while (cur != none_node) {
            const meta = self.node_meta.items[cur];
            const pos = bFindPos(self.node_keys.items, cur, meta.len, key);
            const kb = @as(usize, cur) * key_stride;

            if (pos < meta.len and self.node_keys.items[kb + pos] == key) {
                const vslot = self.node_vals.items[kb + pos];

                return if (vslot == none_node) null else self.values.items[vslot];
            }

            if (meta.is_leaf) return null;

            cur = self.node_children.items[@as(usize, cur) * child_stride + pos];
        }

        return null;
    }
    fn put(self: *OrderedMapU64, allocator: std.mem.Allocator, key: i64, value: u64) !bool {
        if (self.root == none_node) {
            const root = try self.allocNode(allocator, true);
            const vslot = try self.allocVal(allocator, value);
            const kb = @as(usize, root) * key_stride;

            self.node_keys.items[kb] = key;
            self.node_vals.items[kb] = vslot;
            self.node_meta.items[root] = .{ .len = 1, .subtree_size = 1, .is_leaf = true };
            self.root = root;
            self.size = 1;

            return false;
        }

        if (self.node_meta.items[self.root].len == max_keys) {
            const old_root = self.root;
            const new_root = try self.allocNode(allocator, false);

            self.node_children.items[@as(usize, new_root) * child_stride] = old_root;

            self.root = new_root;

            try self.splitChild(allocator, new_root, 0);
        }

        var path: [32]u32 = undefined;
        var path_len: usize = 0;
        var cur = self.root;

        while (true) {
            const meta = self.node_meta.items[cur];
            var pos = bFindPos(self.node_keys.items, cur, meta.len, key);
            const kb = @as(usize, cur) * key_stride;

            if (pos < meta.len and self.node_keys.items[kb + pos] == key) {
                const vslot = self.node_vals.items[kb + pos];

                self.values.items[vslot] = value;

                return true;
            }

            if (meta.is_leaf) {
                const vslot = try self.allocVal(allocator, value);
                var i: u32 = meta.len;

                while (i > pos) : (i -= 1) {
                    self.node_keys.items[kb + i] = self.node_keys.items[kb + i - 1];
                    self.node_vals.items[kb + i] = self.node_vals.items[kb + i - 1];
                }

                self.node_keys.items[kb + pos] = key;
                self.node_vals.items[kb + pos] = vslot;
                self.node_meta.items[cur].len = meta.len + 1;
                self.node_meta.items[cur].subtree_size += 1;
                var p: usize = 0;

                while (p < path_len) : (p += 1) {
                    self.node_meta.items[path[p]].subtree_size += 1;
                }

                self.size += 1;

                return false;
            }

            const cb = @as(usize, cur) * child_stride;
            const child = self.node_children.items[cb + pos];

            if (self.node_meta.items[child].len == max_keys) {
                try self.splitChild(allocator, cur, pos);

                const promoted = self.node_keys.items[kb + pos];

                if (key == promoted) {
                    const vslot = self.node_vals.items[kb + pos];

                    self.values.items[vslot] = value;

                    return true;
                }

                if (key > promoted) pos += 1;
            }

            path[path_len] = cur;
            path_len += 1;
            cur = self.node_children.items[cb + pos];
        }
    }

    fn borrowPrev(self: *OrderedMapU64, parent: u32, pos: u32) void {
        const pb = @as(usize, parent) * key_stride;
        const pc = @as(usize, parent) * child_stride;
        const child = self.node_children.items[pc + pos];
        const sib = self.node_children.items[pc + pos - 1];
        const clen = self.node_meta.items[child].len;
        const slen = self.node_meta.items[sib].len;
        const cb = @as(usize, child) * key_stride;
        const cc = @as(usize, child) * child_stride;
        const sb = @as(usize, sib) * key_stride;
        const sc = @as(usize, sib) * child_stride;
        var i: u32 = clen;

        while (i > 0) : (i -= 1) {
            self.node_keys.items[cb + i] = self.node_keys.items[cb + i - 1];
            self.node_vals.items[cb + i] = self.node_vals.items[cb + i - 1];
        }

        if (!self.node_meta.items[child].is_leaf) {
            i = clen + 1;

            while (i > 0) : (i -= 1) {
                self.node_children.items[cc + i] = self.node_children.items[cc + i - 1];
            }

            self.node_children.items[cc] = self.node_children.items[sc + slen];
            self.node_children.items[sc + slen] = none_node;
        }

        self.node_keys.items[cb] = self.node_keys.items[pb + pos - 1];
        self.node_vals.items[cb] = self.node_vals.items[pb + pos - 1];
        self.node_keys.items[pb + pos - 1] = self.node_keys.items[sb + slen - 1];
        self.node_vals.items[pb + pos - 1] = self.node_vals.items[sb + slen - 1];
        self.node_keys.items[sb + slen - 1] = 0;
        self.node_vals.items[sb + slen - 1] = none_node;
        self.node_meta.items[child].len = clen + 1;
        self.node_meta.items[sib].len = slen - 1;

        self.recomputeSize(sib);
        self.recomputeSize(child);
        self.recomputeSize(parent);
    }

    fn borrowNext(self: *OrderedMapU64, parent: u32, pos: u32) void {
        const pb = @as(usize, parent) * key_stride;
        const pc = @as(usize, parent) * child_stride;
        const child = self.node_children.items[pc + pos];
        const sib = self.node_children.items[pc + pos + 1];
        const clen = self.node_meta.items[child].len;
        const slen = self.node_meta.items[sib].len;
        const cb = @as(usize, child) * key_stride;
        const cc = @as(usize, child) * child_stride;
        const sb = @as(usize, sib) * key_stride;
        const sc = @as(usize, sib) * child_stride;

        self.node_keys.items[cb + clen] = self.node_keys.items[pb + pos];
        self.node_vals.items[cb + clen] = self.node_vals.items[pb + pos];
        self.node_keys.items[pb + pos] = self.node_keys.items[sb];
        self.node_vals.items[pb + pos] = self.node_vals.items[sb];

        var i: u32 = 0;

        while (i + 1 < slen) : (i += 1) {
            self.node_keys.items[sb + i] = self.node_keys.items[sb + i + 1];
            self.node_vals.items[sb + i] = self.node_vals.items[sb + i + 1];
        }

        self.node_keys.items[sb + slen - 1] = 0;
        self.node_vals.items[sb + slen - 1] = none_node;

        if (!self.node_meta.items[child].is_leaf) {
            self.node_children.items[cc + clen + 1] = self.node_children.items[sc];
            i = 0;

            while (i < slen) : (i += 1) {
                self.node_children.items[sc + i] = self.node_children.items[sc + i + 1];
            }

            self.node_children.items[sc + slen] = none_node;
        }

        self.node_meta.items[child].len = clen + 1;
        self.node_meta.items[sib].len = slen - 1;

        self.recomputeSize(sib);
        self.recomputeSize(child);
        self.recomputeSize(parent);
    }

    fn mergeChildren(self: *OrderedMapU64, allocator: std.mem.Allocator, parent: u32, idx: u32) !void {
        const pb = @as(usize, parent) * key_stride;
        const pc = @as(usize, parent) * child_stride;
        const left = self.node_children.items[pc + idx];
        const right = self.node_children.items[pc + idx + 1];
        const llen = self.node_meta.items[left].len;
        const rlen = self.node_meta.items[right].len;
        const lb = @as(usize, left) * key_stride;
        const lc = @as(usize, left) * child_stride;
        const rb = @as(usize, right) * key_stride;
        const rc = @as(usize, right) * child_stride;

        self.node_keys.items[lb + llen] = self.node_keys.items[pb + idx];
        self.node_vals.items[lb + llen] = self.node_vals.items[pb + idx];

        var i: u32 = 0;

        while (i < rlen) : (i += 1) {
            self.node_keys.items[lb + llen + 1 + i] = self.node_keys.items[rb + i];
            self.node_vals.items[lb + llen + 1 + i] = self.node_vals.items[rb + i];
            self.node_keys.items[rb + i] = 0;
            self.node_vals.items[rb + i] = none_node;
        }

        if (!self.node_meta.items[left].is_leaf) {
            i = 0;

            while (i <= rlen) : (i += 1) {
                self.node_children.items[lc + llen + 1 + i] = self.node_children.items[rc + i];
                self.node_children.items[rc + i] = none_node;
            }
        }

        self.node_meta.items[left].len = llen + 1 + rlen;
        self.node_meta.items[right].len = 0;
        self.node_meta.items[right].subtree_size = 0;

        try self.free_nodes.append(allocator, right);

        const plen = self.node_meta.items[parent].len;
        var s: u32 = idx;

        while (s + 1 < plen) : (s += 1) {
            self.node_keys.items[pb + s] = self.node_keys.items[pb + s + 1];
            self.node_vals.items[pb + s] = self.node_vals.items[pb + s + 1];
            self.node_children.items[pc + s + 1] = self.node_children.items[pc + s + 2];
        }

        self.node_keys.items[pb + plen - 1] = 0;
        self.node_vals.items[pb + plen - 1] = none_node;
        self.node_children.items[pc + plen] = none_node;
        self.node_meta.items[parent].len = plen - 1;

        self.recomputeSize(left);
        self.recomputeSize(parent);
    }

    fn peekExtreme(self: *const OrderedMapU64, start: u32, go_right: bool) struct { key: i64, vslot: u32 } {
        var cur = start;

        while (!self.node_meta.items[cur].is_leaf) {
            const idx: u32 = if (go_right) self.node_meta.items[cur].len else 0;
            cur = self.node_children.items[@as(usize, cur) * child_stride + idx];
        }

        const idx: u32 = if (go_right) self.node_meta.items[cur].len - 1 else 0;
        const kb = @as(usize, cur) * key_stride;

        return .{ .key = self.node_keys.items[kb + idx], .vslot = self.node_vals.items[kb + idx] };
    }
    fn deleteKey(self: *OrderedMapU64, allocator: std.mem.Allocator, key: i64) !?u64 {
        if (self.root == none_node) return null;

        var path: [32]u32 = undefined;
        var path_len: usize = 0;
        var cur = self.root;
        var target = key;
        var removing_moved = false;
        var removed_val: ?u64 = null;

        while (true) {
            const meta = self.node_meta.items[cur];
            const pos = bFindPos(self.node_keys.items, cur, meta.len, target);
            const kb = @as(usize, cur) * key_stride;
            const cb = @as(usize, cur) * child_stride;
            const hit = pos < meta.len and self.node_keys.items[kb + pos] == target;

            if (meta.is_leaf) {
                if (hit) {
                    const vslot = self.node_vals.items[kb + pos];
                    var i: u32 = pos;

                    while (i + 1 < meta.len) : (i += 1) {
                        self.node_keys.items[kb + i] = self.node_keys.items[kb + i + 1];
                        self.node_vals.items[kb + i] = self.node_vals.items[kb + i + 1];
                    }

                    self.node_keys.items[kb + meta.len - 1] = 0;
                    self.node_vals.items[kb + meta.len - 1] = none_node;
                    self.node_meta.items[cur].len = meta.len - 1;
                    self.node_meta.items[cur].subtree_size -= 1;

                    if (!removing_moved) removed_val = try self.freeVal(allocator, vslot);

                    var p: usize = 0;

                    while (p < path_len) : (p += 1) {
                        self.node_meta.items[path[p]].subtree_size -= 1;
                    }

                    self.size -= 1;

                    if (cur == self.root and self.node_meta.items[cur].len == 0) {
                        try self.free_nodes.append(allocator, cur);

                        self.root = none_node;
                    }
                }

                return removed_val;
            }

            if (hit) {
                const left = self.node_children.items[cb + pos];
                const right = self.node_children.items[cb + pos + 1];

                if (self.node_meta.items[left].len > min_keys) {
                    const pred = self.peekExtreme(left, true);

                    if (!removing_moved) removed_val = try self.freeVal(allocator, self.node_vals.items[kb + pos]);

                    self.node_keys.items[kb + pos] = pred.key;
                    self.node_vals.items[kb + pos] = pred.vslot;
                    path[path_len] = cur;
                    path_len += 1;
                    target = pred.key;
                    removing_moved = true;
                    cur = left;
                } else if (self.node_meta.items[right].len > min_keys) {
                    const succ = self.peekExtreme(right, false);

                    if (!removing_moved) removed_val = try self.freeVal(allocator, self.node_vals.items[kb + pos]);

                    self.node_keys.items[kb + pos] = succ.key;
                    self.node_vals.items[kb + pos] = succ.vslot;
                    path[path_len] = cur;
                    path_len += 1;
                    target = succ.key;
                    removing_moved = true;
                    cur = right;
                } else {
                    try self.mergeChildren(allocator, cur, pos);

                    if (cur == self.root and self.node_meta.items[cur].len == 0) {
                        self.root = left;

                        try self.free_nodes.append(allocator, cur);

                        path_len = 0;
                    } else {
                        path[path_len] = cur;
                        path_len += 1;
                    }

                    cur = left;
                }
            } else {
                const child = self.node_children.items[cb + pos];

                if (self.node_meta.items[child].len > min_keys) {
                    path[path_len] = cur;
                    path_len += 1;
                    cur = child;
                } else if (pos > 0 and self.node_meta.items[self.node_children.items[cb + pos - 1]].len > min_keys) {
                    self.borrowPrev(cur, pos);

                    path[path_len] = cur;
                    path_len += 1;
                    cur = self.node_children.items[cb + pos];
                } else if (pos < meta.len and self.node_meta.items[self.node_children.items[cb + pos + 1]].len > min_keys) {
                    self.borrowNext(cur, pos);

                    path[path_len] = cur;
                    path_len += 1;
                    cur = self.node_children.items[cb + pos];
                } else {
                    const merge_idx = if (pos < meta.len) pos else pos - 1;

                    try self.mergeChildren(allocator, cur, merge_idx);

                    const merged = self.node_children.items[cb + merge_idx];

                    if (cur == self.root and self.node_meta.items[cur].len == 0) {
                        self.root = merged;

                        try self.free_nodes.append(allocator, cur);

                        path_len = 0;
                    } else {
                        path[path_len] = cur;
                        path_len += 1;
                    }

                    cur = merged;
                }
            }
        }
    }
    fn lowerBound(self: *const OrderedMapU64, key: i64) ?struct { key: i64, val: u64 } {
        if (self.root == none_node) return null;

        var cur = self.root;
        var best_node = none_node;
        var best_idx: u32 = 0;

        while (true) {
            const meta = self.node_meta.items[cur];
            const pos = bFindPos(self.node_keys.items, cur, meta.len, key);
            const kb = @as(usize, cur) * key_stride;

            if (pos < meta.len) {
                best_node = cur;
                best_idx = pos;

                if (self.node_keys.items[kb + pos] == key) break;
            }

            if (meta.is_leaf) break;

            cur = self.node_children.items[@as(usize, cur) * child_stride + pos];
        }

        if (best_node == none_node) return null;

        const kb = @as(usize, best_node) * key_stride;
        const vslot = self.node_vals.items[kb + best_idx];
        const v = if (vslot == none_node) null else self.values.items[vslot];

        return if (v) |val| .{ .key = self.node_keys.items[kb + best_idx], .val = val } else null;
    }
    fn selectByRank(self: *const OrderedMapU64, rank: u64) ?struct { key: i64, val: u64 } {
        if (self.root == none_node or rank >= self.size) return null;

        var cur = self.root;
        var rem = rank;

        while (true) {
            const meta = self.node_meta.items[cur];
            const cb = @as(usize, cur) * child_stride;
            var i: u32 = 0;
            var found = false;

            while (i < meta.len) : (i += 1) {
                const left_sz: u64 = if (meta.is_leaf) 0 else blk: {
                    const c = self.node_children.items[cb + i];

                    break :blk if (c == none_node) 0 else self.node_meta.items[c].subtree_size;
                };

                if (rem < left_sz) break;

                if (rem == left_sz) {
                    found = true;

                    break;
                }

                rem -= left_sz + 1;
            }

            if (found) {
                const kb = @as(usize, cur) * key_stride;
                const vslot = self.node_vals.items[kb + i];
                const v = if (vslot == none_node) null else self.values.items[vslot];

                return if (v) |val| .{ .key = self.node_keys.items[kb + i], .val = val } else null;
            }

            if (meta.is_leaf) return null;

            cur = self.node_children.items[cb + i];
        }
    }
    fn rankOf(self: *const OrderedMapU64, key: i64) u64 {
        if (self.root == none_node) return 0;

        var cur = self.root;
        var acc: u64 = 0;

        while (true) {
            const meta = self.node_meta.items[cur];
            const pos = bFindPos(self.node_keys.items, cur, meta.len, key);
            const kb = @as(usize, cur) * key_stride;
            const cb = @as(usize, cur) * child_stride;
            var i: u32 = 0;

            while (i < pos) : (i += 1) {
                const csz: u64 = if (meta.is_leaf) 0 else blk: {
                    const c = self.node_children.items[cb + i];

                    break :blk if (c == none_node) 0 else self.node_meta.items[c].subtree_size;
                };

                acc += 1 + csz;
            }

            if (pos < meta.len and self.node_keys.items[kb + pos] == key) {
                if (!meta.is_leaf) {
                    const c = self.node_children.items[cb + pos];

                    if (c != none_node) acc += self.node_meta.items[c].subtree_size;
                }

                return acc;
            }

            if (meta.is_leaf) return acc;

            cur = self.node_children.items[cb + pos];
        }
    }
    fn foldRange(self: *const OrderedMapU64, lo: i64, hi: i64, acc0: u64) u64 {
        if (self.root == none_node or lo > hi) return acc0;

        var sn: [32]u32 = undefined;
        var si: [32]u32 = undefined;
        var sp: usize = 0;
        var cur = self.root;

        while (cur != none_node) {
            const meta = self.node_meta.items[cur];
            const pos = bFindPos(self.node_keys.items, cur, meta.len, lo);

            if (pos < meta.len) {
                sn[sp] = cur;
                si[sp] = pos;
                sp += 1;
            }

            if ((pos < meta.len and self.node_keys.items[@as(usize, cur) * key_stride + pos] == lo) or meta.is_leaf) {
                break;
            }

            cur = self.node_children.items[@as(usize, cur) * child_stride + pos];
        }

        var acc = acc0;

        while (sp > 0) {
            sp -= 1;
            const node = sn[sp];
            const idx = si[sp];
            const kb = @as(usize, node) * key_stride;
            const k = self.node_keys.items[kb + idx];

            if (k > hi) break;

            const vslot = self.node_vals.items[kb + idx];

            if (vslot != none_node) {
                if (self.values.items[vslot]) |val| {
                    acc = fold(acc, keyShiftU64(k) ^ val);
                }
            }

            const meta = self.node_meta.items[node];
            const next_idx = idx + 1;

            if (next_idx < meta.len) {
                sn[sp] = node;
                si[sp] = next_idx;
                sp += 1;
            }

            if (!meta.is_leaf) {
                var ch = self.node_children.items[@as(usize, node) * child_stride + next_idx];

                while (ch != none_node) {
                    sn[sp] = ch;
                    si[sp] = 0;
                    sp += 1;

                    if (self.node_meta.items[ch].is_leaf) break;

                    ch = self.node_children.items[@as(usize, ch) * child_stride];
                }
            }
        }

        return acc;
    }
};

pub fn rowOrderedMapBtree(allocator: std.mem.Allocator) !u64 {
    var m: OrderedMapU64 = .{};

    defer m.deinit(allocator);

    var acc = fnv_init;
    var i: u64 = 0;

    while (i < 40000) : (i += 1) {
        const r = mix(i +% 0x9e3779b97f4a7c15);
        const key: i64 = @as(i64, @intCast(r & 32767)) - 16384;
        const op = r & 3;

        if (op < 2) {
            const upd = try m.put(allocator, key, r);

            acc = fold(acc, if (upd) 1 else 0);
        } else if (op == 2) {
            acc = fold(acc, m.get(key) orelse 0);
        } else {
            acc = fold(acc, (try m.deleteKey(allocator, key)) orelse 0);
        }

        if ((i & 31) == 0 and m.size > 0) {
            if (m.lowerBound(key)) |lb| {
                acc = fold(acc, keyShiftU64(lb.key) ^ lb.val);
            }

            if (m.selectByRank((r >> 20) % m.size)) |sel| {
                acc = fold(acc, keyShiftU64(sel.key) ^ sel.val);
            }

            acc = fold(acc, m.rankOf(key));
        }
    }

    acc = m.foldRange(-4096, 4096, acc);

    return fold(acc, m.size);
}

const OrderedSetI64 = struct {
    node_meta: std.ArrayList(BNodeMeta) = .empty,
    node_keys: std.ArrayList(i64) = .empty,
    node_children: std.ArrayList(u32) = .empty,
    free_nodes: std.ArrayList(u32) = .empty,
    root: u32 = none_node,
    size: u64 = 0,
    fn deinit(self: *OrderedSetI64, allocator: std.mem.Allocator) void {
        self.node_meta.deinit(allocator);
        self.node_keys.deinit(allocator);
        self.node_children.deinit(allocator);
        self.free_nodes.deinit(allocator);
    }
    fn allocNode(self: *OrderedSetI64, allocator: std.mem.Allocator, is_leaf: bool) !u32 {
        if (self.free_nodes.pop()) |reused| {
            self.node_meta.items[reused] = .{ .len = 0, .subtree_size = 0, .is_leaf = is_leaf };

            const kb = @as(usize, reused) * key_stride;
            const cb = @as(usize, reused) * child_stride;

            @memset(self.node_keys.items[kb .. kb + key_stride], 0);
            @memset(self.node_children.items[cb .. cb + child_stride], none_node);

            return reused;
        }

        const idx: u32 = @intCast(self.node_meta.items.len);

        try self.node_meta.append(allocator, .{ .len = 0, .subtree_size = 0, .is_leaf = is_leaf });
        try self.node_keys.appendNTimes(allocator, 0, key_stride);
        try self.node_children.appendNTimes(allocator, none_node, child_stride);

        return idx;
    }
    fn recomputeSize(self: *OrderedSetI64, node: u32) void {
        const meta = &self.node_meta.items[node];
        var total: u32 = meta.len;

        if (!meta.is_leaf) {
            const cb = @as(usize, node) * child_stride;
            var i: u32 = 0;

            while (i <= meta.len) : (i += 1) {
                const c = self.node_children.items[cb + i];

                if (c != none_node) total += self.node_meta.items[c].subtree_size;
            }
        }

        meta.subtree_size = total;
    }
    fn splitChild(self: *OrderedSetI64, allocator: std.mem.Allocator, parent: u32, idx: u32) !void {
        const pb = @as(usize, parent) * key_stride;
        const pc = @as(usize, parent) * child_stride;
        const left = self.node_children.items[pc + idx];
        const right = try self.allocNode(allocator, self.node_meta.items[left].is_leaf);
        const lb = @as(usize, left) * key_stride;
        const lc = @as(usize, left) * child_stride;
        const rb = @as(usize, right) * key_stride;
        const rc = @as(usize, right) * child_stride;
        var j: u32 = 0;

        while (j < min_keys) : (j += 1) {
            self.node_keys.items[rb + j] = self.node_keys.items[lb + min_keys + 1 + j];
            self.node_keys.items[lb + min_keys + 1 + j] = 0;
        }

        if (!self.node_meta.items[left].is_leaf) {
            j = 0;

            while (j <= min_keys) : (j += 1) {
                self.node_children.items[rc + j] = self.node_children.items[lc + min_keys + 1 + j];
                self.node_children.items[lc + min_keys + 1 + j] = none_node;
            }
        }

        const promoted = self.node_keys.items[lb + min_keys];

        self.node_keys.items[lb + min_keys] = 0;
        self.node_meta.items[left].len = min_keys;
        self.node_meta.items[right].len = min_keys;
        const plen = self.node_meta.items[parent].len;
        var s: u32 = plen;

        while (s > idx) : (s -= 1) {
            self.node_keys.items[pb + s] = self.node_keys.items[pb + s - 1];
            self.node_children.items[pc + s + 1] = self.node_children.items[pc + s];
        }

        self.node_keys.items[pb + idx] = promoted;
        self.node_children.items[pc + idx + 1] = right;
        self.node_meta.items[parent].len = plen + 1;

        self.recomputeSize(left);
        self.recomputeSize(right);
        self.recomputeSize(parent);
    }
    fn has(self: *const OrderedSetI64, key: i64) bool {
        var cur = self.root;

        while (cur != none_node) {
            const meta = self.node_meta.items[cur];
            const pos = bFindPos(self.node_keys.items, cur, meta.len, key);

            if (pos < meta.len and self.node_keys.items[@as(usize, cur) * key_stride + pos] == key) return true;
            if (meta.is_leaf) return false;

            cur = self.node_children.items[@as(usize, cur) * child_stride + pos];
        }

        return false;
    }
    fn add(self: *OrderedSetI64, allocator: std.mem.Allocator, key: i64) !bool {
        if (self.root == none_node) {
            const root = try self.allocNode(allocator, true);

            self.node_keys.items[@as(usize, root) * key_stride] = key;

            self.node_meta.items[root] = .{ .len = 1, .subtree_size = 1, .is_leaf = true };
            self.root = root;
            self.size = 1;

            return true;
        }

        if (self.node_meta.items[self.root].len == max_keys) {
            const old_root = self.root;
            const new_root = try self.allocNode(allocator, false);

            self.node_children.items[@as(usize, new_root) * child_stride] = old_root;

            self.root = new_root;

            try self.splitChild(allocator, new_root, 0);
        }

        var path: [32]u32 = undefined;
        var path_len: usize = 0;
        var cur = self.root;

        while (true) {
            const meta = self.node_meta.items[cur];
            var pos = bFindPos(self.node_keys.items, cur, meta.len, key);
            const kb = @as(usize, cur) * key_stride;

            if (pos < meta.len and self.node_keys.items[kb + pos] == key) return false;

            if (meta.is_leaf) {
                var i: u32 = meta.len;

                while (i > pos) : (i -= 1) {
                    self.node_keys.items[kb + i] = self.node_keys.items[kb + i - 1];
                }

                self.node_keys.items[kb + pos] = key;
                self.node_meta.items[cur].len = meta.len + 1;
                self.node_meta.items[cur].subtree_size += 1;
                var p: usize = 0;

                while (p < path_len) : (p += 1) {
                    self.node_meta.items[path[p]].subtree_size += 1;
                }

                self.size += 1;

                return true;
            }

            const cb = @as(usize, cur) * child_stride;
            const child = self.node_children.items[cb + pos];

            if (self.node_meta.items[child].len == max_keys) {
                try self.splitChild(allocator, cur, pos);

                const promoted = self.node_keys.items[kb + pos];

                if (key == promoted) return false;
                if (key > promoted) pos += 1;
            }

            path[path_len] = cur;
            path_len += 1;
            cur = self.node_children.items[cb + pos];
        }
    }

    fn borrowPrev(self: *OrderedSetI64, parent: u32, pos: u32) void {
        const pb = @as(usize, parent) * key_stride;
        const pc = @as(usize, parent) * child_stride;
        const child = self.node_children.items[pc + pos];
        const sib = self.node_children.items[pc + pos - 1];
        const clen = self.node_meta.items[child].len;
        const slen = self.node_meta.items[sib].len;
        const cb = @as(usize, child) * key_stride;
        const cc = @as(usize, child) * child_stride;
        const sb = @as(usize, sib) * key_stride;
        const sc = @as(usize, sib) * child_stride;
        var i: u32 = clen;

        while (i > 0) : (i -= 1) {
            self.node_keys.items[cb + i] = self.node_keys.items[cb + i - 1];
        }

        if (!self.node_meta.items[child].is_leaf) {
            i = clen + 1;

            while (i > 0) : (i -= 1) {
                self.node_children.items[cc + i] = self.node_children.items[cc + i - 1];
            }

            self.node_children.items[cc] = self.node_children.items[sc + slen];
            self.node_children.items[sc + slen] = none_node;
        }

        self.node_keys.items[cb] = self.node_keys.items[pb + pos - 1];
        self.node_keys.items[pb + pos - 1] = self.node_keys.items[sb + slen - 1];
        self.node_keys.items[sb + slen - 1] = 0;
        self.node_meta.items[child].len = clen + 1;
        self.node_meta.items[sib].len = slen - 1;

        self.recomputeSize(sib);
        self.recomputeSize(child);
        self.recomputeSize(parent);
    }

    fn borrowNext(self: *OrderedSetI64, parent: u32, pos: u32) void {
        const pb = @as(usize, parent) * key_stride;
        const pc = @as(usize, parent) * child_stride;
        const child = self.node_children.items[pc + pos];
        const sib = self.node_children.items[pc + pos + 1];
        const clen = self.node_meta.items[child].len;
        const slen = self.node_meta.items[sib].len;
        const cb = @as(usize, child) * key_stride;
        const cc = @as(usize, child) * child_stride;
        const sb = @as(usize, sib) * key_stride;
        const sc = @as(usize, sib) * child_stride;

        self.node_keys.items[cb + clen] = self.node_keys.items[pb + pos];
        self.node_keys.items[pb + pos] = self.node_keys.items[sb];

        var i: u32 = 0;

        while (i + 1 < slen) : (i += 1) {
            self.node_keys.items[sb + i] = self.node_keys.items[sb + i + 1];
        }

        self.node_keys.items[sb + slen - 1] = 0;

        if (!self.node_meta.items[child].is_leaf) {
            self.node_children.items[cc + clen + 1] = self.node_children.items[sc];
            i = 0;

            while (i < slen) : (i += 1) {
                self.node_children.items[sc + i] = self.node_children.items[sc + i + 1];
            }

            self.node_children.items[sc + slen] = none_node;
        }

        self.node_meta.items[child].len = clen + 1;
        self.node_meta.items[sib].len = slen - 1;

        self.recomputeSize(sib);
        self.recomputeSize(child);
        self.recomputeSize(parent);
    }
    fn mergeChildren(self: *OrderedSetI64, allocator: std.mem.Allocator, parent: u32, idx: u32) !void {
        const pb = @as(usize, parent) * key_stride;
        const pc = @as(usize, parent) * child_stride;
        const left = self.node_children.items[pc + idx];
        const right = self.node_children.items[pc + idx + 1];
        const llen = self.node_meta.items[left].len;
        const rlen = self.node_meta.items[right].len;
        const lb = @as(usize, left) * key_stride;
        const lc = @as(usize, left) * child_stride;
        const rb = @as(usize, right) * key_stride;
        const rc = @as(usize, right) * child_stride;
        self.node_keys.items[lb + llen] = self.node_keys.items[pb + idx];

        var i: u32 = 0;

        while (i < rlen) : (i += 1) {
            self.node_keys.items[lb + llen + 1 + i] = self.node_keys.items[rb + i];
            self.node_keys.items[rb + i] = 0;
        }

        if (!self.node_meta.items[left].is_leaf) {
            i = 0;

            while (i <= rlen) : (i += 1) {
                self.node_children.items[lc + llen + 1 + i] = self.node_children.items[rc + i];
                self.node_children.items[rc + i] = none_node;
            }
        }

        self.node_meta.items[left].len = llen + 1 + rlen;
        self.node_meta.items[right].len = 0;
        self.node_meta.items[right].subtree_size = 0;

        try self.free_nodes.append(allocator, right);

        const plen = self.node_meta.items[parent].len;
        var s: u32 = idx;

        while (s + 1 < plen) : (s += 1) {
            self.node_keys.items[pb + s] = self.node_keys.items[pb + s + 1];
            self.node_children.items[pc + s + 1] = self.node_children.items[pc + s + 2];
        }

        self.node_keys.items[pb + plen - 1] = 0;
        self.node_children.items[pc + plen] = none_node;
        self.node_meta.items[parent].len = plen - 1;

        self.recomputeSize(left);
        self.recomputeSize(parent);
    }

    fn peekExtreme(self: *const OrderedSetI64, start: u32, go_right: bool) i64 {
        var cur = start;

        while (!self.node_meta.items[cur].is_leaf) {
            const idx: u32 = if (go_right) self.node_meta.items[cur].len else 0;
            cur = self.node_children.items[@as(usize, cur) * child_stride + idx];
        }

        const idx: u32 = if (go_right) self.node_meta.items[cur].len - 1 else 0;

        return self.node_keys.items[@as(usize, cur) * key_stride + idx];
    }
    fn deleteKey(self: *OrderedSetI64, allocator: std.mem.Allocator, key: i64) !bool {
        if (self.root == none_node) return false;

        var path: [32]u32 = undefined;
        var path_len: usize = 0;
        var cur = self.root;
        var target = key;
        var removed = false;

        while (true) {
            const meta = self.node_meta.items[cur];
            const pos = bFindPos(self.node_keys.items, cur, meta.len, target);
            const kb = @as(usize, cur) * key_stride;
            const cb = @as(usize, cur) * child_stride;
            const hit = pos < meta.len and self.node_keys.items[kb + pos] == target;

            if (meta.is_leaf) {
                if (hit) {
                    var i: u32 = pos;

                    while (i + 1 < meta.len) : (i += 1) {
                        self.node_keys.items[kb + i] = self.node_keys.items[kb + i + 1];
                    }

                    self.node_keys.items[kb + meta.len - 1] = 0;
                    self.node_meta.items[cur].len = meta.len - 1;
                    self.node_meta.items[cur].subtree_size -= 1;
                    var p: usize = 0;

                    while (p < path_len) : (p += 1) {
                        self.node_meta.items[path[p]].subtree_size -= 1;
                    }

                    self.size -= 1;
                    removed = true;

                    if (cur == self.root and self.node_meta.items[cur].len == 0) {
                        try self.free_nodes.append(allocator, cur);

                        self.root = none_node;
                    }
                }

                return removed;
            }

            if (hit) {
                const left = self.node_children.items[cb + pos];
                const right = self.node_children.items[cb + pos + 1];

                if (self.node_meta.items[left].len > min_keys) {
                    const pred = self.peekExtreme(left, true);

                    self.node_keys.items[kb + pos] = pred;
                    path[path_len] = cur;
                    path_len += 1;
                    target = pred;
                    cur = left;
                } else if (self.node_meta.items[right].len > min_keys) {
                    const succ = self.peekExtreme(right, false);

                    self.node_keys.items[kb + pos] = succ;
                    path[path_len] = cur;
                    path_len += 1;
                    target = succ;
                    cur = right;
                } else {
                    try self.mergeChildren(allocator, cur, pos);

                    if (cur == self.root and self.node_meta.items[cur].len == 0) {
                        self.root = left;

                        try self.free_nodes.append(allocator, cur);

                        path_len = 0;
                    } else {
                        path[path_len] = cur;
                        path_len += 1;
                    }

                    cur = left;
                }
            } else {
                const child = self.node_children.items[cb + pos];

                if (self.node_meta.items[child].len > min_keys) {
                    path[path_len] = cur;
                    path_len += 1;
                    cur = child;
                } else if (pos > 0 and self.node_meta.items[self.node_children.items[cb + pos - 1]].len > min_keys) {
                    self.borrowPrev(cur, pos);

                    path[path_len] = cur;
                    path_len += 1;
                    cur = self.node_children.items[cb + pos];
                } else if (pos < meta.len and self.node_meta.items[self.node_children.items[cb + pos + 1]].len > min_keys) {
                    self.borrowNext(cur, pos);

                    path[path_len] = cur;
                    path_len += 1;
                    cur = self.node_children.items[cb + pos];
                } else {
                    const merge_idx = if (pos < meta.len) pos else pos - 1;

                    try self.mergeChildren(allocator, cur, merge_idx);

                    const merged = self.node_children.items[cb + merge_idx];

                    if (cur == self.root and self.node_meta.items[cur].len == 0) {
                        self.root = merged;

                        try self.free_nodes.append(allocator, cur);

                        path_len = 0;
                    } else {
                        path[path_len] = cur;
                        path_len += 1;
                    }

                    cur = merged;
                }
            }
        }
    }

    fn upperBound(self: *const OrderedSetI64, key: i64) ?i64 {
        if (self.root == none_node) return null;

        var cur = self.root;
        var best: ?i64 = null;

        while (true) {
            const meta = self.node_meta.items[cur];
            const pos = bFindUpper(self.node_keys.items, cur, meta.len, key);

            if (pos < meta.len) best = self.node_keys.items[@as(usize, cur) * key_stride + pos];
            if (meta.is_leaf) return best;

            cur = self.node_children.items[@as(usize, cur) * child_stride + pos];
        }
    }
    fn rankOf(self: *const OrderedSetI64, key: i64) u64 {
        if (self.root == none_node) return 0;

        var cur = self.root;
        var acc: u64 = 0;

        while (true) {
            const meta = self.node_meta.items[cur];
            const pos = bFindPos(self.node_keys.items, cur, meta.len, key);
            const kb = @as(usize, cur) * key_stride;
            const cb = @as(usize, cur) * child_stride;
            var i: u32 = 0;

            while (i < pos) : (i += 1) {
                const csz: u64 = if (meta.is_leaf) 0 else blk: {
                    const c = self.node_children.items[cb + i];

                    break :blk if (c == none_node) 0 else self.node_meta.items[c].subtree_size;
                };

                acc += 1 + csz;
            }

            if (pos < meta.len and self.node_keys.items[kb + pos] == key) {
                if (!meta.is_leaf) {
                    const c = self.node_children.items[cb + pos];

                    if (c != none_node) acc += self.node_meta.items[c].subtree_size;
                }

                return acc;
            }

            if (meta.is_leaf) return acc;

            cur = self.node_children.items[cb + pos];
        }
    }
    fn collectAll(self: *const OrderedSetI64, allocator: std.mem.Allocator) !std.ArrayList(i64) {
        var out: std.ArrayList(i64) = .empty;

        if (self.root == none_node) return out;

        try out.ensureTotalCapacity(allocator, @intCast(self.size));

        var sn: [32]u32 = undefined;
        var si: [32]u32 = undefined;
        var sp: usize = 0;
        var cur = self.root;

        while (cur != none_node) {
            sn[sp] = cur;
            si[sp] = 0;
            sp += 1;

            if (self.node_meta.items[cur].is_leaf) break;

            cur = self.node_children.items[@as(usize, cur) * child_stride];
        }

        while (sp > 0) {
            sp -= 1;
            const node = sn[sp];
            const idx = si[sp];
            const meta = self.node_meta.items[node];

            out.appendAssumeCapacity(self.node_keys.items[@as(usize, node) * key_stride + idx]);

            const next_idx = idx + 1;

            if (next_idx < meta.len) {
                sn[sp] = node;
                si[sp] = next_idx;
                sp += 1;
            }

            if (!meta.is_leaf) {
                var ch = self.node_children.items[@as(usize, node) * child_stride + next_idx];

                while (ch != none_node) {
                    sn[sp] = ch;
                    si[sp] = 0;
                    sp += 1;

                    if (self.node_meta.items[ch].is_leaf) break;

                    ch = self.node_children.items[@as(usize, ch) * child_stride];
                }
            }
        }

        return out;
    }
    fn foldRange(self: *const OrderedSetI64, lo: i64, hi: i64, acc0: u64) u64 {
        if (self.root == none_node or lo > hi) return acc0;

        var sn: [32]u32 = undefined;
        var si: [32]u32 = undefined;
        var sp: usize = 0;
        var cur = self.root;

        while (cur != none_node) {
            const meta = self.node_meta.items[cur];
            const pos = bFindPos(self.node_keys.items, cur, meta.len, lo);

            if (pos < meta.len) {
                sn[sp] = cur;
                si[sp] = pos;
                sp += 1;
            }

            if ((pos < meta.len and self.node_keys.items[@as(usize, cur) * key_stride + pos] == lo) or meta.is_leaf) {
                break;
            }

            cur = self.node_children.items[@as(usize, cur) * child_stride + pos];
        }

        var acc = acc0;

        while (sp > 0) {
            sp -= 1;
            const node = sn[sp];
            const idx = si[sp];
            const k = self.node_keys.items[@as(usize, node) * key_stride + idx];

            if (k > hi) break;

            acc = fold(acc, keyShiftU64(k));

            const meta = self.node_meta.items[node];
            const next_idx = idx + 1;

            if (next_idx < meta.len) {
                sn[sp] = node;
                si[sp] = next_idx;
                sp += 1;
            }

            if (!meta.is_leaf) {
                var ch = self.node_children.items[@as(usize, node) * child_stride + next_idx];

                while (ch != none_node) {
                    sn[sp] = ch;
                    si[sp] = 0;
                    sp += 1;

                    if (self.node_meta.items[ch].is_leaf) break;

                    ch = self.node_children.items[@as(usize, ch) * child_stride];
                }
            }
        }

        return acc;
    }
};

pub fn rowOrderedSetRank(allocator: std.mem.Allocator) !u64 {
    var s: OrderedSetI64 = .{};

    defer s.deinit(allocator);

    var acc = fnv_init;
    var i: u64 = 0;

    while (i < 40000) : (i += 1) {
        const r = mix(i +% 0x517cc1b727220a95);
        const key: i64 = @as(i64, @intCast(r & 16383)) - 8192;
        const op = r & 3;

        if (op < 2) {
            const added = try s.add(allocator, key);

            acc = fold(acc, if (added) 1 else 0);
        } else if (op == 2) {
            const del = try s.deleteKey(allocator, key);

            acc = fold(acc, if (del) 1 else 0);
        } else {
            acc = fold(acc, if (s.has(key)) 1 else 0);

            if (s.upperBound(key)) |ub| {
                acc = fold(acc, keyShiftU64(ub));
            }

            acc = fold(acc, s.rankOf(key));
        }
    }

    var s2: OrderedSetI64 = .{};

    defer s2.deinit(allocator);

    var j: u64 = 0;

    while (j < 2000) : (j += 1) {
        const rk = mix(j +% 0x123456789abcdef0);
        const k2: i64 = @as(i64, @intCast(rk & 16383)) - 8192;
        _ = try s2.add(allocator, k2);
    }

    var ak = try s.collectAll(allocator);

    defer ak.deinit(allocator);

    var bk = try s2.collectAll(allocator);

    defer bk.deinit(allocator);

    var u_set: OrderedSetI64 = .{};

    defer u_set.deinit(allocator);

    var i_set: OrderedSetI64 = .{};

    defer i_set.deinit(allocator);

    var d_set: OrderedSetI64 = .{};

    defer d_set.deinit(allocator);

    var pa: usize = 0;
    var pb: usize = 0;

    while (pa < ak.items.len and pb < bk.items.len) {
        const ka = ak.items[pa];
        const kb = bk.items[pb];

        if (ka < kb) {
            _ = try u_set.add(allocator, ka);
            _ = try d_set.add(allocator, ka);
            pa += 1;
        } else if (kb < ka) {
            _ = try u_set.add(allocator, kb);
            pb += 1;
        } else {
            _ = try u_set.add(allocator, ka);
            _ = try i_set.add(allocator, ka);
            pa += 1;
            pb += 1;
        }
    }

    while (pa < ak.items.len) : (pa += 1) {
        _ = try u_set.add(allocator, ak.items[pa]);
        _ = try d_set.add(allocator, ak.items[pa]);
    }

    while (pb < bk.items.len) : (pb += 1) {
        _ = try u_set.add(allocator, bk.items[pb]);
    }

    acc = fold(acc, u_set.size);
    acc = fold(acc, i_set.size);
    acc = fold(acc, d_set.size);
    acc = s.foldRange(-2048, 2048, acc);

    return fold(acc, s.size);
}

const SkipListU64 = struct {
    keys: std.ArrayList(i64) = .empty,
    vals: std.ArrayList(u32) = .empty,
    heights: std.ArrayList(u32) = .empty,
    next: std.ArrayList(u32) = .empty,
    span: std.ArrayList(u32) = .empty,
    free_nodes: std.ArrayList(u32) = .empty,
    values: std.ArrayList(?u64) = .empty,
    free_vals: std.ArrayList(u32) = .empty,
    level: usize = 1,
    size: u64 = 0,
    rng_state: u64 = 0x9e3779b97f4a7c15,
    fn init(allocator: std.mem.Allocator) !SkipListU64 {
        var sl: SkipListU64 = .{};

        try sl.keys.append(allocator, 0);
        try sl.vals.append(allocator, none_node);
        try sl.heights.append(allocator, skip_max_level);
        try sl.next.appendNTimes(allocator, none_node, skip_max_level);
        try sl.span.appendNTimes(allocator, 0, skip_max_level);

        return sl;
    }
    fn deinit(self: *SkipListU64, allocator: std.mem.Allocator) void {
        self.keys.deinit(allocator);
        self.vals.deinit(allocator);
        self.heights.deinit(allocator);
        self.next.deinit(allocator);
        self.span.deinit(allocator);
        self.free_nodes.deinit(allocator);
        self.values.deinit(allocator);
        self.free_vals.deinit(allocator);
    }
    fn randomLevel(self: *SkipListU64) usize {
        const s = self.rng_state +% 0x9e3779b97f4a7c15;
        self.rng_state = s;

        var r = mix(s);
        var lvl: usize = 1;

        while (lvl < skip_max_level and (r & 3) == 0) {
            lvl += 1;
            r >>= 2;
        }

        return lvl;
    }
    fn allocNode(self: *SkipListU64, allocator: std.mem.Allocator, key: i64, vslot: u32, height: usize) !u32 {
        if (self.free_nodes.pop()) |reused| {
            self.keys.items[reused] = key;
            self.vals.items[reused] = vslot;
            self.heights.items[reused] = @intCast(height);

            const base = @as(usize, reused) * skip_max_level;

            @memset(self.next.items[base .. base + skip_max_level], none_node);
            @memset(self.span.items[base .. base + skip_max_level], 0);

            return reused;
        }

        const idx: u32 = @intCast(self.keys.items.len);

        try self.keys.append(allocator, key);
        try self.vals.append(allocator, vslot);
        try self.heights.append(allocator, @intCast(height));
        try self.next.appendNTimes(allocator, none_node, skip_max_level);
        try self.span.appendNTimes(allocator, 0, skip_max_level);

        return idx;
    }
    fn allocVal(self: *SkipListU64, allocator: std.mem.Allocator, value: u64) !u32 {
        if (self.free_vals.pop()) |reused| {
            self.values.items[reused] = value;

            return reused;
        }

        const idx: u32 = @intCast(self.values.items.len);

        try self.values.append(allocator, value);

        return idx;
    }
    fn freeVal(self: *SkipListU64, allocator: std.mem.Allocator, vslot: u32) !?u64 {
        if (vslot == none_node) return null;

        const out = self.values.items[vslot];

        self.values.items[vslot] = null;

        try self.free_vals.append(allocator, vslot);

        return out;
    }
    fn get(self: *const SkipListU64, key: i64) ?u64 {
        var cur: u32 = 0;
        var l: usize = self.level;

        while (l > 0) {
            l -= 1;

            while (true) {
                const nxt = self.next.items[@as(usize, cur) * skip_max_level + l];

                if (nxt == none_node or self.keys.items[nxt] >= key) break;

                cur = nxt;
            }
        }

        const cand = self.next.items[cur * skip_max_level];

        if (cand != none_node and self.keys.items[cand] == key) {
            const vslot = self.vals.items[cand];

            return if (vslot == none_node) null else self.values.items[vslot];
        }

        return null;
    }
    fn put(self: *SkipListU64, allocator: std.mem.Allocator, key: i64, value: u64) !bool {
        var update: [skip_max_level]u32 = undefined;
        var rank: [skip_max_level]u64 = undefined;
        var cur: u32 = 0;
        var l: usize = self.level;

        while (l > 0) {
            l -= 1;
            rank[l] = if (l + 1 == self.level) 0 else rank[l + 1];

            while (true) {
                const idx = @as(usize, cur) * skip_max_level + l;
                const nxt = self.next.items[idx];

                if (nxt == none_node or self.keys.items[nxt] >= key) break;

                rank[l] += self.span.items[idx];
                cur = nxt;
            }

            update[l] = cur;
        }

        const cand = self.next.items[@as(usize, update[0]) * skip_max_level];

        if (cand != none_node and self.keys.items[cand] == key) {
            const vslot = self.vals.items[cand];

            self.values.items[vslot] = value;

            return true;
        }

        const new_lvl = self.randomLevel();

        if (new_lvl > self.level) {
            var k: usize = self.level;

            while (k < new_lvl) : (k += 1) {
                rank[k] = 0;
                update[k] = 0;
                self.span.items[k] = @intCast(self.size);
            }

            self.level = new_lvl;
        }

        const vslot = try self.allocVal(allocator, value);
        const node = try self.allocNode(allocator, key, vslot, new_lvl);
        const nb = @as(usize, node) * skip_max_level;
        var k: usize = 0;

        while (k < new_lvl) : (k += 1) {
            const u = update[k];
            const ui = @as(usize, u) * skip_max_level + k;
            const dist: u32 = @intCast(rank[0] - rank[k]);
            self.next.items[nb + k] = self.next.items[ui];
            self.next.items[ui] = node;
            self.span.items[nb + k] = self.span.items[ui] - dist;
            self.span.items[ui] = dist + 1;
        }

        while (k < self.level) : (k += 1) {
            self.span.items[@as(usize, update[k]) * skip_max_level + k] += 1;
        }

        self.size += 1;

        return false;
    }
    fn deleteKey(self: *SkipListU64, allocator: std.mem.Allocator, key: i64) !?u64 {
        var update: [skip_max_level]u32 = undefined;
        var cur: u32 = 0;
        var l: usize = self.level;

        while (l > 0) {
            l -= 1;

            while (true) {
                const nxt = self.next.items[@as(usize, cur) * skip_max_level + l];

                if (nxt == none_node or self.keys.items[nxt] >= key) break;

                cur = nxt;
            }

            update[l] = cur;
        }

        const target = self.next.items[@as(usize, update[0]) * skip_max_level];

        if (target == none_node or self.keys.items[target] != key) return null;

        const tb = @as(usize, target) * skip_max_level;
        var k: usize = 0;

        while (k < self.level) : (k += 1) {
            const ui = @as(usize, update[k]) * skip_max_level + k;

            if (self.next.items[ui] == target) {
                self.span.items[ui] = self.span.items[ui] + self.span.items[tb + k] - 1;
                self.next.items[ui] = self.next.items[tb + k];
            } else {
                self.span.items[ui] -= 1;
            }
        }

        while (self.level > 1 and self.next.items[self.level - 1] == none_node) {
            self.span.items[self.level - 1] = 0;
            self.level -= 1;
        }

        const out = try self.freeVal(allocator, self.vals.items[target]);

        self.vals.items[target] = none_node;

        try self.free_nodes.append(allocator, target);

        self.size -= 1;

        return out;
    }
    fn lowerBound(self: *const SkipListU64, key: i64) ?struct { key: i64, val: u64 } {
        var cur: u32 = 0;
        var l: usize = self.level;

        while (l > 0) {
            l -= 1;

            while (true) {
                const nxt = self.next.items[@as(usize, cur) * skip_max_level + l];

                if (nxt == none_node or self.keys.items[nxt] >= key) break;

                cur = nxt;
            }
        }

        const cand = self.next.items[@as(usize, cur) * skip_max_level];

        if (cand == none_node) return null;

        const vslot = self.vals.items[cand];
        const v = if (vslot == none_node) null else self.values.items[vslot];

        return if (v) |val| .{ .key = self.keys.items[cand], .val = val } else null;
    }
    fn selectByRank(self: *const SkipListU64, rank: u64) ?struct { key: i64, val: u64 } {
        if (rank >= self.size) return null;

        const target = rank + 1;
        var cur: u32 = 0;
        var travelled: u64 = 0;
        var l: usize = self.level;

        while (l > 0) {
            l -= 1;

            while (true) {
                const idx = @as(usize, cur) * skip_max_level + l;
                const nxt = self.next.items[idx];
                const step = self.span.items[idx];

                if (nxt == none_node or travelled + step > target) break;

                travelled += step;
                cur = nxt;
            }
        }

        if (cur == 0) return null;

        const vslot = self.vals.items[cur];
        const v = if (vslot == none_node) null else self.values.items[vslot];

        return if (v) |val| .{ .key = self.keys.items[cur], .val = val } else null;
    }
    fn foldRange(self: *const SkipListU64, lo: i64, hi: i64, acc0: u64) u64 {
        if (lo > hi) return acc0;

        var cur: u32 = 0;
        var l: usize = self.level;

        while (l > 0) {
            l -= 1;

            while (true) {
                const nxt = self.next.items[@as(usize, cur) * skip_max_level + l];

                if (nxt == none_node or self.keys.items[nxt] >= lo) break;

                cur = nxt;
            }
        }

        var acc = acc0;
        var node = self.next.items[@as(usize, cur) * skip_max_level];

        while (node != none_node) {
            const k = self.keys.items[node];

            if (k > hi) break;

            const vslot = self.vals.items[node];

            if (vslot != none_node) {
                if (self.values.items[vslot]) |val| {
                    acc = fold(acc, keyShiftU64(k) ^ val);
                }
            }

            node = self.next.items[@as(usize, node) * skip_max_level];
        }

        return acc;
    }
};

pub fn rowSkipListOrdered(allocator: std.mem.Allocator) !u64 {
    var sl = try SkipListU64.init(allocator);

    defer sl.deinit(allocator);

    var acc = fnv_init;
    var i: u64 = 0;

    while (i < 40000) : (i += 1) {
        const r = mix(i +% 0x2545f4914f6cdd1d);
        const key: i64 = @as(i64, @intCast(r & 16383)) - 8192;
        const op = r & 3;

        if (op < 2) {
            const upd = try sl.put(allocator, key, r);

            acc = fold(acc, if (upd) 1 else 0);
        } else if (op == 2) {
            acc = fold(acc, sl.get(key) orelse 0);
        } else {
            acc = fold(acc, (try sl.deleteKey(allocator, key)) orelse 0);
        }

        if ((i & 31) == 0 and sl.size > 0) {
            if (sl.lowerBound(key)) |lb| {
                acc = fold(acc, keyShiftU64(lb.key) ^ lb.val);
            }

            if (sl.selectByRank((r >> 20) % sl.size)) |sel| {
                acc = fold(acc, keyShiftU64(sel.key) ^ sel.val);
            }
        }
    }

    acc = sl.foldRange(-2048, 2048, acc);

    return fold(acc, sl.size);
}

fn fwAdd(tree: []i64, len: usize, idx: usize, delta: i64) void {
    var p = idx + 1;

    while (p <= len) {
        tree[p] += delta;
        p += p & (0 -% p);
    }
}

fn fwPrefixSum(tree: []const i64, len: usize, count: usize) i64 {
    var idx = @min(count, len);
    var acc: i64 = 0;

    while (idx > 0) {
        acc += tree[idx];
        idx -= idx & (0 -% idx);
    }

    return acc;
}

fn fwRangeSum(tree: []const i64, len: usize, left: usize, right: usize) i64 {
    if (len == 0 or left > right or left >= len) return 0;

    const hi = @min(right, len - 1);

    return fwPrefixSum(tree, len, hi + 1) - fwPrefixSum(tree, len, left);
}

fn fwLowerBound(tree: []const i64, len: usize, target: i64) u64 {
    if (target <= 0 or len == 0) return 0;

    const shift: u6 = @intCast(63 - @clz(@as(u64, len)));
    var bit: usize = @as(usize, 1) << shift;
    var pos: usize = 0;
    var acc: i64 = 0;

    while (bit > 0) : (bit >>= 1) {
        const nxt = pos + bit;

        if (nxt <= len and acc + tree[nxt] < target) {
            pos = nxt;
            acc += tree[nxt];
        }
    }

    return pos;
}

pub fn rowFenwickPrefix(allocator: std.mem.Allocator) !u64 {
    const n: usize = 65536;
    const tree = try allocator.alloc(i64, n + 1);

    defer allocator.free(tree);
    @memset(tree, 0);

    var init_i: usize = 0;

    while (init_i < n) : (init_i += 1) {
        const raw: i64 = @intCast(1 + (mix(@as(u64, init_i) +% 0x94d049bb133111eb) & 15));
        const p = init_i + 1;
        tree[p] += raw;
        const parent = p + (p & (0 -% p));

        if (parent <= n) tree[parent] += tree[p];
    }

    var acc = fnv_init;
    var i: u64 = 0;

    while (i < 150000) : (i += 1) {
        const r = mix(i +% 0x3c6ef372fe94f82b);
        const idx: usize = @intCast(r & 65535);
        const op = r & 3;

        if (op == 0) {
            const delta: i64 = @intCast(((r >> 16) & 15) + 1);

            fwAdd(tree, n, idx, delta);
        } else if (op == 1) {
            const b: usize = @intCast((r >> 16) & 65535);
            const lo = @min(idx, b);
            const hi = @max(idx, b);

            acc = fold(acc, signedToU64(fwRangeSum(tree, n, lo, hi)));
        } else if (op == 2) {
            acc = fold(acc, signedToU64(fwPrefixSum(tree, n, idx + 1)));
        } else {
            const total_u = signedToU64(fwPrefixSum(tree, n, n));
            const target_u = if (total_u != 0) ((r >> 16) % total_u) + 1 else 1;
            const target: i64 = @intCast(target_u);
            acc = fold(acc, fwLowerBound(tree, n, target));
        }
    }

    return fold(acc, signedToU64(fwPrefixSum(tree, n, n)));
}

const SegTree = struct {
    len: usize,
    size: usize,
    height: u6,
    active_len: []u32,
    sum: []i64,
    min_val: []i64,
    max_val: []i64,
    lazy_add: []i64,
    lazy_set: []i64,
    has_set: []bool,
    fn deinit(self: *SegTree, allocator: std.mem.Allocator) void {
        allocator.free(self.active_len);
        allocator.free(self.sum);
        allocator.free(self.min_val);
        allocator.free(self.max_val);
        allocator.free(self.lazy_add);
        allocator.free(self.lazy_set);
        allocator.free(self.has_set);
    }
    fn applyAdd(self: *SegTree, node: usize, delta: i64) void {
        if (self.active_len[node] == 0) return;

        const span: i64 = self.active_len[node];

        self.sum[node] += delta * span;
        self.min_val[node] += delta;
        self.max_val[node] += delta;

        if (self.has_set[node]) {
            self.lazy_set[node] += delta;
        } else {
            self.lazy_add[node] += delta;
        }
    }
    fn applySet(self: *SegTree, node: usize, value: i64) void {
        if (self.active_len[node] == 0) return;

        const span: i64 = self.active_len[node];

        self.sum[node] = value * span;
        self.min_val[node] = value;
        self.max_val[node] = value;
        self.has_set[node] = true;
        self.lazy_set[node] = value;
        self.lazy_add[node] = 0;
    }

    fn pushNode(self: *SegTree, node: usize) void {
        const lc = node << 1;
        const rc = lc | 1;

        if (self.has_set[node]) {
            const v = self.lazy_set[node];

            self.applySet(lc, v);
            self.applySet(rc, v);

            self.has_set[node] = false;
            self.lazy_set[node] = 0;
            self.lazy_add[node] = 0;
        } else if (self.lazy_add[node] != 0) {
            const d = self.lazy_add[node];

            self.applyAdd(lc, d);
            self.applyAdd(rc, d);

            self.lazy_add[node] = 0;
        }
    }
    fn pullNode(self: *SegTree, node: usize) void {
        const lc = node << 1;
        const rc = lc | 1;
        self.sum[node] = self.sum[lc] + self.sum[rc];
        self.min_val[node] = @min(self.min_val[lc], self.min_val[rc]);
        self.max_val[node] = @max(self.max_val[lc], self.max_val[rc]);
    }
    fn pushRange(self: *SegTree, l0: usize, r0: usize) void {
        var i: u6 = self.height;

        while (i > 0) : (i -= 1) {
            if (((l0 >> i) << i) != l0) self.pushNode(l0 >> i);
            if (((r0 >> i) << i) != r0) self.pushNode((r0 - 1) >> i);
        }
    }
    fn pullRange(self: *SegTree, l0: usize, r0: usize) void {
        var i: u6 = 1;

        while (i <= self.height) : (i += 1) {
            if (((l0 >> i) << i) != l0) self.pullNode(l0 >> i);
            if (((r0 >> i) << i) != r0) self.pullNode((r0 - 1) >> i);
        }
    }
    fn rangeAdd(self: *SegTree, left: usize, right: usize, delta: i64) void {
        if (self.len == 0 or left > right or left >= self.len) return;

        const hi = @min(right, self.len - 1);
        const l0 = left + self.size;
        const r0 = hi + 1 + self.size;

        self.pushRange(l0, r0);

        var l = l0;
        var r = r0;

        while (l < r) {
            if ((l & 1) != 0) {
                self.applyAdd(l, delta);

                l += 1;
            }

            if ((r & 1) != 0) {
                r -= 1;

                self.applyAdd(r, delta);
            }

            l >>= 1;
            r >>= 1;
        }

        self.pullRange(l0, r0);
    }

    fn rangeSet(self: *SegTree, left: usize, right: usize, value: i64) void {
        if (self.len == 0 or left > right or left >= self.len) return;

        const hi = @min(right, self.len - 1);
        const l0 = left + self.size;
        const r0 = hi + 1 + self.size;

        self.pushRange(l0, r0);

        var l = l0;
        var r = r0;

        while (l < r) {
            if ((l & 1) != 0) {
                self.applySet(l, value);

                l += 1;
            }

            if ((r & 1) != 0) {
                r -= 1;

                self.applySet(r, value);
            }

            l >>= 1;
            r >>= 1;
        }

        self.pullRange(l0, r0);
    }

    fn rangeQuery(self: *SegTree, left: usize, right: usize) struct { sum: i64, min_val: i64, max_val: i64 } {
        if (self.len == 0 or left > right or left >= self.len) {
            return .{ .sum = 0, .min_val = std.math.maxInt(i64), .max_val = std.math.minInt(i64) };
        }

        const hi = @min(right, self.len - 1);
        const l0 = left + self.size;
        const r0 = hi + 1 + self.size;

        self.pushRange(l0, r0);

        var l = l0;
        var r = r0;
        var sum: i64 = 0;
        var mn: i64 = std.math.maxInt(i64);
        var mx: i64 = std.math.minInt(i64);

        while (l < r) {
            if ((l & 1) != 0) {
                sum += self.sum[l];
                mn = @min(mn, self.min_val[l]);
                mx = @max(mx, self.max_val[l]);
                l += 1;
            }

            if ((r & 1) != 0) {
                r -= 1;
                sum += self.sum[r];
                mn = @min(mn, self.min_val[r]);
                mx = @max(mx, self.max_val[r]);
            }

            l >>= 1;
            r >>= 1;
        }

        return .{ .sum = sum, .min_val = mn, .max_val = mx };
    }
};

pub fn rowSegmentTreeLazy(allocator: std.mem.Allocator) !u64 {
    const n: usize = 32768;
    var size: usize = 1;
    var height: u6 = 0;

    while (size < n) {
        size <<= 1;
        height += 1;
    }

    const total = size << 1;

    var st: SegTree = .{
        .len = n,
        .size = size,
        .height = height,
        .active_len = try allocator.alloc(u32, total),
        .sum = try allocator.alloc(i64, total),
        .min_val = try allocator.alloc(i64, total),
        .max_val = try allocator.alloc(i64, total),
        .lazy_add = try allocator.alloc(i64, total),
        .lazy_set = try allocator.alloc(i64, total),
        .has_set = try allocator.alloc(bool, total),
    };

    defer st.deinit(allocator);
    @memset(st.active_len, 0);
    @memset(st.sum, 0);
    @memset(st.min_val, std.math.maxInt(i64));
    @memset(st.max_val, std.math.minInt(i64));
    @memset(st.lazy_add, 0);
    @memset(st.lazy_set, 0);
    @memset(st.has_set, false);

    var idx: usize = 0;

    while (idx < n) : (idx += 1) {
        const val: i64 = @as(i64, @intCast(mix(@as(u64, idx) +% 0xbf58476d1ce4e5b9) & 1023)) - 512;
        const node = size + idx;
        st.active_len[node] = 1;
        st.sum[node] = val;
        st.min_val[node] = val;
        st.max_val[node] = val;
    }

    var p: usize = size - 1;

    while (p > 0) : (p -= 1) {
        const lc = p << 1;
        const rc = lc | 1;
        st.active_len[p] = st.active_len[lc] + st.active_len[rc];
        st.sum[p] = st.sum[lc] + st.sum[rc];
        st.min_val[p] = @min(st.min_val[lc], st.min_val[rc]);
        st.max_val[p] = @max(st.max_val[lc], st.max_val[rc]);
    }

    var acc = fnv_init;
    var i: u64 = 0;

    while (i < 80000) : (i += 1) {
        const r = mix(i +% 0x6a09e667f3bcc908);
        const a: usize = @intCast(r & 32767);
        const b: usize = @intCast((r >> 15) & 32767);
        const lo = @min(a, b);
        const hi = @max(a, b);
        const v: i64 = @as(i64, @intCast((r >> 30) & 255)) - 128;
        const op = (r >> 38) & 3;

        if (op == 0) {
            st.rangeAdd(lo, hi, v);
        } else if (op == 1) {
            st.rangeSet(lo, hi, v);
        } else if (op == 2) {
            const agg = st.rangeQuery(lo, hi);

            acc = fold(acc, signedToU64(agg.sum) ^ signedToU64(agg.min_val) ^ signedToU64(agg.max_val));
        } else {
            acc = fold(acc, signedToU64(st.rangeQuery(lo, hi).sum));
        }
    }

    const final_agg = st.rangeQuery(0, 32767);

    acc = fold(acc, signedToU64(final_agg.sum));
    acc = fold(acc, signedToU64(final_agg.min_val));

    return fold(acc, signedToU64(final_agg.max_val));
}

pub fn rowMatrixIkjMul(allocator: std.mem.Allocator) !u64 {
    const n: usize = 160;
    const total: usize = 25600;
    const a = try allocator.alloc(f64, total);

    defer allocator.free(a);

    const b = try allocator.alloc(f64, total);

    defer allocator.free(b);

    const bt = try allocator.alloc(f64, total);

    defer allocator.free(bt);

    const c = try allocator.alloc(f64, total);

    defer allocator.free(c);

    const d = try allocator.alloc(f64, total);

    defer allocator.free(d);

    var idx: usize = 0;

    while (idx < total) : (idx += 1) {
        const ra: i64 = @as(i64, @intCast(mix(@as(u64, idx) +% 0x9e3779b97f4a7c15) & 15)) - 8;
        const rb: i64 = @as(i64, @intCast(mix(@as(u64, idx) +% 0x517cc1b727220a95) & 15)) - 8;
        a[idx] = @as(f64, @floatFromInt(ra)) * 0.25;
        b[idx] = @as(f64, @floatFromInt(rb)) * 0.25;
    }

    const block: usize = 32;
    var ii: usize = 0;

    while (ii < n) : (ii += block) {
        const r_end = @min(ii + block, n);
        var jj: usize = 0;

        while (jj < n) : (jj += block) {
            const c_end = @min(jj + block, n);
            var r_i = ii;

            while (r_i < r_end) : (r_i += 1) {
                const src_row = r_i * n;
                var c_j = jj;

                while (c_j < c_end) : (c_j += 1) {
                    bt[c_j * n + r_i] = b[src_row + c_j];
                }
            }
        }
    }

    @memset(c, 0.0);

    var i: usize = 0;

    while (i < n) : (i += 1) {
        const a_row = i * n;
        const out_row = i * n;
        var k: usize = 0;

        while (k < n) : (k += 1) {
            const aik = a[a_row + k];
            const b_row = k * n;
            var j: usize = 0;

            while (j < n) : (j += 1) {
                c[out_row + j] += aik * bt[b_row + j];
            }
        }
    }

    idx = 0;

    while (idx < total) : (idx += 1) {
        d[idx] = c[idx] + a[idx] * 0.5;
    }

    var tr: f64 = 0.0;
    i = 0;

    while (i < n) : (i += 1) {
        tr += d[i * n + i];
    }

    var acc = fnv_init;

    idx = 0;

    while (idx < total) : (idx += 1) {
        const scaled: i64 = @intFromFloat(@round(d[idx] * 16.0));
        acc = fold(acc, signedToU64(scaled));
    }

    const tr_scaled: i64 = @intFromFloat(@round(tr * 16.0));

    return fold(acc, signedToU64(tr_scaled));
}
