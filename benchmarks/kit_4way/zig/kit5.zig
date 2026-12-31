const std = @import("std");
const fnv_init: u64 = 0xcbf29ce484222325;
const fnv_prime: u64 = 0x100000001b3;
const none_u32: u32 = std.math.maxInt(u32);
const u64_max: u64 = std.math.maxInt(u64);

inline fn mix(x0: u64) u64 {
    var x = x0;
    x = (x ^ (x >> 30)) *% 0xbf58476d1ce4e5b9;
    x = (x ^ (x >> 27)) *% 0x94d049bb133111eb;

    return x ^ (x >> 31);
}

inline fn fold(acc: u64, x: u64) u64 {
    return (acc ^ x) *% fnv_prime;
}

inline fn mixHash(key_id: u32) u64 {
    return mix(key_id);
}

inline fn scaleFloat(v: f64, fallback: u64) u64 {
    if (std.math.isFinite(v) and v < 1000000000000.0) {
        const s = @round(v * 10000.0);

        if (s <= 0.0) return 0;

        return @intFromFloat(s);
    }

    return fallback;
}

fn foldU32Slice(acc0: u64, xs: []const u32) u64 {
    var acc = fold(acc0, xs.len);

    for (xs) |v| {
        acc = fold(acc, v);
    }

    return acc;
}

const CsrGraph = struct {
    node_count: u32,
    offsets: []u32,
    targets: []u32,
    weights: []f64,
    fn deinit(self: *CsrGraph, allocator: std.mem.Allocator) void {
        allocator.free(self.offsets);
        allocator.free(self.targets);
        allocator.free(self.weights);
    }
};

fn csrFromEdges(
    allocator: std.mem.Allocator,
    node_count: u32,
    froms: []const u32,
    tos: []const u32,
    weights: []const f64,
) !CsrGraph {
    const n: usize = node_count;
    const offsets = try allocator.alloc(u32, n + 1);

    @memset(offsets, 0);

    const counts = try allocator.alloc(u32, n);

    defer allocator.free(counts);
    @memset(counts, 0);

    for (froms, tos) |u, v| {
        if (u < node_count and v < node_count) {
            counts[u] += 1;
        }
    }

    var acc: u32 = 0;

    for (0..n) |i| {
        const c = counts[i];

        counts[i] = acc;
        offsets[i] = acc;
        acc += c;
    }

    offsets[n] = acc;

    const targets = try allocator.alloc(u32, acc);
    const out_weights = try allocator.alloc(f64, acc);

    for (froms, tos, weights) |u, v, w| {
        if (u < node_count and v < node_count) {
            const pos = counts[u];

            targets[pos] = v;
            out_weights[pos] = w;
            counts[u] = pos + 1;
        }
    }

    return .{
        .node_count = node_count,
        .offsets = offsets,
        .targets = targets,
        .weights = out_weights,
    };
}

fn graphBfs(allocator: std.mem.Allocator, csr: *const CsrGraph, start: u32) ![]u32 {
    const n: usize = csr.node_count;
    const visited = try allocator.alloc(bool, n);

    defer allocator.free(visited);

    @memset(visited, false);

    var queue: std.ArrayList(u32) = .empty;

    try queue.ensureTotalCapacity(allocator, n);

    queue.appendAssumeCapacity(start);

    visited[start] = true;

    var head: usize = 0;
    var edge: u32 = csr.offsets[start];
    var edge_end: u32 = csr.offsets[start + 1];

    while (edge < edge_end or head + 1 < queue.items.len) {
        if (edge < edge_end) {
            const v = csr.targets[edge];

            edge += 1;

            if (!visited[v]) {
                visited[v] = true;

                queue.appendAssumeCapacity(v);
            }
        } else {
            head += 1;
            const u = queue.items[head];

            edge = csr.offsets[u];
            edge_end = csr.offsets[u + 1];
        }
    }

    return queue.toOwnedSlice(allocator);
}

fn graphDfs(allocator: std.mem.Allocator, csr: *const CsrGraph, start: u32) ![]u32 {
    const n: usize = csr.node_count;
    const visited = try allocator.alloc(bool, n);

    defer allocator.free(visited);

    @memset(visited, false);

    var order: std.ArrayList(u32) = .empty;

    try order.ensureTotalCapacity(allocator, n);

    var node_stack: std.ArrayList(u32) = .empty;

    defer node_stack.deinit(allocator);

    try node_stack.ensureTotalCapacity(allocator, n);

    var edge_stack: std.ArrayList(u32) = .empty;

    defer edge_stack.deinit(allocator);

    try edge_stack.ensureTotalCapacity(allocator, n);

    visited[start] = true;

    order.appendAssumeCapacity(start);
    node_stack.appendAssumeCapacity(start);
    edge_stack.appendAssumeCapacity(csr.offsets[start]);

    while (node_stack.items.len > 0) {
        const top = node_stack.items.len - 1;
        const u = node_stack.items[top];
        const e = edge_stack.items[top];
        const edge_end = csr.offsets[u + 1];

        if (e < edge_end) {
            edge_stack.items[top] = e + 1;
            const v = csr.targets[e];

            if (!visited[v]) {
                visited[v] = true;

                order.appendAssumeCapacity(v);
                node_stack.appendAssumeCapacity(v);
                edge_stack.appendAssumeCapacity(csr.offsets[v]);
            }
        } else {
            _ = node_stack.pop();
            _ = edge_stack.pop();
        }
    }

    return order.toOwnedSlice(allocator);
}

fn dsuFind(parent: []u32, x0: u32) u32 {
    var x = x0;

    while (parent[x] != x) {
        parent[x] = parent[parent[x]];
        x = parent[x];
    }

    return x;
}

fn graphWeakComponents(
    allocator: std.mem.Allocator,
    csr: *const CsrGraph,
) !struct { count: u32, comp_of: []u32 } {
    const n: usize = csr.node_count;
    const parent = try allocator.alloc(u32, n);

    defer allocator.free(parent);

    const rank = try allocator.alloc(u8, n);

    defer allocator.free(rank);
    @memset(rank, 0);

    for (0..n) |i| parent[i] = @intCast(i);

    for (0..n) |u| {
        var e = csr.offsets[u];
        const edge_end = csr.offsets[u + 1];

        while (e < edge_end) : (e += 1) {
            const v = csr.targets[e];
            const ru = dsuFind(parent, @intCast(u));
            const rv = dsuFind(parent, v);

            if (ru != rv) {
                if (rank[ru] < rank[rv]) {
                    parent[ru] = rv;
                } else if (rank[ru] > rank[rv]) {
                    parent[rv] = ru;
                } else {
                    parent[rv] = ru;
                    rank[ru] += 1;
                }
            }
        }
    }

    const root_to_comp = try allocator.alloc(u32, n);

    defer allocator.free(root_to_comp);

    @memset(root_to_comp, none_u32);

    const comp_of = try allocator.alloc(u32, n);
    var next_comp: u32 = 0;

    for (0..n) |i| {
        const r = dsuFind(parent, @intCast(i));

        if (root_to_comp[r] == none_u32) {
            root_to_comp[r] = next_comp;
            next_comp += 1;
        }

        comp_of[i] = root_to_comp[r];
    }

    return .{ .count = next_comp, .comp_of = comp_of };
}

fn graphTarjanScc(
    allocator: std.mem.Allocator,
    csr: *const CsrGraph,
) !struct { count: u32, comp_of: []u32 } {
    const n: usize = csr.node_count;
    const disc = try allocator.alloc(u32, n);

    defer allocator.free(disc);

    @memset(disc, none_u32);

    const low = try allocator.alloc(u32, n);

    defer allocator.free(low);
    @memset(low, 0);

    const on_stack = try allocator.alloc(bool, n);

    defer allocator.free(on_stack);
    @memset(on_stack, false);

    const comp_of = try allocator.alloc(u32, n);

    @memset(comp_of, none_u32);

    var scc_stack: std.ArrayList(u32) = .empty;

    defer scc_stack.deinit(allocator);

    try scc_stack.ensureTotalCapacity(allocator, n);

    var frame_nodes: std.ArrayList(u32) = .empty;

    defer frame_nodes.deinit(allocator);

    try frame_nodes.ensureTotalCapacity(allocator, n);

    var frame_edges: std.ArrayList(u32) = .empty;

    defer frame_edges.deinit(allocator);

    try frame_edges.ensureTotalCapacity(allocator, n);

    var timer: u32 = 0;
    var comp_count: u32 = 0;
    var start: usize = 0;

    while (frame_nodes.items.len > 0 or start < n) {
        if (frame_nodes.items.len == 0) {
            const node: u32 = @intCast(start);

            start += 1;

            if (disc[node] == none_u32) {
                disc[node] = timer;
                low[node] = timer;
                timer += 1;
                on_stack[node] = true;

                scc_stack.appendAssumeCapacity(node);
                frame_nodes.appendAssumeCapacity(node);
                frame_edges.appendAssumeCapacity(csr.offsets[node]);
            }
        } else {
            const top = frame_nodes.items.len - 1;
            const u = frame_nodes.items[top];
            const e = frame_edges.items[top];
            const edge_end = csr.offsets[u + 1];

            if (e < edge_end) {
                frame_edges.items[top] = e + 1;
                const v = csr.targets[e];

                if (disc[v] == none_u32) {
                    disc[v] = timer;
                    low[v] = timer;
                    timer += 1;
                    on_stack[v] = true;

                    scc_stack.appendAssumeCapacity(v);
                    frame_nodes.appendAssumeCapacity(v);
                    frame_edges.appendAssumeCapacity(csr.offsets[v]);
                } else if (on_stack[v] and disc[v] < low[u]) {
                    low[u] = disc[v];
                }
            } else {
                _ = frame_nodes.pop();
                _ = frame_edges.pop();

                if (low[u] == disc[u]) {
                    while (scc_stack.pop()) |popped| {
                        on_stack[popped] = false;
                        comp_of[popped] = comp_count;

                        if (popped == u) break;
                    }

                    comp_count += 1;
                }

                if (frame_nodes.items.len > 0) {
                    const parent = frame_nodes.items[frame_nodes.items.len - 1];

                    if (low[u] < low[parent]) {
                        low[parent] = low[u];
                    }
                }
            }
        }
    }

    return .{ .count = comp_count, .comp_of = comp_of };
}

fn graphKCore(allocator: std.mem.Allocator, csr: *const CsrGraph) ![]u32 {
    const n: usize = csr.node_count;
    const counts = try allocator.alloc(u32, n);

    defer allocator.free(counts);
    @memset(counts, 0);

    for (0..n) |u| {
        var e = csr.offsets[u];
        const edge_end = csr.offsets[u + 1];

        while (e < edge_end) : (e += 1) {
            const v = csr.targets[e];

            if (v != u) {
                counts[u] += 1;
                counts[v] += 1;
            }
        }
    }

    const raw_off = try allocator.alloc(u32, n + 1);

    defer allocator.free(raw_off);

    var acc: u32 = 0;

    for (0..n) |i| {
        const c = counts[i];

        counts[i] = acc;
        raw_off[i] = acc;
        acc += c;
    }

    raw_off[n] = acc;

    const raw_tgt = try allocator.alloc(u32, acc);

    defer allocator.free(raw_tgt);

    for (0..n) |u| {
        var e = csr.offsets[u];
        const edge_end = csr.offsets[u + 1];

        while (e < edge_end) : (e += 1) {
            const v = csr.targets[e];

            if (v != u) {
                const pos = counts[u];
                const rpos = counts[v];
                raw_tgt[pos] = v;
                counts[u] = pos + 1;
                raw_tgt[rpos] = @intCast(u);
                counts[v] = rpos + 1;
            }
        }
    }

    const seen = try allocator.alloc(u32, n);

    defer allocator.free(seen);
    @memset(seen, 0);

    const offsets = try allocator.alloc(u32, n + 1);

    defer allocator.free(offsets);

    offsets[0] = 0;

    var targets: std.ArrayList(u32) = .empty;

    defer targets.deinit(allocator);

    try targets.ensureTotalCapacity(allocator, acc);

    var stamp: u32 = 1;

    for (0..n) |u| {
        var e = raw_off[u];
        const edge_end = raw_off[u + 1];

        while (e < edge_end) : (e += 1) {
            const v = raw_tgt[e];

            if (seen[v] != stamp) {
                seen[v] = stamp;

                targets.appendAssumeCapacity(v);
            }
        }

        stamp += 1;
        offsets[u + 1] = @intCast(targets.items.len);
    }

    const deg = try allocator.alloc(u32, n);
    var max_deg: u32 = 0;

    for (0..n) |u| {
        const d = offsets[u + 1] - offsets[u];

        deg[u] = d;

        if (d > max_deg) max_deg = d;
    }

    const bin_len: usize = @as(usize, max_deg) + 1;
    const bin = try allocator.alloc(u32, bin_len);

    defer allocator.free(bin);

    @memset(bin, 0);

    for (0..n) |u| bin[deg[u]] += 1;

    acc = 0;

    for (0..bin_len) |d| {
        const num = bin[d];

        bin[d] = acc;
        acc += num;
    }

    const pos = try allocator.alloc(u32, n);

    defer allocator.free(pos);

    const vert = try allocator.alloc(u32, n);

    defer allocator.free(vert);

    for (0..n) |u| {
        const d = deg[u];
        const p = bin[d];
        pos[u] = p;
        vert[p] = @intCast(u);
        bin[d] = p + 1;
    }

    var d = max_deg;

    while (d > 0) : (d -= 1) {
        bin[d] = bin[d - 1];
    }

    bin[0] = 0;

    for (0..n) |i| {
        const v = vert[i];
        var e = offsets[v];
        const e_end = offsets[v + 1];

        while (e < e_end) : (e += 1) {
            const w = targets.items[e];

            if (deg[w] > deg[v]) {
                const du = deg[w];
                const pw = pos[w];
                const pu = bin[du];
                const u = vert[pu];

                if (w != u) {
                    pos[w] = pu;
                    vert[pw] = u;
                    pos[u] = pw;
                    vert[pu] = w;
                }

                bin[du] += 1;
                deg[w] -= 1;
            }
        }
    }

    return deg;
}

const HeapEntry = struct {
    priority: f64,
    slot: u32,
};

inline fn heapLess(a: HeapEntry, b: HeapEntry) bool {
    if (a.priority != b.priority) return a.priority < b.priority;

    return a.slot < b.slot;
}

const MinHeapU32 = struct {
    entries: std.ArrayList(HeapEntry) = .empty,
    pos_by_slot: std.ArrayList(u32) = .empty,
    values: std.ArrayList(u32) = .empty,
    free: std.ArrayList(u32) = .empty,
    fn deinit(self: *MinHeapU32, allocator: std.mem.Allocator) void {
        self.entries.deinit(allocator);
        self.pos_by_slot.deinit(allocator);
        self.values.deinit(allocator);
        self.free.deinit(allocator);
    }
    fn siftUp(self: *MinHeapU32, start: usize) void {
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

    fn siftDown(self: *MinHeapU32, start: usize) void {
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

    fn push(self: *MinHeapU32, allocator: std.mem.Allocator, priority: f64, value: u32) !u32 {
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
    fn pop(self: *MinHeapU32, allocator: std.mem.Allocator) !?struct { priority: f64, value: u32 } {
        if (self.entries.items.len == 0) return null;

        const root = self.entries.items[0];
        const val = self.values.items[root.slot];

        self.pos_by_slot.items[root.slot] = none_u32;

        try self.free.append(allocator, root.slot);

        const last = self.entries.pop().?;

        if (self.entries.items.len > 0) {
            self.entries.items[0] = last;
            self.pos_by_slot.items[last.slot] = 0;

            self.siftDown(0);
        }

        return .{ .priority = root.priority, .value = val };
    }
    fn updatePriority(self: *MinHeapU32, slot: u32, new_priority: f64) bool {
        if (slot >= self.pos_by_slot.items.len) return false;

        const pos = self.pos_by_slot.items[slot];

        if (pos == none_u32) return false;

        const old_priority = self.entries.items[pos].priority;

        self.entries.items[pos].priority = new_priority;

        if (new_priority < old_priority) {
            self.siftUp(pos);
        } else if (new_priority > old_priority) {
            self.siftDown(pos);
        }

        return true;
    }
};

fn graphDijkstra(
    allocator: std.mem.Allocator,
    csr: *const CsrGraph,
    start: u32,
) !struct { dist: []f64, prev: []u32 } {
    const n: usize = csr.node_count;
    const dist = try allocator.alloc(f64, n);

    @memset(dist, 1e300);

    const prev = try allocator.alloc(u32, n);

    @memset(prev, none_u32);

    const heap_slot = try allocator.alloc(u32, n);

    defer allocator.free(heap_slot);

    @memset(heap_slot, none_u32);

    var pq: MinHeapU32 = .{};

    defer pq.deinit(allocator);

    dist[start] = 0.0;
    heap_slot[start] = try pq.push(allocator, 0.0, start);

    while (try pq.pop(allocator)) |item| {
        const u = item.value;

        heap_slot[u] = none_u32;

        if (item.priority > dist[u]) continue;

        const base_dist = dist[u];
        var e = csr.offsets[u];
        const edge_end = csr.offsets[u + 1];

        while (e < edge_end) : (e += 1) {
            const v = csr.targets[e];
            const w = csr.weights[e];

            if (w >= 0.0) {
                const cand = base_dist + w;

                if (cand < dist[v]) {
                    dist[v] = cand;
                    prev[v] = u;
                    const slot = heap_slot[v];

                    if (slot == none_u32) {
                        heap_slot[v] = try pq.push(allocator, cand, v);
                    } else if (!pq.updatePriority(slot, cand)) {
                        heap_slot[v] = try pq.push(allocator, cand, v);
                    }
                }
            }
        }
    }

    return .{ .dist = dist, .prev = prev };
}

fn graphPageRank(
    allocator: std.mem.Allocator,
    csr: *const CsrGraph,
    damping: f64,
    iters: u32,
) ![]f64 {
    const n: usize = csr.node_count;
    const n_f: f64 = @floatFromInt(n);
    const base = (1.0 - damping) / n_f;
    const rank = try allocator.alloc(f64, n);

    @memset(rank, 1.0 / n_f);

    const incoming = try allocator.alloc(f64, n);

    defer allocator.free(incoming);
    @memset(incoming, 0.0);

    for (0..iters) |_| {
        var dangling_sum: f64 = 0.0;

        for (0..n) |u| {
            const e0 = csr.offsets[u];
            const e1 = csr.offsets[u + 1];

            if (e0 == e1) {
                dangling_sum += rank[u];
            } else {
                const deg: f64 = @floatFromInt(e1 - e0);
                const share = rank[u] / deg;
                var e = e0;

                while (e < e1) : (e += 1) {
                    incoming[csr.targets[e]] += share;
                }
            }
        }

        const offset = base + damping * (dangling_sum / n_f);

        for (0..n) |i| {
            rank[i] = offset + damping * incoming[i];
            incoming[i] = 0.0;
        }
    }

    return rank;
}

pub fn rowGraphCsrAlgos(allocator: std.mem.Allocator) !u64 {
    const n: u32 = 1024;
    const m: usize = 5120;
    const froms = try allocator.alloc(u32, m);

    defer allocator.free(froms);

    const tos = try allocator.alloc(u32, m);

    defer allocator.free(tos);

    const weights = try allocator.alloc(f64, m);

    defer allocator.free(weights);

    for (0..m) |i| {
        const iu: u64 = @intCast(i);
        froms[i] = @truncate(mix(iu) % n);
        tos[i] = @truncate(mix(iu +% 0x9e3779b97f4a7c15) % n);
        weights[i] = @floatFromInt((mix(iu +% 0x517cc1b727220a95) & 255) + 1);
    }

    var csr = try csrFromEdges(allocator, n, froms, tos, weights);

    defer csr.deinit(allocator);

    const bfs_order = try graphBfs(allocator, &csr, 0);

    defer allocator.free(bfs_order);

    const dfs_order = try graphDfs(allocator, &csr, 0);

    defer allocator.free(dfs_order);

    const wcc = try graphWeakComponents(allocator, &csr);

    defer allocator.free(wcc.comp_of);

    const scc = try graphTarjanScc(allocator, &csr);

    defer allocator.free(scc.comp_of);

    const core = try graphKCore(allocator, &csr);

    defer allocator.free(core);

    const dijk = try graphDijkstra(allocator, &csr, 0);

    defer {
        allocator.free(dijk.dist);
        allocator.free(dijk.prev);
    }

    const ranks = try graphPageRank(allocator, &csr, 0.85, 8);

    defer allocator.free(ranks);

    var acc = fnv_init;

    acc = foldU32Slice(acc, bfs_order);
    acc = foldU32Slice(acc, dfs_order);
    acc = foldU32Slice(fold(acc, wcc.count), wcc.comp_of);
    acc = foldU32Slice(fold(acc, scc.count), scc.comp_of);
    acc = foldU32Slice(acc, core);
    acc = fold(acc, dijk.dist.len);

    for (dijk.dist, dijk.prev) |d, p| {
        acc = fold(acc, scaleFloat(d, u64_max));
        acc = fold(acc, p);
    }

    acc = fold(acc, ranks.len);

    for (ranks) |r| {
        acc = fold(acc, scaleFloat(r, 0));
    }

    return acc;
}

inline fn chunkAt(hash: u64, depth: u32) u32 {
    const shift: u6 = @intCast(depth * 5);

    return @truncate((hash >> shift) & 31);
}

inline fn classForCount(count: u32) u8 {
    if (count <= 2) return 0;
    if (count <= 4) return 1;
    if (count <= 8) return 2;
    if (count <= 16) return 3;

    return 4;
}

const MapSnap = struct {
    root: u32,
    size: u64,
    tx: u32,
};

const MapBatch = struct {
    root: u32,
    size: u64,
    tx: u32,
};

const HamtPool = struct {
    key_to_id: std.AutoArrayHashMapUnmanaged(u64, u32) = .empty,
    next_key_id: u32 = 0,
    values: std.ArrayList(u64) = .empty,
    free_vals: std.ArrayList(u32) = .empty,
    blocks: [5]std.ArrayList(u32) = .{ .empty, .empty, .empty, .empty, .empty },
    free_blocks: [5]std.ArrayList(u32) = .{ .empty, .empty, .empty, .empty, .empty },
    bitmap: std.ArrayList(u32) = .empty,
    child_class: std.ArrayList(u8) = .empty,
    child_base: std.ArrayList(u32) = .empty,
    owner_tx: std.ArrayList(u32) = .empty,
    rc: std.ArrayList(u32) = .empty,
    is_leaf: std.ArrayList(bool) = .empty,
    leaf_key_id: std.ArrayList(u32) = .empty,
    leaf_val_slot: std.ArrayList(u32) = .empty,
    free_nodes: std.ArrayList(u32) = .empty,
    live_nodes: u64 = 0,
    next_tx: u32 = 1,
    empty_snap: MapSnap = .{ .root = none_u32, .size = 0, .tx = 0 },
    fn deinit(self: *HamtPool, allocator: std.mem.Allocator) void {
        self.key_to_id.deinit(allocator);
        self.values.deinit(allocator);
        self.free_vals.deinit(allocator);

        for (&self.blocks) |*b| b.deinit(allocator);
        for (&self.free_blocks) |*fb| fb.deinit(allocator);

        self.bitmap.deinit(allocator);
        self.child_class.deinit(allocator);
        self.child_base.deinit(allocator);
        self.owner_tx.deinit(allocator);
        self.rc.deinit(allocator);
        self.is_leaf.deinit(allocator);
        self.leaf_key_id.deinit(allocator);
        self.leaf_val_slot.deinit(allocator);
        self.free_nodes.deinit(allocator);
    }
    fn allocBlock(self: *HamtPool, allocator: std.mem.Allocator, cls: u8) !u32 {
        if (self.free_blocks[cls].pop()) |recycled| return recycled;

        const cap: usize = @as(usize, 2) << @as(u3, @intCast(cls));
        const base: u32 = @intCast(self.blocks[cls].items.len);

        try self.blocks[cls].appendNTimes(allocator, none_u32, cap);

        return base;
    }
    fn freeBlock(self: *HamtPool, allocator: std.mem.Allocator, cls: u8, base: u32) !void {
        try self.free_blocks[cls].append(allocator, base);
    }
    fn allocInternal(self: *HamtPool, allocator: std.mem.Allocator, bm: u32, cls: u8, base: u32, tx: u32) !u32 {
        self.live_nodes += 1;

        if (self.free_nodes.pop()) |id| {
            self.bitmap.items[id] = bm;
            self.child_class.items[id] = cls;
            self.child_base.items[id] = base;
            self.owner_tx.items[id] = tx;
            self.rc.items[id] = 1;
            self.is_leaf.items[id] = false;
            self.leaf_key_id.items[id] = none_u32;
            self.leaf_val_slot.items[id] = none_u32;

            return id;
        }

        const id: u32 = @intCast(self.rc.items.len);

        try self.bitmap.append(allocator, bm);
        try self.child_class.append(allocator, cls);
        try self.child_base.append(allocator, base);
        try self.owner_tx.append(allocator, tx);
        try self.rc.append(allocator, 1);
        try self.is_leaf.append(allocator, false);
        try self.leaf_key_id.append(allocator, none_u32);
        try self.leaf_val_slot.append(allocator, none_u32);

        return id;
    }
    fn allocLeaf(self: *HamtPool, allocator: std.mem.Allocator, key_id: u32, value: u64, tx: u32) !u32 {
        const vslot: u32 = if (self.free_vals.pop()) |recycled| blk: {
            self.values.items[recycled] = value;

            break :blk recycled;
        } else blk: {
            const idx: u32 = @intCast(self.values.items.len);

            try self.values.append(allocator, value);

            break :blk idx;
        };

        self.live_nodes += 1;

        if (self.free_nodes.pop()) |id| {
            self.bitmap.items[id] = 0;
            self.child_class.items[id] = 0;
            self.child_base.items[id] = none_u32;
            self.owner_tx.items[id] = tx;
            self.rc.items[id] = 1;
            self.is_leaf.items[id] = true;
            self.leaf_key_id.items[id] = key_id;
            self.leaf_val_slot.items[id] = vslot;

            return id;
        }

        const id: u32 = @intCast(self.rc.items.len);

        try self.bitmap.append(allocator, 0);
        try self.child_class.append(allocator, 0);
        try self.child_base.append(allocator, none_u32);
        try self.owner_tx.append(allocator, tx);
        try self.rc.append(allocator, 1);
        try self.is_leaf.append(allocator, true);
        try self.leaf_key_id.append(allocator, key_id);
        try self.leaf_val_slot.append(allocator, vslot);

        return id;
    }
    fn internKey(self: *HamtPool, allocator: std.mem.Allocator, key: u64) !u32 {
        if (self.key_to_id.get(key)) |id| return id;

        const next_id = self.next_key_id;

        self.next_key_id += 1;

        try self.key_to_id.put(allocator, key, next_id);

        return next_id;
    }
    fn retainSnap(self: *HamtPool, snap: MapSnap) void {
        if (snap.root != none_u32) self.rc.items[snap.root] += 1;
    }
    fn releaseNode(self: *HamtPool, allocator: std.mem.Allocator, node: u32) !void {
        if (node == none_u32) return;

        var stack: std.ArrayList(u32) = .empty;

        defer stack.deinit(allocator);

        try stack.append(allocator, node);

        while (stack.pop()) |cur| {
            if (cur == none_u32) continue;

            const cur_rc = self.rc.items[cur];

            if (cur_rc == 0) continue;

            const next_rc = cur_rc - 1;

            self.rc.items[cur] = next_rc;

            if (next_rc != 0) continue;

            if (self.is_leaf.items[cur]) {
                const vslot = self.leaf_val_slot.items[cur];

                if (vslot != none_u32) {
                    self.values.items[vslot] = 0;

                    try self.free_vals.append(allocator, vslot);

                    self.leaf_val_slot.items[cur] = none_u32;
                }

                try self.free_nodes.append(allocator, cur);

                self.live_nodes -= 1;
            } else {
                const bm = self.bitmap.items[cur];
                const cls = self.child_class.items[cur];
                const base = self.child_base.items[cur];
                const count: u32 = @popCount(bm);

                for (0..count) |i| {
                    try stack.append(allocator, self.blocks[cls].items[base + i]);
                }

                try self.freeBlock(allocator, cls, base);

                self.bitmap.items[cur] = 0;
                self.child_base.items[cur] = none_u32;

                try self.free_nodes.append(allocator, cur);

                self.live_nodes -= 1;
            }
        }
    }
    fn releaseSnap(self: *HamtPool, allocator: std.mem.Allocator, snap: MapSnap) !void {
        try self.releaseNode(allocator, snap.root);
    }

    fn beginBatch(self: *HamtPool, snap: MapSnap) MapBatch {
        const tx = self.next_tx;

        self.next_tx += 1;

        self.retainSnap(snap);

        return .{ .root = snap.root, .size = snap.size, .tx = tx };
    }
    fn commitBatch(self: *HamtPool, batch: MapBatch) MapSnap {
        self.next_tx += 1;

        return .{ .root = batch.root, .size = batch.size, .tx = batch.tx };
    }
    fn get(self: *const HamtPool, snap: MapSnap, key: u64) ?u64 {
        if (snap.root == none_u32) return null;

        const key_id = self.key_to_id.get(key) orelse return null;
        const hash = mixHash(key_id);
        var cur = snap.root;
        var depth: u32 = 0;

        while (true) {
            if (self.is_leaf.items[cur]) {
                if (self.leaf_key_id.items[cur] == key_id) {
                    return self.values.items[self.leaf_val_slot.items[cur]];
                }

                return null;
            }

            const chunk = chunkAt(hash, depth);
            const bit = @as(u32, 1) << @as(u5, @intCast(chunk));
            const bm = self.bitmap.items[cur];

            if ((bm & bit) == 0) return null;

            const slot: u32 = @popCount(bm & (bit - 1));
            const cls = self.child_class.items[cur];
            const base = self.child_base.items[cur];

            cur = self.blocks[cls].items[base + slot];
            depth += 1;
        }
    }
    fn rebuildPath(
        self: *HamtPool,
        allocator: std.mem.Allocator,
        batch: *MapBatch,
        path_nodes: []const u32,
        path_slots: []const u32,
        initial_child: u32,
    ) !void {
        var i = path_nodes.len;
        var child = initial_child;

        while (true) {
            if (i == 0) {
                const old_root = batch.root;
                batch.root = child;

                try self.releaseNode(allocator, old_root);

                return;
            }

            i -= 1;
            const parent = path_nodes[i];
            const slot = path_slots[i];
            const p_cls = self.child_class.items[parent];
            const p_base = self.child_base.items[parent];
            const p_bm = self.bitmap.items[parent];

            if (self.owner_tx.items[parent] == batch.tx and self.rc.items[parent] == 1) {
                const old_ch = self.blocks[p_cls].items[p_base + slot];

                self.blocks[p_cls].items[p_base + slot] = child;

                try self.releaseNode(allocator, old_ch);

                return;
            }

            const count: u32 = @popCount(p_bm);
            const new_base = try self.allocBlock(allocator, p_cls);

            for (0..count) |j| {
                if (j == slot) {
                    self.blocks[p_cls].items[new_base + j] = child;
                } else {
                    const ch = self.blocks[p_cls].items[p_base + j];
                    self.blocks[p_cls].items[new_base + j] = ch;
                    self.rc.items[ch] += 1;
                }
            }

            child = try self.allocInternal(allocator, p_bm, p_cls, new_base, batch.tx);
        }
    }
    fn setMut(self: *HamtPool, allocator: std.mem.Allocator, batch: *MapBatch, key: u64, value: u64) !void {
        const key_id = try self.internKey(allocator, key);

        if (batch.root == none_u32) {
            batch.root = try self.allocLeaf(allocator, key_id, value, batch.tx);
            batch.size = 1;

            return;
        }

        const new_hash = mixHash(key_id);
        var path_nodes: [16]u32 = undefined;
        var path_slots: [16]u32 = undefined;
        var path_len: usize = 0;
        var cur = batch.root;
        var depth: u32 = 0;
        var slot: u32 = 0;
        var bit: u32 = 0;
        var hit_empty = false;

        while (!self.is_leaf.items[cur]) {
            const chunk = chunkAt(new_hash, depth);
            bit = @as(u32, 1) << @as(u5, @intCast(chunk));

            const bm = self.bitmap.items[cur];

            slot = @popCount(bm & (bit - 1));

            if ((bm & bit) == 0) {
                hit_empty = true;

                break;
            }

            path_nodes[path_len] = cur;
            path_slots[path_len] = slot;
            path_len += 1;
            const cls = self.child_class.items[cur];
            const base = self.child_base.items[cur];

            cur = self.blocks[cls].items[base + slot];
            depth += 1;
        }

        if (hit_empty) {
            const new_leaf = try self.allocLeaf(allocator, key_id, value, batch.tx);
            batch.size += 1;
            const old_bm = self.bitmap.items[cur];
            const old_cls = self.child_class.items[cur];
            const old_base = self.child_base.items[cur];
            const old_count: u32 = @popCount(old_bm);
            const new_bm = old_bm | bit;
            const new_cls = classForCount(old_count + 1);

            if (self.owner_tx.items[cur] == batch.tx and self.rc.items[cur] == 1) {
                if (new_cls == old_cls) {
                    var i = old_count;

                    while (i > slot) : (i -= 1) {
                        self.blocks[old_cls].items[old_base + i] = self.blocks[old_cls].items[old_base + i - 1];
                    }

                    self.blocks[old_cls].items[old_base + slot] = new_leaf;
                    self.bitmap.items[cur] = new_bm;
                } else {
                    const new_base = try self.allocBlock(allocator, new_cls);

                    for (0..old_count) |j| {
                        const dst = if (j < slot) j else j + 1;
                        self.blocks[new_cls].items[new_base + dst] = self.blocks[old_cls].items[old_base + j];
                    }

                    self.blocks[new_cls].items[new_base + slot] = new_leaf;

                    try self.freeBlock(allocator, old_cls, old_base);

                    self.bitmap.items[cur] = new_bm;
                    self.child_class.items[cur] = new_cls;
                    self.child_base.items[cur] = new_base;
                }

                return;
            }

            const new_base = try self.allocBlock(allocator, new_cls);

            for (0..old_count) |j| {
                const ch = self.blocks[old_cls].items[old_base + j];
                const dst = if (j < slot) j else j + 1;
                self.blocks[new_cls].items[new_base + dst] = ch;
                self.rc.items[ch] += 1;
            }

            self.blocks[new_cls].items[new_base + slot] = new_leaf;

            const new_node = try self.allocInternal(allocator, new_bm, new_cls, new_base, batch.tx);

            try self.rebuildPath(allocator, batch, path_nodes[0..path_len], path_slots[0..path_len], new_node);

            return;
        }

        const old_key_id = self.leaf_key_id.items[cur];

        if (old_key_id == key_id) {
            if (self.owner_tx.items[cur] == batch.tx and self.rc.items[cur] == 1) {
                self.values.items[self.leaf_val_slot.items[cur]] = value;
            } else {
                const new_leaf = try self.allocLeaf(allocator, key_id, value, batch.tx);

                try self.rebuildPath(allocator, batch, path_nodes[0..path_len], path_slots[0..path_len], new_leaf);
            }

            return;
        }

        const new_leaf = try self.allocLeaf(allocator, key_id, value, batch.tx);
        const old_hash = mixHash(old_key_id);
        batch.size += 1;
        var split_depth = depth;

        while (split_depth < 12 and chunkAt(old_hash, split_depth) == chunkAt(new_hash, split_depth)) {
            split_depth += 1;
        }

        const c_old = chunkAt(old_hash, split_depth);
        const c_new = chunkAt(new_hash, split_depth);
        const bm = (@as(u32, 1) << @as(u5, @intCast(c_old))) | (@as(u32, 1) << @as(u5, @intCast(c_new)));
        const base = try self.allocBlock(allocator, 0);

        if (c_old < c_new) {
            self.blocks[0].items[base] = cur;
            self.blocks[0].items[base + 1] = new_leaf;
        } else {
            self.blocks[0].items[base] = new_leaf;
            self.blocks[0].items[base + 1] = cur;
        }

        self.rc.items[cur] += 1;
        var top = try self.allocInternal(allocator, bm, 0, base, batch.tx);
        var d = split_depth;

        while (d > depth) {
            d -= 1;
            const c = chunkAt(new_hash, d);
            const cbm = @as(u32, 1) << @as(u5, @intCast(c));
            const cbase = try self.allocBlock(allocator, 0);
            self.blocks[0].items[cbase] = top;
            top = try self.allocInternal(allocator, cbm, 0, cbase, batch.tx);
        }

        try self.rebuildPath(allocator, batch, path_nodes[0..path_len], path_slots[0..path_len], top);
    }
    fn set(self: *HamtPool, allocator: std.mem.Allocator, snap: MapSnap, key: u64, value: u64) !MapSnap {
        var batch = self.beginBatch(snap);

        try self.setMut(allocator, &batch, key, value);

        return self.commitBatch(batch);
    }
};

pub fn rowPersistentMapHamt(allocator: std.mem.Allocator) !u64 {
    const base_count: u64 = 16384;
    const step_count: u64 = 500;
    const probe_count: u64 = 2000;
    var pool: HamtPool = .{};

    defer pool.deinit(allocator);

    var batch0 = pool.beginBatch(pool.empty_snap);

    for (0..base_count) |i| {
        const iu: u64 = @intCast(i);

        try pool.setMut(allocator, &batch0, mix(iu + 1), (iu * 3) + 7);
    }

    const base_snap = pool.commitBatch(batch0);
    var snaps: std.ArrayList(MapSnap) = .empty;

    defer snaps.deinit(allocator);

    try snaps.ensureTotalCapacity(allocator, step_count);

    var acc = fold(fnv_init, base_snap.size);
    var cur = base_snap;

    for (0..step_count) |i| {
        const iu: u64 = @intCast(i);
        const next = try pool.set(allocator, cur, mix(iu + base_count + 1), (iu * 11) + 3);

        acc = fold(acc, next.size);

        snaps.appendAssumeCapacity(next);

        cur = next;
    }

    var drag_batch = pool.beginBatch(base_snap);

    for (0..step_count) |i| {
        const iu: u64 = @intCast(i);

        try pool.setMut(allocator, &drag_batch, mix(iu + 1), (iu * 17) + 19);
    }

    const drag_snap = pool.commitBatch(drag_batch);

    for (0..probe_count) |q| {
        const qu: u64 = @intCast(q);
        const idx = mix(qu +% 0x9e3779b97f4a7c15) % (base_count + step_count);
        const key = mix(idx + 1);
        const v_base = pool.get(base_snap, key);
        const v_drag = pool.get(drag_snap, key);

        acc = fold(acc, if (v_base != null) 1 else 0);
        acc = fold(acc, v_base orelse 0);
        acc = fold(acc, if (v_drag != null) 1 else 0);
        acc = fold(acc, v_drag orelse 0);
    }

    var bad: u64 = 0;

    for (0..step_count) |i| {
        const iu: u64 = @intCast(i);
        const got = pool.get(base_snap, mix(iu + 1));

        if (got == null or got.? != (iu * 3) + 7) bad += 1;
    }

    for (snaps.items) |s| try pool.releaseSnap(allocator, s);
    try pool.releaseSnap(allocator, drag_snap);
    try pool.releaseSnap(allocator, base_snap);

    acc = fold(acc, bad);

    return fold(acc, pool.live_nodes);
}

const HamtSetPool = struct {
    key_to_id: std.AutoArrayHashMapUnmanaged(u64, u32) = .empty,
    next_key_id: u32 = 0,
    blocks: [5]std.ArrayList(u32) = .{ .empty, .empty, .empty, .empty, .empty },
    free_blocks: [5]std.ArrayList(u32) = .{ .empty, .empty, .empty, .empty, .empty },
    bitmap: std.ArrayList(u32) = .empty,
    child_class: std.ArrayList(u8) = .empty,
    child_base: std.ArrayList(u32) = .empty,
    owner_tx: std.ArrayList(u32) = .empty,
    rc: std.ArrayList(u32) = .empty,
    is_leaf: std.ArrayList(bool) = .empty,
    leaf_key_id: std.ArrayList(u32) = .empty,
    free_nodes: std.ArrayList(u32) = .empty,
    live_nodes: u64 = 0,
    next_tx: u32 = 1,
    empty_snap: MapSnap = .{ .root = none_u32, .size = 0, .tx = 0 },
    fn deinit(self: *HamtSetPool, allocator: std.mem.Allocator) void {
        self.key_to_id.deinit(allocator);

        for (&self.blocks) |*b| b.deinit(allocator);
        for (&self.free_blocks) |*fb| fb.deinit(allocator);

        self.bitmap.deinit(allocator);
        self.child_class.deinit(allocator);
        self.child_base.deinit(allocator);
        self.owner_tx.deinit(allocator);
        self.rc.deinit(allocator);
        self.is_leaf.deinit(allocator);
        self.leaf_key_id.deinit(allocator);
        self.free_nodes.deinit(allocator);
    }
    fn allocBlock(self: *HamtSetPool, allocator: std.mem.Allocator, cls: u8) !u32 {
        if (self.free_blocks[cls].pop()) |recycled| return recycled;

        const cap: usize = @as(usize, 2) << @as(u3, @intCast(cls));
        const base: u32 = @intCast(self.blocks[cls].items.len);

        try self.blocks[cls].appendNTimes(allocator, none_u32, cap);

        return base;
    }
    fn freeBlock(self: *HamtSetPool, allocator: std.mem.Allocator, cls: u8, base: u32) !void {
        try self.free_blocks[cls].append(allocator, base);
    }
    fn allocInternal(self: *HamtSetPool, allocator: std.mem.Allocator, bm: u32, cls: u8, base: u32, tx: u32) !u32 {
        self.live_nodes += 1;

        if (self.free_nodes.pop()) |id| {
            self.bitmap.items[id] = bm;
            self.child_class.items[id] = cls;
            self.child_base.items[id] = base;
            self.owner_tx.items[id] = tx;
            self.rc.items[id] = 1;
            self.is_leaf.items[id] = false;
            self.leaf_key_id.items[id] = none_u32;

            return id;
        }

        const id: u32 = @intCast(self.rc.items.len);

        try self.bitmap.append(allocator, bm);
        try self.child_class.append(allocator, cls);
        try self.child_base.append(allocator, base);
        try self.owner_tx.append(allocator, tx);
        try self.rc.append(allocator, 1);
        try self.is_leaf.append(allocator, false);
        try self.leaf_key_id.append(allocator, none_u32);

        return id;
    }
    fn allocLeaf(self: *HamtSetPool, allocator: std.mem.Allocator, key_id: u32, tx: u32) !u32 {
        self.live_nodes += 1;

        if (self.free_nodes.pop()) |id| {
            self.bitmap.items[id] = 0;
            self.child_class.items[id] = 0;
            self.child_base.items[id] = none_u32;
            self.owner_tx.items[id] = tx;
            self.rc.items[id] = 1;
            self.is_leaf.items[id] = true;
            self.leaf_key_id.items[id] = key_id;

            return id;
        }

        const id: u32 = @intCast(self.rc.items.len);

        try self.bitmap.append(allocator, 0);
        try self.child_class.append(allocator, 0);
        try self.child_base.append(allocator, none_u32);
        try self.owner_tx.append(allocator, tx);
        try self.rc.append(allocator, 1);
        try self.is_leaf.append(allocator, true);
        try self.leaf_key_id.append(allocator, key_id);

        return id;
    }
    fn internKey(self: *HamtSetPool, allocator: std.mem.Allocator, key: u64) !u32 {
        if (self.key_to_id.get(key)) |id| return id;

        const next_id = self.next_key_id;

        self.next_key_id += 1;

        try self.key_to_id.put(allocator, key, next_id);

        return next_id;
    }
    fn retainSnap(self: *HamtSetPool, snap: MapSnap) void {
        if (snap.root != none_u32) self.rc.items[snap.root] += 1;
    }
    fn releaseNode(self: *HamtSetPool, allocator: std.mem.Allocator, node: u32) !void {
        if (node == none_u32) return;

        var stack: std.ArrayList(u32) = .empty;

        defer stack.deinit(allocator);

        try stack.append(allocator, node);

        while (stack.pop()) |cur| {
            if (cur == none_u32) continue;

            const cur_rc = self.rc.items[cur];

            if (cur_rc == 0) continue;

            const next_rc = cur_rc - 1;

            self.rc.items[cur] = next_rc;

            if (next_rc != 0) continue;

            if (self.is_leaf.items[cur]) {
                try self.free_nodes.append(allocator, cur);

                self.live_nodes -= 1;
            } else {
                const bm = self.bitmap.items[cur];
                const cls = self.child_class.items[cur];
                const base = self.child_base.items[cur];
                const count: u32 = @popCount(bm);

                for (0..count) |i| {
                    try stack.append(allocator, self.blocks[cls].items[base + i]);
                }

                try self.freeBlock(allocator, cls, base);

                self.bitmap.items[cur] = 0;
                self.child_base.items[cur] = none_u32;

                try self.free_nodes.append(allocator, cur);

                self.live_nodes -= 1;
            }
        }
    }
    fn releaseSnap(self: *HamtSetPool, allocator: std.mem.Allocator, snap: MapSnap) !void {
        try self.releaseNode(allocator, snap.root);
    }
    fn beginBatch(self: *HamtSetPool, snap: MapSnap) MapBatch {
        const tx = self.next_tx;

        self.next_tx += 1;

        self.retainSnap(snap);

        return .{ .root = snap.root, .size = snap.size, .tx = tx };
    }
    fn commitBatch(self: *HamtSetPool, batch: MapBatch) MapSnap {
        self.next_tx += 1;

        return .{ .root = batch.root, .size = batch.size, .tx = batch.tx };
    }
    fn has(self: *const HamtSetPool, snap: MapSnap, key: u64) bool {
        if (snap.root == none_u32) return false;

        const key_id = self.key_to_id.get(key) orelse return false;
        const hash = mixHash(key_id);
        var cur = snap.root;
        var depth: u32 = 0;

        while (true) {
            if (self.is_leaf.items[cur]) {
                return self.leaf_key_id.items[cur] == key_id;
            }

            const chunk = chunkAt(hash, depth);
            const bit = @as(u32, 1) << @as(u5, @intCast(chunk));
            const bm = self.bitmap.items[cur];

            if ((bm & bit) == 0) return false;

            const slot: u32 = @popCount(bm & (bit - 1));
            const cls = self.child_class.items[cur];
            const base = self.child_base.items[cur];

            cur = self.blocks[cls].items[base + slot];
            depth += 1;
        }
    }
    fn rebuildPath(
        self: *HamtSetPool,
        allocator: std.mem.Allocator,
        batch: *MapBatch,
        path_nodes: []const u32,
        path_slots: []const u32,
        initial_child: u32,
    ) !void {
        var i = path_nodes.len;
        var child = initial_child;

        while (true) {
            if (i == 0) {
                const old_root = batch.root;
                batch.root = child;

                try self.releaseNode(allocator, old_root);

                return;
            }

            i -= 1;
            const parent = path_nodes[i];
            const slot = path_slots[i];
            const p_cls = self.child_class.items[parent];
            const p_base = self.child_base.items[parent];
            const p_bm = self.bitmap.items[parent];

            if (self.owner_tx.items[parent] == batch.tx and self.rc.items[parent] == 1) {
                const old_ch = self.blocks[p_cls].items[p_base + slot];

                self.blocks[p_cls].items[p_base + slot] = child;

                try self.releaseNode(allocator, old_ch);

                return;
            }

            const count: u32 = @popCount(p_bm);
            const new_base = try self.allocBlock(allocator, p_cls);

            for (0..count) |j| {
                if (j == slot) {
                    self.blocks[p_cls].items[new_base + j] = child;
                } else {
                    const ch = self.blocks[p_cls].items[p_base + j];
                    self.blocks[p_cls].items[new_base + j] = ch;
                    self.rc.items[ch] += 1;
                }
            }

            child = try self.allocInternal(allocator, p_bm, p_cls, new_base, batch.tx);
        }
    }
    fn addMut(self: *HamtSetPool, allocator: std.mem.Allocator, batch: *MapBatch, key: u64) !void {
        const key_id = try self.internKey(allocator, key);

        if (batch.root == none_u32) {
            batch.root = try self.allocLeaf(allocator, key_id, batch.tx);
            batch.size = 1;

            return;
        }

        const new_hash = mixHash(key_id);
        var path_nodes: [16]u32 = undefined;
        var path_slots: [16]u32 = undefined;
        var path_len: usize = 0;
        var cur = batch.root;
        var depth: u32 = 0;
        var slot: u32 = 0;
        var bit: u32 = 0;
        var hit_empty = false;

        while (!self.is_leaf.items[cur]) {
            const chunk = chunkAt(new_hash, depth);
            bit = @as(u32, 1) << @as(u5, @intCast(chunk));

            const bm = self.bitmap.items[cur];

            slot = @popCount(bm & (bit - 1));

            if ((bm & bit) == 0) {
                hit_empty = true;

                break;
            }

            path_nodes[path_len] = cur;
            path_slots[path_len] = slot;
            path_len += 1;
            const cls = self.child_class.items[cur];
            const base = self.child_base.items[cur];

            cur = self.blocks[cls].items[base + slot];
            depth += 1;
        }

        if (hit_empty) {
            const new_leaf = try self.allocLeaf(allocator, key_id, batch.tx);
            batch.size += 1;
            const old_bm = self.bitmap.items[cur];
            const old_cls = self.child_class.items[cur];
            const old_base = self.child_base.items[cur];
            const old_count: u32 = @popCount(old_bm);
            const new_bm = old_bm | bit;
            const new_cls = classForCount(old_count + 1);

            if (self.owner_tx.items[cur] == batch.tx and self.rc.items[cur] == 1) {
                if (new_cls == old_cls) {
                    var i = old_count;

                    while (i > slot) : (i -= 1) {
                        self.blocks[old_cls].items[old_base + i] = self.blocks[old_cls].items[old_base + i - 1];
                    }

                    self.blocks[old_cls].items[old_base + slot] = new_leaf;
                    self.bitmap.items[cur] = new_bm;
                } else {
                    const new_base = try self.allocBlock(allocator, new_cls);

                    for (0..old_count) |j| {
                        const dst = if (j < slot) j else j + 1;
                        self.blocks[new_cls].items[new_base + dst] = self.blocks[old_cls].items[old_base + j];
                    }

                    self.blocks[new_cls].items[new_base + slot] = new_leaf;

                    try self.freeBlock(allocator, old_cls, old_base);

                    self.bitmap.items[cur] = new_bm;
                    self.child_class.items[cur] = new_cls;
                    self.child_base.items[cur] = new_base;
                }

                return;
            }

            const new_base = try self.allocBlock(allocator, new_cls);

            for (0..old_count) |j| {
                const ch = self.blocks[old_cls].items[old_base + j];
                const dst = if (j < slot) j else j + 1;
                self.blocks[new_cls].items[new_base + dst] = ch;
                self.rc.items[ch] += 1;
            }

            self.blocks[new_cls].items[new_base + slot] = new_leaf;

            const new_node = try self.allocInternal(allocator, new_bm, new_cls, new_base, batch.tx);

            try self.rebuildPath(allocator, batch, path_nodes[0..path_len], path_slots[0..path_len], new_node);

            return;
        }

        const old_key_id = self.leaf_key_id.items[cur];

        if (old_key_id == key_id) return;

        const new_leaf = try self.allocLeaf(allocator, key_id, batch.tx);
        const old_hash = mixHash(old_key_id);
        batch.size += 1;
        var split_depth = depth;

        while (split_depth < 12 and chunkAt(old_hash, split_depth) == chunkAt(new_hash, split_depth)) {
            split_depth += 1;
        }

        const c_old = chunkAt(old_hash, split_depth);
        const c_new = chunkAt(new_hash, split_depth);
        const bm = (@as(u32, 1) << @as(u5, @intCast(c_old))) | (@as(u32, 1) << @as(u5, @intCast(c_new)));
        const base = try self.allocBlock(allocator, 0);

        if (c_old < c_new) {
            self.blocks[0].items[base] = cur;
            self.blocks[0].items[base + 1] = new_leaf;
        } else {
            self.blocks[0].items[base] = new_leaf;
            self.blocks[0].items[base + 1] = cur;
        }

        self.rc.items[cur] += 1;
        var top = try self.allocInternal(allocator, bm, 0, base, batch.tx);
        var d = split_depth;

        while (d > depth) {
            d -= 1;
            const c = chunkAt(new_hash, d);
            const cbm = @as(u32, 1) << @as(u5, @intCast(c));
            const cbase = try self.allocBlock(allocator, 0);
            self.blocks[0].items[cbase] = top;
            top = try self.allocInternal(allocator, cbm, 0, cbase, batch.tx);
        }

        try self.rebuildPath(allocator, batch, path_nodes[0..path_len], path_slots[0..path_len], top);
    }
    fn deleteMut(self: *HamtSetPool, allocator: std.mem.Allocator, batch: *MapBatch, key: u64) !bool {
        if (batch.root == none_u32) return false;

        const key_id = self.key_to_id.get(key) orelse return false;
        const hash = mixHash(key_id);
        var path_nodes: [16]u32 = undefined;
        var path_slots: [16]u32 = undefined;
        var path_bits: [16]u32 = undefined;
        var path_len: usize = 0;
        var cur = batch.root;
        var depth: u32 = 0;

        while (!self.is_leaf.items[cur]) {
            const chunk = chunkAt(hash, depth);
            const bit = @as(u32, 1) << @as(u5, @intCast(chunk));
            const bm = self.bitmap.items[cur];

            if ((bm & bit) == 0) return false;

            const slot: u32 = @popCount(bm & (bit - 1));
            path_nodes[path_len] = cur;
            path_slots[path_len] = slot;
            path_bits[path_len] = bit;
            path_len += 1;
            const cls = self.child_class.items[cur];
            const base = self.child_base.items[cur];

            cur = self.blocks[cls].items[base + slot];
            depth += 1;
        }

        if (self.leaf_key_id.items[cur] != key_id) return false;

        batch.size -= 1;

        while (path_len > 0) {
            const idx = path_len - 1;
            const parent = path_nodes[idx];
            const slot = path_slots[idx];
            const bit = path_bits[idx];
            const old_bm = self.bitmap.items[parent];
            const old_cls = self.child_class.items[parent];
            const old_base = self.child_base.items[parent];
            const old_count: u32 = @popCount(old_bm);

            if (old_count == 1) {
                path_len -= 1;

                continue;
            }

            const new_bm = old_bm & ~bit;
            const new_count = old_count - 1;
            const new_cls = classForCount(new_count);

            if (self.owner_tx.items[parent] == batch.tx and self.rc.items[parent] == 1) {
                const dead = self.blocks[old_cls].items[old_base + slot];

                if (new_cls == old_cls) {
                    var j = slot;

                    while (j + 1 < old_count) : (j += 1) {
                        self.blocks[old_cls].items[old_base + j] = self.blocks[old_cls].items[old_base + j + 1];
                    }

                    self.blocks[old_cls].items[old_base + new_count] = none_u32;
                    self.bitmap.items[parent] = new_bm;
                } else {
                    const new_base = try self.allocBlock(allocator, new_cls);
                    var dst: usize = 0;

                    for (0..old_count) |j| {
                        if (j == slot) continue;

                        self.blocks[new_cls].items[new_base + dst] = self.blocks[old_cls].items[old_base + j];
                        dst += 1;
                    }

                    try self.freeBlock(allocator, old_cls, old_base);

                    self.bitmap.items[parent] = new_bm;
                    self.child_class.items[parent] = new_cls;
                    self.child_base.items[parent] = new_base;
                }

                try self.releaseNode(allocator, dead);

                return true;
            }

            const new_base = try self.allocBlock(allocator, new_cls);
            var dst: usize = 0;

            for (0..old_count) |j| {
                if (j == slot) continue;

                const ch = self.blocks[old_cls].items[old_base + j];

                self.blocks[new_cls].items[new_base + dst] = ch;
                self.rc.items[ch] += 1;
                dst += 1;
            }

            const new_node = try self.allocInternal(allocator, new_bm, new_cls, new_base, batch.tx);

            try self.rebuildPath(allocator, batch, path_nodes[0..idx], path_slots[0..idx], new_node);

            return true;
        }

        const old_root = batch.root;
        batch.root = none_u32;

        try self.releaseNode(allocator, old_root);

        return true;
    }
    fn add(self: *HamtSetPool, allocator: std.mem.Allocator, snap: MapSnap, key: u64) !MapSnap {
        var batch = self.beginBatch(snap);

        try self.addMut(allocator, &batch, key);

        return self.commitBatch(batch);
    }
    fn deleteKey(self: *HamtSetPool, allocator: std.mem.Allocator, snap: MapSnap, key: u64) !MapSnap {
        var batch = self.beginBatch(snap);
        _ = try self.deleteMut(allocator, &batch, key);

        return self.commitBatch(batch);
    }
};

pub fn rowPersistentSetHamt(allocator: std.mem.Allocator) !u64 {
    const base_count: u64 = 16384;
    const step_count: u64 = 500;
    const probe_count: u64 = 4000;
    var pool: HamtSetPool = .{};

    defer pool.deinit(allocator);

    var batch0 = pool.beginBatch(pool.empty_snap);

    for (0..base_count) |i| {
        const iu: u64 = @intCast(i);

        try pool.addMut(allocator, &batch0, mix(iu + 101));
    }

    const base_snap = pool.commitBatch(batch0);
    var snaps: std.ArrayList(MapSnap) = .empty;

    defer snaps.deinit(allocator);

    try snaps.ensureTotalCapacity(allocator, step_count);

    var acc = fold(fnv_init, base_snap.size);
    var cur = base_snap;

    for (0..step_count) |i| {
        const iu: u64 = @intCast(i);

        const next = if ((iu & 1) == 0)
            try pool.add(allocator, cur, mix(iu + base_count + 101))
        else
            try pool.deleteKey(allocator, cur, mix((iu / 2) + 101));

        acc = fold(acc, next.size);

        snaps.appendAssumeCapacity(next);

        cur = next;
    }

    for (0..probe_count) |q| {
        const qu: u64 = @intCast(q);
        const idx = mix(qu +% 0x517cc1b727220a95) % 17000;
        const key = mix(idx + 101);

        acc = fold(acc, if (pool.has(base_snap, key)) 1 else 0);
        acc = fold(acc, if (pool.has(cur, key)) 1 else 0);
    }

    for (snaps.items) |s| try pool.releaseSnap(allocator, s);
    try pool.releaseSnap(allocator, base_snap);

    return fold(acc, pool.live_nodes);
}

const VecSnap = struct {
    root: u32,
    tail: u32,
    len: u32,
    shift: u32,
    tx: u32,
};

const VecBatch = struct {
    root: u32,
    tail: u32,
    len: u32,
    shift: u32,
    tx: u32,
};

inline fn tailOffset(len: u32) u32 {
    if (len < 32) return 0;

    return ((len - 1) >> 5) << 5;
}

const VecTriePool = struct {
    branches: std.ArrayList(u32) = .empty,
    branch_owner: std.ArrayList(u32) = .empty,
    branch_rc: std.ArrayList(u32) = .empty,
    free_branches: std.ArrayList(u32) = .empty,
    live_branches: u64 = 0,
    leaves: std.ArrayList(u64) = .empty,
    leaf_owner: std.ArrayList(u32) = .empty,
    leaf_rc: std.ArrayList(u32) = .empty,
    free_leaves: std.ArrayList(u32) = .empty,
    live_leaves: u64 = 0,
    next_tx: u32 = 1,
    empty_snap: VecSnap = .{ .root = none_u32, .tail = none_u32, .len = 0, .shift = 5, .tx = 0 },
    fn deinit(self: *VecTriePool, allocator: std.mem.Allocator) void {
        self.branches.deinit(allocator);
        self.branch_owner.deinit(allocator);
        self.branch_rc.deinit(allocator);
        self.free_branches.deinit(allocator);
        self.leaves.deinit(allocator);
        self.leaf_owner.deinit(allocator);
        self.leaf_rc.deinit(allocator);
        self.free_leaves.deinit(allocator);
    }
    fn allocBranch(self: *VecTriePool, allocator: std.mem.Allocator, tx: u32) !u32 {
        self.live_branches += 1;

        if (self.free_branches.pop()) |id| {
            const base: usize = @as(usize, id) * 32;

            @memset(self.branches.items[base .. base + 32], none_u32);

            self.branch_owner.items[id] = tx;
            self.branch_rc.items[id] = 1;

            return id;
        }

        const id: u32 = @intCast(self.branch_rc.items.len);

        try self.branches.appendNTimes(allocator, none_u32, 32);
        try self.branch_owner.append(allocator, tx);
        try self.branch_rc.append(allocator, 1);

        return id;
    }
    fn cloneBranch(self: *VecTriePool, allocator: std.mem.Allocator, src: u32, level: u32, tx: u32) !u32 {
        const dst = try self.allocBranch(allocator, tx);
        const sbase: usize = @as(usize, src) * 32;
        const dbase: usize = @as(usize, dst) * 32;

        for (0..32) |i| {
            const ch = self.branches.items[sbase + i];

            self.branches.items[dbase + i] = ch;

            if (ch != none_u32) {
                if (level == 5) {
                    self.leaf_rc.items[ch] += 1;
                } else {
                    self.branch_rc.items[ch] += 1;
                }
            }
        }

        return dst;
    }
    fn allocLeaf(self: *VecTriePool, allocator: std.mem.Allocator, tx: u32) !u32 {
        self.live_leaves += 1;

        if (self.free_leaves.pop()) |id| {
            const base: usize = @as(usize, id) * 32;

            @memset(self.leaves.items[base .. base + 32], 0);

            self.leaf_owner.items[id] = tx;
            self.leaf_rc.items[id] = 1;

            return id;
        }

        const id: u32 = @intCast(self.leaf_rc.items.len);

        try self.leaves.appendNTimes(allocator, 0, 32);
        try self.leaf_owner.append(allocator, tx);
        try self.leaf_rc.append(allocator, 1);

        return id;
    }
    fn cloneLeaf(self: *VecTriePool, allocator: std.mem.Allocator, src: u32, tx: u32) !u32 {
        const dst = try self.allocLeaf(allocator, tx);
        const sbase: usize = @as(usize, src) * 32;
        const dbase: usize = @as(usize, dst) * 32;

        @memcpy(self.leaves.items[dbase .. dbase + 32], self.leaves.items[sbase .. sbase + 32]);

        return dst;
    }
    fn releaseLeaf(self: *VecTriePool, allocator: std.mem.Allocator, id: u32) !void {
        if (id == none_u32) return;

        const rc = self.leaf_rc.items[id];

        if (rc == 0) return;

        self.leaf_rc.items[id] = rc - 1;

        if (rc == 1) {
            try self.free_leaves.append(allocator, id);

            self.live_leaves -= 1;
        }
    }
    fn releaseBranch(self: *VecTriePool, allocator: std.mem.Allocator, root: u32, shift: u32) !void {
        if (root == none_u32) return;

        const Frame = struct { id: u32, level: u32 };
        var stack: std.ArrayList(Frame) = .empty;

        defer stack.deinit(allocator);

        try stack.append(allocator, .{ .id = root, .level = shift });

        while (stack.pop()) |f| {
            if (f.id == none_u32) continue;

            const rc = self.branch_rc.items[f.id];

            if (rc == 0) continue;

            self.branch_rc.items[f.id] = rc - 1;

            if (rc != 1) continue;

            const base: usize = @as(usize, f.id) * 32;

            for (0..32) |i| {
                const ch = self.branches.items[base + i];

                if (ch == none_u32) continue;

                self.branches.items[base + i] = none_u32;

                if (f.level == 5) {
                    try self.releaseLeaf(allocator, ch);
                } else {
                    try stack.append(allocator, .{ .id = ch, .level = f.level - 5 });
                }
            }

            try self.free_branches.append(allocator, f.id);

            self.live_branches -= 1;
        }
    }

    fn retainSnap(self: *VecTriePool, snap: VecSnap) void {
        if (snap.root != none_u32) self.branch_rc.items[snap.root] += 1;
        if (snap.tail != none_u32) self.leaf_rc.items[snap.tail] += 1;
    }
    fn releaseSnap(self: *VecTriePool, allocator: std.mem.Allocator, snap: VecSnap) !void {
        try self.releaseBranch(allocator, snap.root, snap.shift);
        try self.releaseLeaf(allocator, snap.tail);
    }

    fn beginBatch(self: *VecTriePool, snap: VecSnap) VecBatch {
        const tx = self.next_tx;

        self.next_tx += 1;

        self.retainSnap(snap);

        return .{ .root = snap.root, .tail = snap.tail, .len = snap.len, .shift = snap.shift, .tx = tx };
    }
    fn commitBatch(self: *VecTriePool, batch: VecBatch) VecSnap {
        self.next_tx += 1;

        return .{ .root = batch.root, .tail = batch.tail, .len = batch.len, .shift = batch.shift, .tx = batch.tx };
    }
    fn get(self: *const VecTriePool, snap: VecSnap, idx: u32) ?u64 {
        if (idx >= snap.len) return null;

        if (idx >= tailOffset(snap.len)) {
            return self.leaves.items[@as(usize, snap.tail) * 32 + (idx & 31)];
        }

        var cur = snap.root;
        var level = snap.shift;

        while (true) {
            const slot: usize = @intCast((idx >> @as(u5, @intCast(level))) & 31);
            const ch = self.branches.items[@as(usize, cur) * 32 + slot];

            if (level == 5) {
                return self.leaves.items[@as(usize, ch) * 32 + (idx & 31)];
            }

            cur = ch;
            level -= 5;
        }
    }
    fn newPath(self: *VecTriePool, allocator: std.mem.Allocator, level: u32, leaf: u32, tx: u32) !u32 {
        var cur = leaf;
        var lv: u32 = 5;

        while (lv <= level) : (lv += 5) {
            const br = try self.allocBranch(allocator, tx);

            self.branches.items[@as(usize, br) * 32] = cur;

            cur = br;
        }

        return cur;
    }
    fn ensureEditableBranch(self: *VecTriePool, allocator: std.mem.Allocator, id: u32, level: u32, tx: u32) !u32 {
        if (self.branch_owner.items[id] == tx and self.branch_rc.items[id] == 1) return id;

        const copy_id = try self.cloneBranch(allocator, id, level, tx);

        try self.releaseBranch(allocator, id, level);

        return copy_id;
    }
    fn pushTail(self: *VecTriePool, allocator: std.mem.Allocator, level: u32, parent0: u32, leaf_idx: u32, tail: u32, tx: u32) !u32 {
        const parent = try self.ensureEditableBranch(allocator, parent0, level, tx);
        const slot: usize = @intCast((leaf_idx >> @as(u5, @intCast(level))) & 31);
        const base: usize = @as(usize, parent) * 32;

        if (level == 5) {
            self.branches.items[base + slot] = tail;

            return parent;
        }

        const existing = self.branches.items[base + slot];

        if (existing != none_u32) {
            const next_child = try self.pushTail(allocator, level - 5, existing, leaf_idx, tail, tx);

            self.branches.items[base + slot] = next_child;
        } else {
            const next_child = try self.newPath(allocator, level - 5, tail, tx);

            self.branches.items[base + slot] = next_child;
        }

        return parent;
    }
    fn pushMut(self: *VecTriePool, allocator: std.mem.Allocator, batch: *VecBatch, value: u64) !void {
        if (batch.tail == none_u32) {
            const t = try self.allocLeaf(allocator, batch.tx);

            self.leaves.items[@as(usize, t) * 32] = value;

            batch.tail = t;
            batch.len = 1;

            return;
        }

        const tail_len = batch.len - tailOffset(batch.len);

        if (tail_len < 32) {
            if (self.leaf_owner.items[batch.tail] != batch.tx or self.leaf_rc.items[batch.tail] != 1) {
                const nt = try self.cloneLeaf(allocator, batch.tail, batch.tx);

                try self.releaseLeaf(allocator, batch.tail);

                batch.tail = nt;
            }

            self.leaves.items[@as(usize, batch.tail) * 32 + tail_len] = value;

            batch.len += 1;

            return;
        }

        const old_tail = batch.tail;
        const leaf_idx = batch.len - 32;

        if (batch.root == none_u32) {
            const r = try self.allocBranch(allocator, batch.tx);

            self.branches.items[@as(usize, r) * 32] = old_tail;

            batch.root = r;
            batch.shift = 5;
        } else if (leaf_idx >= (@as(u32, 1) << @as(u5, @intCast(batch.shift + 5)))) {
            const new_root = try self.allocBranch(allocator, batch.tx);

            self.branches.items[@as(usize, new_root) * 32] = batch.root;

            const tail_path = try self.newPath(allocator, batch.shift, old_tail, batch.tx);

            self.branches.items[@as(usize, new_root) * 32 + 1] = tail_path;

            batch.root = new_root;
            batch.shift += 5;
        } else {
            batch.root = try self.pushTail(allocator, batch.shift, batch.root, leaf_idx, old_tail, batch.tx);
        }

        const nt = try self.allocLeaf(allocator, batch.tx);

        self.leaves.items[@as(usize, nt) * 32] = value;

        batch.tail = nt;
        batch.len += 1;
    }
    fn setMut(self: *VecTriePool, allocator: std.mem.Allocator, batch: *VecBatch, idx: u32, value: u64) !bool {
        if (idx >= batch.len) return false;

        if (idx >= tailOffset(batch.len)) {
            if (self.leaf_owner.items[batch.tail] != batch.tx or self.leaf_rc.items[batch.tail] != 1) {
                const nt = try self.cloneLeaf(allocator, batch.tail, batch.tx);

                try self.releaseLeaf(allocator, batch.tail);

                batch.tail = nt;
            }

            self.leaves.items[@as(usize, batch.tail) * 32 + (idx & 31)] = value;

            return true;
        }

        batch.root = try self.ensureEditableBranch(allocator, batch.root, batch.shift, batch.tx);
        var cur = batch.root;
        var level = batch.shift;

        while (true) {
            const slot: usize = @intCast((idx >> @as(u5, @intCast(level))) & 31);
            const base: usize = @as(usize, cur) * 32;
            const ch = self.branches.items[base + slot];

            if (level == 5) {
                if (self.leaf_owner.items[ch] != batch.tx or self.leaf_rc.items[ch] != 1) {
                    const nl = try self.cloneLeaf(allocator, ch, batch.tx);

                    self.branches.items[base + slot] = nl;

                    try self.releaseLeaf(allocator, ch);

                    self.leaves.items[@as(usize, nl) * 32 + (idx & 31)] = value;
                } else {
                    self.leaves.items[@as(usize, ch) * 32 + (idx & 31)] = value;
                }

                return true;
            }

            const next_br = try self.ensureEditableBranch(allocator, ch, level - 5, batch.tx);

            self.branches.items[base + slot] = next_br;
            cur = next_br;
            level -= 5;
        }
    }
    fn getLeafAt(self: *const VecTriePool, root: u32, shift: u32, idx: u32) u32 {
        var cur = root;
        var level = shift;

        while (true) {
            const slot: usize = @intCast((idx >> @as(u5, @intCast(level))) & 31);
            const ch = self.branches.items[@as(usize, cur) * 32 + slot];

            if (level == 5) return ch;

            cur = ch;
            level -= 5;
        }
    }
    fn popTail(self: *VecTriePool, allocator: std.mem.Allocator, level: u32, parent0: u32, leaf_idx: u32, tx: u32) !u32 {
        const parent = try self.ensureEditableBranch(allocator, parent0, level, tx);
        const slot: usize = @intCast((leaf_idx >> @as(u5, @intCast(level))) & 31);
        const base: usize = @as(usize, parent) * 32;

        if (level == 5) {
            const old_leaf = self.branches.items[base + slot];

            self.branches.items[base + slot] = none_u32;

            try self.releaseLeaf(allocator, old_leaf);
        } else {
            const child = self.branches.items[base + slot];
            const next_child = try self.popTail(allocator, level - 5, child, leaf_idx, tx);

            self.branches.items[base + slot] = next_child;
        }

        if (slot == 0 and self.branches.items[base] == none_u32) {
            try self.releaseBranch(allocator, parent, level);

            return none_u32;
        }

        return parent;
    }
    fn popMut(self: *VecTriePool, allocator: std.mem.Allocator, batch: *VecBatch) !?u64 {
        if (batch.len == 0) return null;

        if (batch.len == 1) {
            const val = self.leaves.items[@as(usize, batch.tail) * 32];

            try self.releaseLeaf(allocator, batch.tail);

            batch.tail = none_u32;
            batch.root = none_u32;
            batch.len = 0;
            batch.shift = 5;

            return val;
        }

        const tail_len = batch.len - tailOffset(batch.len);
        const val = self.leaves.items[@as(usize, batch.tail) * 32 + (tail_len - 1)];

        if (tail_len > 1) {
            batch.len -= 1;

            return val;
        }

        try self.releaseLeaf(allocator, batch.tail);

        const new_tail_idx = batch.len - 2;
        const new_tail = self.getLeafAt(batch.root, batch.shift, new_tail_idx);
        self.leaf_rc.items[new_tail] += 1;
        var new_root = try self.popTail(allocator, batch.shift, batch.root, new_tail_idx, batch.tx);
        var new_shift = batch.shift;

        while (new_shift > 5 and new_root != none_u32 and self.branches.items[@as(usize, new_root) * 32 + 1] == none_u32) {
            const child = self.branches.items[@as(usize, new_root) * 32];

            self.branch_rc.items[child] += 1;

            try self.releaseBranch(allocator, new_root, new_shift);

            new_root = child;
            new_shift -= 5;
        }

        batch.root = new_root;
        batch.tail = new_tail;
        batch.shift = new_shift;
        batch.len -= 1;

        return val;
    }
    fn set(self: *VecTriePool, allocator: std.mem.Allocator, snap: VecSnap, idx: u32, value: u64) !VecSnap {
        var batch = self.beginBatch(snap);

        _ = try self.setMut(allocator, &batch, idx, value);

        return self.commitBatch(batch);
    }
    fn push(self: *VecTriePool, allocator: std.mem.Allocator, snap: VecSnap, value: u64) !VecSnap {
        var batch = self.beginBatch(snap);

        try self.pushMut(allocator, &batch, value);

        return self.commitBatch(batch);
    }
    fn pop(self: *VecTriePool, allocator: std.mem.Allocator, snap: VecSnap) !struct { snap: VecSnap, value: ?u64 } {
        var batch = self.beginBatch(snap);
        const v = try self.popMut(allocator, &batch);

        return .{ .snap = self.commitBatch(batch), .value = v };
    }
};

pub fn rowPersistentVecTrie(allocator: std.mem.Allocator) !u64 {
    const base_count: u64 = 32768;
    const set_count: u64 = 1000;
    const pp_count: u64 = 500;
    const read_count: u64 = 4000;
    var pool: VecTriePool = .{};

    defer pool.deinit(allocator);

    var batch0 = pool.beginBatch(pool.empty_snap);

    for (0..base_count) |i| {
        try pool.pushMut(allocator, &batch0, mix(@as(u64, @intCast(i)) + 202));
    }

    const base_snap = pool.commitBatch(batch0);
    var snaps: std.ArrayList(VecSnap) = .empty;

    defer snaps.deinit(allocator);

    try snaps.ensureTotalCapacity(allocator, set_count + pp_count);

    var acc = fold(fnv_init, base_snap.len);
    var cur = base_snap;

    for (0..set_count) |i| {
        const iu: u64 = @intCast(i);
        const idx: u32 = @truncate(mix(iu +% 0x9e3779b97f4a7c15) % base_count);
        const next = try pool.set(allocator, cur, idx, mix(iu + 50000));

        acc = fold(acc, next.len);

        snaps.appendAssumeCapacity(next);

        cur = next;
    }

    for (0..pp_count) |i| {
        const iu: u64 = @intCast(i);

        if ((iu & 1) == 0) {
            const next = try pool.push(allocator, cur, mix(iu + 60000));

            acc = fold(acc, next.len);

            snaps.appendAssumeCapacity(next);

            cur = next;
        } else {
            const res = try pool.pop(allocator, cur);

            acc = fold(acc, res.snap.len);
            acc = fold(acc, res.value orelse 0);

            snaps.appendAssumeCapacity(res.snap);

            cur = res.snap;
        }
    }

    for (0..read_count) |q| {
        const qu: u64 = @intCast(q);
        const idx: u32 = @truncate(mix(qu +% 0x2545f4914f6cdd1d) % base_count);
        acc = fold(acc, pool.get(base_snap, idx) orelse 0);
        acc = fold(acc, pool.get(cur, idx) orelse 0);
    }

    for (snaps.items) |s| try pool.releaseSnap(allocator, s);
    try pool.releaseSnap(allocator, base_snap);

    acc = fold(acc, pool.live_branches);

    return fold(acc, pool.live_leaves);
}

const StackSnap = struct {
    head: u32,
    len: u32,
};

const StackPool = struct {
    values: std.ArrayList(u64) = .empty,
    nexts: std.ArrayList(u32) = .empty,
    rc: std.ArrayList(u32) = .empty,
    free_nodes: std.ArrayList(u32) = .empty,
    live_nodes: u64 = 0,
    empty_snap: StackSnap = .{ .head = none_u32, .len = 0 },
    fn deinit(self: *StackPool, allocator: std.mem.Allocator) void {
        self.values.deinit(allocator);
        self.nexts.deinit(allocator);
        self.rc.deinit(allocator);
        self.free_nodes.deinit(allocator);
    }
    fn releaseSnap(self: *StackPool, allocator: std.mem.Allocator, snap: StackSnap) !void {
        var cur = snap.head;

        while (cur != none_u32) {
            const rc = self.rc.items[cur];

            if (rc == 0) break;

            self.rc.items[cur] = rc - 1;

            if (rc != 1) break;

            const nxt = self.nexts.items[cur];

            self.values.items[cur] = 0;
            self.nexts.items[cur] = none_u32;

            try self.free_nodes.append(allocator, cur);

            self.live_nodes -= 1;
            cur = nxt;
        }
    }
    fn push(self: *StackPool, allocator: std.mem.Allocator, snap: StackSnap, value: u64) !StackSnap {
        if (snap.head != none_u32) self.rc.items[snap.head] += 1;

        self.live_nodes += 1;

        const id: u32 = if (self.free_nodes.pop()) |recycled| blk: {
            self.values.items[recycled] = value;
            self.nexts.items[recycled] = snap.head;
            self.rc.items[recycled] = 1;

            break :blk recycled;
        } else blk: {
            const idx: u32 = @intCast(self.rc.items.len);

            try self.values.append(allocator, value);
            try self.nexts.append(allocator, snap.head);
            try self.rc.append(allocator, 1);

            break :blk idx;
        };

        return .{ .head = id, .len = snap.len + 1 };
    }
    fn pop(self: *StackPool, snap: StackSnap) struct { snap: StackSnap, value: ?u64 } {
        if (snap.head == none_u32) return .{ .snap = self.empty_snap, .value = null };

        const val = self.values.items[snap.head];
        const nxt = self.nexts.items[snap.head];

        if (nxt != none_u32) self.rc.items[nxt] += 1;

        return .{ .snap = .{ .head = nxt, .len = snap.len - 1 }, .value = val };
    }
};

pub fn rowPersistentStackShare(allocator: std.mem.Allocator) !u64 {
    const base_depth: u64 = 4096;
    const fork_count: u64 = 512;
    const push_count: u64 = 32;
    const pop_count: u64 = 16;
    var pool: StackPool = .{};

    defer pool.deinit(allocator);

    var base = pool.empty_snap;

    for (0..base_depth) |i| {
        const prev = base;

        base = try pool.push(allocator, prev, mix(@as(u64, @intCast(i)) + 303));

        try pool.releaseSnap(allocator, prev);
    }

    var acc = fold(fnv_init, base.len);

    for (0..fork_count) |f| {
        const fu: u64 = @intCast(f);
        var cur = base;

        for (0..push_count) |p| {
            const pu: u64 = @intCast(p);
            const prev = cur;

            cur = try pool.push(allocator, prev, mix((fu *% 64) + pu + 10000));

            if (p != 0) try pool.releaseSnap(allocator, prev);
        }

        for (0..pop_count) |_| {
            const prev = cur;
            const res = pool.pop(prev);

            try pool.releaseSnap(allocator, prev);

            acc = fold(acc, res.value orelse 0);
            cur = res.snap;
        }

        acc = fold(acc, cur.len);

        try pool.releaseSnap(allocator, cur);
    }

    try pool.releaseSnap(allocator, base);

    return fold(acc, pool.live_nodes);
}

const HistoryVecSnap = struct {
    past: []VecSnap,
    head: u32 = 0,
    count: u32 = 0,
    max_history: u32,
    present: VecSnap,
    future: std.ArrayList(VecSnap) = .empty,
    fn init(allocator: std.mem.Allocator, initial: VecSnap, max_history: u32) !HistoryVecSnap {
        return .{
            .past = try allocator.alloc(VecSnap, max_history),
            .max_history = max_history,
            .present = initial,
        };
    }
    fn deinit(self: *HistoryVecSnap, allocator: std.mem.Allocator) void {
        allocator.free(self.past);
        self.future.deinit(allocator);
    }

    fn commit(self: *HistoryVecSnap, allocator: std.mem.Allocator, next: VecSnap, evicted: *std.ArrayList(VecSnap)) !void {
        evicted.clearRetainingCapacity();

        for (self.future.items) |fs| try evicted.append(allocator, fs);

        self.future.clearRetainingCapacity();

        if (self.count < self.max_history) {
            const idx = (self.head + self.count) % self.max_history;

            self.past[idx] = self.present;
            self.count += 1;
        } else {
            try evicted.append(allocator, self.past[self.head]);

            self.past[self.head] = self.present;
            self.head = (self.head + 1) % self.max_history;
        }

        self.present = next;
    }

    fn undo(self: *HistoryVecSnap, allocator: std.mem.Allocator) !bool {
        if (self.count == 0) return false;
        try self.future.append(allocator, self.present);

        self.count -= 1;
        const idx = (self.head + self.count) % self.max_history;

        self.present = self.past[idx];

        return true;
    }

    fn redo(self: *HistoryVecSnap) bool {
        const fs = self.future.pop() orelse return false;
        const idx = (self.head + self.count) % self.max_history;

        self.past[idx] = self.present;
        self.count += 1;
        self.present = fs;

        return true;
    }
    fn timelineLength(self: *const HistoryVecSnap) u32 {
        return self.count + @as(u32, @intCast(self.future.items.len)) + 1;
    }
    fn jumpTo(self: *HistoryVecSnap, allocator: std.mem.Allocator, target: u32) !bool {
        if (target >= self.timelineLength()) return false;

        while (self.count > target) {
            _ = try self.undo(allocator);
        }

        while (self.count < target) {
            _ = self.redo();
        }

        return true;
    }
    fn clearHistory(self: *HistoryVecSnap, allocator: std.mem.Allocator, dropped: *std.ArrayList(VecSnap)) !void {
        dropped.clearRetainingCapacity();

        for (0..self.count) |i| {
            const idx = (self.head + @as(u32, @intCast(i))) % self.max_history;

            try dropped.append(allocator, self.past[idx]);
        }

        for (self.future.items) |fs| try dropped.append(allocator, fs);

        self.head = 0;
        self.count = 0;

        self.future.clearRetainingCapacity();
    }
};

pub fn rowHistoryTimeTravel(allocator: std.mem.Allocator) !u64 {
    const base_len: u64 = 128;
    const step_count: u64 = 2000;
    var pool: VecTriePool = .{};

    defer pool.deinit(allocator);

    var batch0 = pool.beginBatch(pool.empty_snap);

    for (0..base_len) |i| {
        try pool.pushMut(allocator, &batch0, mix(@as(u64, @intCast(i)) + 404));
    }

    const base_snap = pool.commitBatch(batch0);
    var hist = try HistoryVecSnap.init(allocator, base_snap, 64);

    defer hist.deinit(allocator);

    var evicted: std.ArrayList(VecSnap) = .empty;

    defer evicted.deinit(allocator);

    var acc = fnv_init;

    for (0..step_count) |step_i| {
        const step: u64 = @intCast(step_i);
        const phase = step & 63;

        if (phase == 16) {
            const did_u = try hist.undo(allocator);

            acc = fold(acc, if (did_u) 1 else 0);
        } else if (phase == 17) {
            const did_r = hist.redo();

            acc = fold(acc, if (did_r) 1 else 0);
        } else if (phase == 48) {
            const tl = hist.timelineLength();

            if (tl != 0) {
                const target: u32 = @truncate(mix(step) % tl);
                const did_j = try hist.jumpTo(allocator, target);

                acc = fold(acc, if (did_j) 1 else 0);
            }
        } else {
            const cur_present = hist.present;
            const cur_len: u64 = cur_present.len;
            var b = pool.beginBatch(cur_present);
            const idx0: u32 = @truncate(mix((step * 4) + 1) % cur_len);
            const idx1: u32 = @truncate(mix((step * 4) + 2) % cur_len);
            const idx2: u32 = @truncate(mix((step * 4) + 3) % cur_len);
            const ok0 = try pool.setMut(allocator, &b, idx0, mix((step * 4) + 1001));
            const ok1 = try pool.setMut(allocator, &b, idx1, mix((step * 4) + 1002));
            const ok2 = try pool.setMut(allocator, &b, idx2, mix((step * 4) + 1003));

            try pool.pushMut(allocator, &b, mix((step * 4) + 1004));

            const next_snap = pool.commitBatch(b);

            try hist.commit(allocator, next_snap, &evicted);
            for (evicted.items) |es| try pool.releaseSnap(allocator, es);

            const ok_bits: u64 = (@as(u64, if (ok0) 1 else 0)) + (@as(u64, if (ok1) 1 else 0) << 1) + (@as(u64, if (ok2) 1 else 0) << 2);
            acc = fold(acc, ok_bits);
        }

        const now_present = hist.present;
        const probe_idx: u32 = @truncate(mix(step +% 0x9e3779b97f4a7c15) % now_present.len);
        const sample = pool.get(now_present, probe_idx);

        acc = fold(acc, now_present.len);
        acc = fold(acc, sample orelse 0);
    }

    try hist.clearHistory(allocator, &evicted);
    for (evicted.items) |es| try pool.releaseSnap(allocator, es);
    try pool.releaseSnap(allocator, hist.present);

    acc = fold(acc, pool.live_branches);

    return fold(acc, pool.live_leaves);
}
