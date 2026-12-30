use std::collections::HashMap;

const FNV_INIT: u64 = 0xcbf29ce484222325;
const FNV_PRIME: u64 = 0x100000001b3;
const NONE_U32: u32 = u32::MAX;

#[inline(always)]
fn mix(x0: u64) -> u64 {
    let mut x = x0;
    x = (x ^ (x >> 30)).wrapping_mul(0xbf58476d1ce4e5b9);
    x = (x ^ (x >> 27)).wrapping_mul(0x94d049bb133111eb);
    x ^ (x >> 31)
}

#[inline(always)]
fn fold(acc: u64, x: u64) -> u64 {
    (acc ^ x).wrapping_mul(FNV_PRIME)
}

#[inline(always)]
fn mix_hash(key_id: u32) -> u64 {
    mix(key_id as u64)
}

#[inline(always)]
fn scale_float(v: f64, fallback: u64) -> u64 {
    if v.is_finite() && v < 1_000_000_000_000.0 {
        let s = (v * 10000.0).round();
        if s <= 0.0 {
            0
        } else {
            s as u64
        }
    } else {
        fallback
    }
}

fn fold_u32_slice(mut acc: u64, xs: &[u32]) -> u64 {
    acc = fold(acc, xs.len() as u64);
    for &v in xs {
        acc = fold(acc, v as u64);
    }
    acc
}

struct CsrGraph {
    node_count: u32,
    offsets: Vec<u32>,
    targets: Vec<u32>,
    weights: Vec<f64>,
}

fn csr_from_edges(node_count: u32, froms: &[u32], tos: &[u32], weights: &[f64]) -> CsrGraph {
    let n = node_count as usize;
    let mut counts = vec![0u32; n];
    for (&u, &v) in froms.iter().zip(tos.iter()) {
        if u < node_count && v < node_count {
            counts[u as usize] += 1;
        }
    }
    let mut offsets = vec![0u32; n + 1];
    let mut acc = 0u32;
    for i in 0..n {
        let c = counts[i];
        counts[i] = acc;
        offsets[i] = acc;
        acc += c;
    }
    offsets[n] = acc;
    let mut targets = vec![0u32; acc as usize];
    let mut out_weights = vec![0.0f64; acc as usize];
    for ((&u, &v), &w) in froms.iter().zip(tos.iter()).zip(weights.iter()) {
        if u < node_count && v < node_count {
            let pos = counts[u as usize] as usize;
            targets[pos] = v;
            out_weights[pos] = w;
            counts[u as usize] = (pos + 1) as u32;
        }
    }
    CsrGraph {
        node_count,
        offsets,
        targets,
        weights: out_weights,
    }
}

fn graph_bfs(csr: &CsrGraph, start: u32) -> Vec<u32> {
    let n = csr.node_count as usize;
    let mut visited = vec![false; n];
    let mut queue = Vec::with_capacity(n);
    queue.push(start);
    visited[start as usize] = true;
    let mut head = 0usize;
    let mut edge = csr.offsets[start as usize];
    let mut edge_end = csr.offsets[start as usize + 1];
    while edge < edge_end || head + 1 < queue.len() {
        if edge < edge_end {
            let v = csr.targets[edge as usize];
            edge += 1;
            if !visited[v as usize] {
                visited[v as usize] = true;
                queue.push(v);
            }
        } else {
            head += 1;
            let u = queue[head] as usize;
            edge = csr.offsets[u];
            edge_end = csr.offsets[u + 1];
        }
    }
    queue
}

fn graph_dfs(csr: &CsrGraph, start: u32) -> Vec<u32> {
    let n = csr.node_count as usize;
    let mut visited = vec![false; n];
    let mut order = Vec::with_capacity(n);
    let mut node_stack = Vec::with_capacity(n);
    let mut edge_stack = Vec::with_capacity(n);
    visited[start as usize] = true;
    order.push(start);
    node_stack.push(start);
    edge_stack.push(csr.offsets[start as usize]);
    while let Some(&u) = node_stack.last() {
        let top = node_stack.len() - 1;
        let e = edge_stack[top];
        let edge_end = csr.offsets[u as usize + 1];
        if e < edge_end {
            edge_stack[top] = e + 1;
            let v = csr.targets[e as usize];
            if !visited[v as usize] {
                visited[v as usize] = true;
                order.push(v);
                node_stack.push(v);
                edge_stack.push(csr.offsets[v as usize]);
            }
        } else {
            node_stack.pop();
            edge_stack.pop();
        }
    }
    order
}

fn dsu_find(parent: &mut [u32], mut x: u32) -> u32 {
    while parent[x as usize] != x {
        parent[x as usize] = parent[parent[x as usize] as usize];
        x = parent[x as usize];
    }
    x
}

fn graph_weak_components(csr: &CsrGraph) -> (u32, Vec<u32>) {
    let n = csr.node_count as usize;
    let mut parent: Vec<u32> = (0..csr.node_count).collect();
    let mut rank = vec![0u8; n];
    for u in 0..n {
        for e in csr.offsets[u]..csr.offsets[u + 1] {
            let v = csr.targets[e as usize];
            let ru = dsu_find(&mut parent, u as u32);
            let rv = dsu_find(&mut parent, v);
            if ru != rv {
                if rank[ru as usize] < rank[rv as usize] {
                    parent[ru as usize] = rv;
                } else if rank[ru as usize] > rank[rv as usize] {
                    parent[rv as usize] = ru;
                } else {
                    parent[rv as usize] = ru;
                    rank[ru as usize] += 1;
                }
            }
        }
    }
    let mut root_to_comp = vec![NONE_U32; n];
    let mut comp_of = vec![NONE_U32; n];
    let mut next_comp = 0u32;
    for i in 0..n {
        let r = dsu_find(&mut parent, i as u32) as usize;
        if root_to_comp[r] == NONE_U32 {
            root_to_comp[r] = next_comp;
            next_comp += 1;
        }
        comp_of[i] = root_to_comp[r];
    }
    (next_comp, comp_of)
}

fn graph_tarjan_scc(csr: &CsrGraph) -> (u32, Vec<u32>) {
    let n = csr.node_count as usize;
    let mut disc = vec![NONE_U32; n];
    let mut low = vec![0u32; n];
    let mut on_stack = vec![false; n];
    let mut comp_of = vec![NONE_U32; n];
    let mut scc_stack = Vec::with_capacity(n);
    let mut frame_nodes = Vec::with_capacity(n);
    let mut frame_edges = Vec::with_capacity(n);
    let mut timer = 0u32;
    let mut comp_count = 0u32;
    let mut start = 0usize;

    while !frame_nodes.is_empty() || start < n {
        if frame_nodes.is_empty() {
            let node = start as u32;
            start += 1;
            if disc[node as usize] == NONE_U32 {
                disc[node as usize] = timer;
                low[node as usize] = timer;
                timer += 1;
                on_stack[node as usize] = true;
                scc_stack.push(node);
                frame_nodes.push(node);
                frame_edges.push(csr.offsets[node as usize]);
            }
        } else {
            let top = frame_nodes.len() - 1;
            let u = frame_nodes[top];
            let e = frame_edges[top];
            let edge_end = csr.offsets[u as usize + 1];
            if e < edge_end {
                frame_edges[top] = e + 1;
                let v = csr.targets[e as usize];
                if disc[v as usize] == NONE_U32 {
                    disc[v as usize] = timer;
                    low[v as usize] = timer;
                    timer += 1;
                    on_stack[v as usize] = true;
                    scc_stack.push(v);
                    frame_nodes.push(v);
                    frame_edges.push(csr.offsets[v as usize]);
                } else if on_stack[v as usize] && disc[v as usize] < low[u as usize] {
                    low[u as usize] = disc[v as usize];
                }
            } else {
                frame_nodes.pop();
                frame_edges.pop();
                if low[u as usize] == disc[u as usize] {
                    while let Some(popped) = scc_stack.pop() {
                        on_stack[popped as usize] = false;
                        comp_of[popped as usize] = comp_count;
                        if popped == u {
                            break;
                        }
                    }
                    comp_count += 1;
                }
                if let Some(&parent) = frame_nodes.last() {
                    if low[u as usize] < low[parent as usize] {
                        low[parent as usize] = low[u as usize];
                    }
                }
            }
        }
    }
    (comp_count, comp_of)
}

fn graph_k_core(csr: &CsrGraph) -> Vec<u32> {
    let n = csr.node_count as usize;
    let mut counts = vec![0u32; n];
    for u in 0..n {
        for e in csr.offsets[u]..csr.offsets[u + 1] {
            let v = csr.targets[e as usize] as usize;
            if v != u {
                counts[u] += 1;
                counts[v] += 1;
            }
        }
    }
    let mut raw_off = vec![0u32; n + 1];
    let mut acc = 0u32;
    for i in 0..n {
        let c = counts[i];
        counts[i] = acc;
        raw_off[i] = acc;
        acc += c;
    }
    raw_off[n] = acc;
    let mut raw_tgt = vec![0u32; acc as usize];
    for u in 0..n {
        for e in csr.offsets[u]..csr.offsets[u + 1] {
            let v = csr.targets[e as usize] as usize;
            if v != u {
                let pos = counts[u] as usize;
                let rpos = counts[v] as usize;
                raw_tgt[pos] = v as u32;
                counts[u] = (pos + 1) as u32;
                raw_tgt[rpos] = u as u32;
                counts[v] = (rpos + 1) as u32;
            }
        }
    }
    let mut seen = vec![0u32; n];
    let mut offsets = vec![0u32; n + 1];
    let mut targets = Vec::with_capacity(acc as usize);
    let mut stamp = 1u32;
    for u in 0..n {
        for e in raw_off[u]..raw_off[u + 1] {
            let v = raw_tgt[e as usize];
            if seen[v as usize] != stamp {
                seen[v as usize] = stamp;
                targets.push(v);
            }
        }
        stamp += 1;
        offsets[u + 1] = targets.len() as u32;
    }
    let mut deg = vec![0u32; n];
    let mut max_deg = 0u32;
    for u in 0..n {
        let d = offsets[u + 1] - offsets[u];
        deg[u] = d;
        if d > max_deg {
            max_deg = d;
        }
    }
    let bin_len = max_deg as usize + 1;
    let mut bin = vec![0u32; bin_len];
    for u in 0..n {
        bin[deg[u] as usize] += 1;
    }
    acc = 0;
    for d in 0..bin_len {
        let num = bin[d];
        bin[d] = acc;
        acc += num;
    }
    let mut pos = vec![0u32; n];
    let mut vert = vec![0u32; n];
    for u in 0..n {
        let d = deg[u] as usize;
        let p = bin[d];
        pos[u] = p;
        vert[p as usize] = u as u32;
        bin[d] = p + 1;
    }
    for d in (1..=max_deg as usize).rev() {
        bin[d] = bin[d - 1];
    }
    bin[0] = 0;
    for i in 0..n {
        let v = vert[i] as usize;
        for e in offsets[v]..offsets[v + 1] {
            let w = targets[e as usize] as usize;
            if deg[w] > deg[v] {
                let du = deg[w] as usize;
                let pw = pos[w] as usize;
                let pu = bin[du] as usize;
                let u = vert[pu] as usize;
                if w != u {
                    pos[w] = pu as u32;
                    vert[pw] = u as u32;
                    pos[u] = pw as u32;
                    vert[pu] = w as u32;
                }
                bin[du] += 1;
                deg[w] -= 1;
            }
        }
    }
    deg
}

#[derive(Clone, Copy)]
struct HeapEntry {
    priority: f64,
    slot: u32,
}

#[inline(always)]
fn heap_less(a: HeapEntry, b: HeapEntry) -> bool {
    if a.priority != b.priority {
        a.priority < b.priority
    } else {
        a.slot < b.slot
    }
}

struct MinHeapU32 {
    entries: Vec<HeapEntry>,
    pos_by_slot: Vec<u32>,
    values: Vec<u32>,
    free: Vec<u32>,
}

impl MinHeapU32 {
    fn new() -> Self {
        Self {
            entries: Vec::new(),
            pos_by_slot: Vec::new(),
            values: Vec::new(),
            free: Vec::new(),
        }
    }
    fn sift_up(&mut self, mut pos: usize) {
        let item = self.entries[pos];
        while pos > 0 {
            let parent = (pos - 1) >> 2;
            let p_item = self.entries[parent];
            if !heap_less(item, p_item) {
                break;
            }
            self.entries[pos] = p_item;
            self.pos_by_slot[p_item.slot as usize] = pos as u32;
            pos = parent;
        }
        self.entries[pos] = item;
        self.pos_by_slot[item.slot as usize] = pos as u32;
    }
    fn sift_down(&mut self, mut pos: usize) {
        let len = self.entries.len();
        let item = self.entries[pos];
        loop {
            let base = (pos << 2) + 1;
            if base >= len {
                break;
            }
            let mut best = base;
            let mut best_item = self.entries[base];
            let end = (base + 4).min(len);
            for c in (base + 1)..end {
                let cand = self.entries[c];
                if heap_less(cand, best_item) {
                    best = c;
                    best_item = cand;
                }
            }
            if !heap_less(best_item, item) {
                break;
            }
            self.entries[pos] = best_item;
            self.pos_by_slot[best_item.slot as usize] = pos as u32;
            pos = best;
        }
        self.entries[pos] = item;
        self.pos_by_slot[item.slot as usize] = pos as u32;
    }
    fn push(&mut self, priority: f64, value: u32) -> u32 {
        let slot = if let Some(reused) = self.free.pop() {
            self.values[reused as usize] = value;
            reused
        } else {
            let idx = self.values.len() as u32;
            self.values.push(value);
            self.pos_by_slot.push(NONE_U32);
            idx
        };
        let pos = self.entries.len();
        self.entries.push(HeapEntry { priority, slot });
        self.pos_by_slot[slot as usize] = pos as u32;
        self.sift_up(pos);
        slot
    }
    fn pop(&mut self) -> Option<(f64, u32)> {
        if self.entries.is_empty() {
            return None;
        }
        let root = self.entries[0];
        let val = self.values[root.slot as usize];
        self.pos_by_slot[root.slot as usize] = NONE_U32;
        self.free.push(root.slot);
        let last = self.entries.pop().unwrap();
        if !self.entries.is_empty() {
            self.entries[0] = last;
            self.pos_by_slot[last.slot as usize] = 0;
            self.sift_down(0);
        }
        Some((root.priority, val))
    }
    fn update_priority(&mut self, slot: u32, new_priority: f64) -> bool {
        if (slot as usize) >= self.pos_by_slot.len() {
            return false;
        }
        let pos = self.pos_by_slot[slot as usize];
        if pos == NONE_U32 {
            return false;
        }
        let old_priority = self.entries[pos as usize].priority;
        self.entries[pos as usize].priority = new_priority;
        if new_priority < old_priority {
            self.sift_up(pos as usize);
        } else if new_priority > old_priority {
            self.sift_down(pos as usize);
        }
        true
    }
}

fn graph_dijkstra(csr: &CsrGraph, start: u32) -> (Vec<f64>, Vec<u32>) {
    let n = csr.node_count as usize;
    let mut dist = vec![1e300f64; n];
    let mut prev = vec![NONE_U32; n];
    let mut heap_slot = vec![NONE_U32; n];
    let mut pq = MinHeapU32::new();
    dist[start as usize] = 0.0;
    heap_slot[start as usize] = pq.push(0.0, start);
    while let Some((popped_dist, u)) = pq.pop() {
        let ui = u as usize;
        heap_slot[ui] = NONE_U32;
        if popped_dist > dist[ui] {
            continue;
        }
        let base_dist = dist[ui];
        for e in csr.offsets[ui]..csr.offsets[ui + 1] {
            let v = csr.targets[e as usize];
            let w = csr.weights[e as usize];
            if w >= 0.0 {
                let cand = base_dist + w;
                let vi = v as usize;
                if cand < dist[vi] {
                    dist[vi] = cand;
                    prev[vi] = u;
                    let slot = heap_slot[vi];
                    if slot == NONE_U32 {
                        heap_slot[vi] = pq.push(cand, v);
                    } else if !pq.update_priority(slot, cand) {
                        heap_slot[vi] = pq.push(cand, v);
                    }
                }
            }
        }
    }
    (dist, prev)
}

fn graph_page_rank(csr: &CsrGraph, damping: f64, iters: u32) -> Vec<f64> {
    let n = csr.node_count as usize;
    let n_f = n as f64;
    let base = (1.0 - damping) / n_f;
    let mut rank = vec![1.0 / n_f; n];
    let mut incoming = vec![0.0f64; n];
    for _ in 0..iters {
        let mut dangling_sum = 0.0;
        for u in 0..n {
            let e0 = csr.offsets[u];
            let e1 = csr.offsets[u + 1];
            if e0 == e1 {
                dangling_sum += rank[u];
            } else {
                let share = rank[u] / ((e1 - e0) as f64);
                for e in e0..e1 {
                    incoming[csr.targets[e as usize] as usize] += share;
                }
            }
        }
        let offset = base + damping * (dangling_sum / n_f);
        for i in 0..n {
            rank[i] = offset + damping * incoming[i];
            incoming[i] = 0.0;
        }
    }
    rank
}

pub fn row_graph_csr_algos() -> u64 {
    let n = 1024u32;
    let m = 5120usize;
    let mut froms = Vec::with_capacity(m);
    let mut tos = Vec::with_capacity(m);
    let mut weights = Vec::with_capacity(m);
    for i in 0..m {
        let iu = i as u64;
        froms.push((mix(iu) % (n as u64)) as u32);
        tos.push((mix(iu.wrapping_add(0x9e3779b97f4a7c15)) % (n as u64)) as u32);
        weights.push(((mix(iu.wrapping_add(0x517cc1b727220a95)) & 255) + 1) as f64);
    }
    let csr = csr_from_edges(n, &froms, &tos, &weights);
    let bfs_order = graph_bfs(&csr, 0);
    let dfs_order = graph_dfs(&csr, 0);
    let (wcc_cnt, wcc_comp) = graph_weak_components(&csr);
    let (scc_cnt, scc_comp) = graph_tarjan_scc(&csr);
    let core = graph_k_core(&csr);
    let (dist, prev) = graph_dijkstra(&csr, 0);
    let ranks = graph_page_rank(&csr, 0.85, 8);

    let mut acc = FNV_INIT;
    acc = fold_u32_slice(acc, &bfs_order);
    acc = fold_u32_slice(acc, &dfs_order);
    acc = fold_u32_slice(fold(acc, wcc_cnt as u64), &wcc_comp);
    acc = fold_u32_slice(fold(acc, scc_cnt as u64), &scc_comp);
    acc = fold_u32_slice(acc, &core);

    acc = fold(acc, dist.len() as u64);
    for (&d, &p) in dist.iter().zip(prev.iter()) {
        acc = fold(acc, scale_float(d, u64::MAX));
        acc = fold(acc, p as u64);
    }
    acc = fold(acc, ranks.len() as u64);
    for &r in &ranks {
        acc = fold(acc, scale_float(r, 0));
    }
    acc
}

#[inline(always)]
fn chunk_at(hash: u64, depth: u32) -> u32 {
    ((hash >> (depth * 5)) & 31) as u32
}

#[inline(always)]
fn class_for_count(count: u32) -> usize {
    if count <= 2 {
        0
    } else if count <= 4 {
        1
    } else if count <= 8 {
        2
    } else if count <= 16 {
        3
    } else {
        4
    }
}

#[derive(Clone, Copy)]
struct MapSnap {
    root: u32,
    size: u64,
    tx: u32,
}

#[derive(Clone, Copy)]
struct MapBatch {
    root: u32,
    size: u64,
    tx: u32,
}

struct HamtPool {
    key_to_id: HashMap<u64, u32>,
    next_key_id: u32,
    values: Vec<u64>,
    free_vals: Vec<u32>,
    blocks: [Vec<u32>; 5],
    free_blocks: [Vec<u32>; 5],
    bitmap: Vec<u32>,
    child_class: Vec<u8>,
    child_base: Vec<u32>,
    owner_tx: Vec<u32>,
    rc: Vec<u32>,
    is_leaf: Vec<bool>,
    leaf_key_id: Vec<u32>,
    leaf_val_slot: Vec<u32>,
    free_nodes: Vec<u32>,
    live_nodes: u64,
    next_tx: u32,
    empty_snap: MapSnap,
}

impl HamtPool {
    fn new() -> Self {
        Self {
            key_to_id: HashMap::new(),
            next_key_id: 0,
            values: Vec::new(),
            free_vals: Vec::new(),
            blocks: [Vec::new(), Vec::new(), Vec::new(), Vec::new(), Vec::new()],
            free_blocks: [Vec::new(), Vec::new(), Vec::new(), Vec::new(), Vec::new()],
            bitmap: Vec::new(),
            child_class: Vec::new(),
            child_base: Vec::new(),
            owner_tx: Vec::new(),
            rc: Vec::new(),
            is_leaf: Vec::new(),
            leaf_key_id: Vec::new(),
            leaf_val_slot: Vec::new(),
            free_nodes: Vec::new(),
            live_nodes: 0,
            next_tx: 1,
            empty_snap: MapSnap {
                root: NONE_U32,
                size: 0,
                tx: 0,
            },
        }
    }
    fn alloc_block(&mut self, cls: usize) -> u32 {
        if let Some(recycled) = self.free_blocks[cls].pop() {
            return recycled;
        }
        let cap = 2usize << cls;
        let base = self.blocks[cls].len() as u32;
        self.blocks[cls].resize(base as usize + cap, NONE_U32);
        base
    }
    fn free_block(&mut self, cls: usize, base: u32) {
        self.free_blocks[cls].push(base);
    }
    fn alloc_internal(&mut self, bm: u32, cls: u8, base: u32, tx: u32) -> u32 {
        self.live_nodes += 1;
        if let Some(id) = self.free_nodes.pop() {
            let ui = id as usize;
            self.bitmap[ui] = bm;
            self.child_class[ui] = cls;
            self.child_base[ui] = base;
            self.owner_tx[ui] = tx;
            self.rc[ui] = 1;
            self.is_leaf[ui] = false;
            self.leaf_key_id[ui] = NONE_U32;
            self.leaf_val_slot[ui] = NONE_U32;
            return id;
        }
        let id = self.rc.len() as u32;
        self.bitmap.push(bm);
        self.child_class.push(cls);
        self.child_base.push(base);
        self.owner_tx.push(tx);
        self.rc.push(1);
        self.is_leaf.push(false);
        self.leaf_key_id.push(NONE_U32);
        self.leaf_val_slot.push(NONE_U32);
        id
    }
    fn alloc_leaf(&mut self, key_id: u32, value: u64, tx: u32) -> u32 {
        let vslot = if let Some(recycled) = self.free_vals.pop() {
            self.values[recycled as usize] = value;
            recycled
        } else {
            let idx = self.values.len() as u32;
            self.values.push(value);
            idx
        };
        self.live_nodes += 1;
        if let Some(id) = self.free_nodes.pop() {
            let ui = id as usize;
            self.bitmap[ui] = 0;
            self.child_class[ui] = 0;
            self.child_base[ui] = NONE_U32;
            self.owner_tx[ui] = tx;
            self.rc[ui] = 1;
            self.is_leaf[ui] = true;
            self.leaf_key_id[ui] = key_id;
            self.leaf_val_slot[ui] = vslot;
            return id;
        }
        let id = self.rc.len() as u32;
        self.bitmap.push(0);
        self.child_class.push(0);
        self.child_base.push(NONE_U32);
        self.owner_tx.push(tx);
        self.rc.push(1);
        self.is_leaf.push(true);
        self.leaf_key_id.push(key_id);
        self.leaf_val_slot.push(vslot);
        id
    }
    fn intern_key(&mut self, key: u64) -> u32 {
        if let Some(&id) = self.key_to_id.get(&key) {
            return id;
        }
        let next_id = self.next_key_id;
        self.next_key_id += 1;
        self.key_to_id.insert(key, next_id);
        next_id
    }
    fn retain_snap(&mut self, snap: MapSnap) {
        if snap.root != NONE_U32 {
            self.rc[snap.root as usize] += 1;
        }
    }
    fn release_node(&mut self, node: u32) {
        if node == NONE_U32 {
            return;
        }
        let mut stack = vec![node];
        while let Some(cur) = stack.pop() {
            if cur == NONE_U32 {
                continue;
            }
            let ci = cur as usize;
            let cur_rc = self.rc[ci];
            if cur_rc == 0 {
                continue;
            }
            self.rc[ci] = cur_rc - 1;
            if cur_rc != 1 {
                continue;
            }
            if self.is_leaf[ci] {
                let vslot = self.leaf_val_slot[ci];
                if vslot != NONE_U32 {
                    self.values[vslot as usize] = 0;
                    self.free_vals.push(vslot);
                    self.leaf_val_slot[ci] = NONE_U32;
                }
                self.free_nodes.push(cur);
                self.live_nodes -= 1;
            } else {
                let bm = self.bitmap[ci];
                let cls = self.child_class[ci] as usize;
                let base = self.child_base[ci] as usize;
                let count = bm.count_ones() as usize;
                for i in 0..count {
                    stack.push(self.blocks[cls][base + i]);
                }
                self.free_block(cls, base as u32);
                self.bitmap[ci] = 0;
                self.child_base[ci] = NONE_U32;
                self.free_nodes.push(cur);
                self.live_nodes -= 1;
            }
        }
    }
    fn release_snap(&mut self, snap: MapSnap) {
        self.release_node(snap.root);
    }
    fn begin_batch(&mut self, snap: MapSnap) -> MapBatch {
        let tx = self.next_tx;
        self.next_tx += 1;
        self.retain_snap(snap);
        MapBatch {
            root: snap.root,
            size: snap.size,
            tx,
        }
    }
    fn commit_batch(&mut self, batch: MapBatch) -> MapSnap {
        self.next_tx += 1;
        MapSnap {
            root: batch.root,
            size: batch.size,
            tx: batch.tx,
        }
    }
    fn get(&self, snap: MapSnap, key: u64) -> Option<u64> {
        if snap.root == NONE_U32 {
            return None;
        }
        let &key_id = self.key_to_id.get(&key)?;
        let hash = mix_hash(key_id);
        let mut cur = snap.root;
        let mut depth = 0u32;
        loop {
            let ci = cur as usize;
            if self.is_leaf[ci] {
                return if self.leaf_key_id[ci] == key_id {
                    Some(self.values[self.leaf_val_slot[ci] as usize])
                } else {
                    None
                };
            }
            let chunk = chunk_at(hash, depth);
            let bit = 1u32 << chunk;
            let bm = self.bitmap[ci];
            if (bm & bit) == 0 {
                return None;
            }
            let slot = (bm & (bit - 1)).count_ones() as usize;
            let cls = self.child_class[ci] as usize;
            let base = self.child_base[ci] as usize;
            cur = self.blocks[cls][base + slot];
            depth += 1;
        }
    }
    fn rebuild_path(
        &mut self,
        batch: &mut MapBatch,
        path_nodes: &[u32],
        path_slots: &[u32],
        mut child: u32,
    ) {
        let mut i = path_nodes.len();
        loop {
            if i == 0 {
                let old_root = batch.root;
                batch.root = child;
                self.release_node(old_root);
                return;
            }
            i -= 1;
            let parent = path_nodes[i] as usize;
            let slot = path_slots[i] as usize;
            let p_cls = self.child_class[parent] as usize;
            let p_base = self.child_base[parent] as usize;
            let p_bm = self.bitmap[parent];
            if self.owner_tx[parent] == batch.tx && self.rc[parent] == 1 {
                let old_ch = self.blocks[p_cls][p_base + slot];
                self.blocks[p_cls][p_base + slot] = child;
                self.release_node(old_ch);
                return;
            }
            let count = p_bm.count_ones() as usize;
            let new_base = self.alloc_block(p_cls) as usize;
            for j in 0..count {
                if j == slot {
                    self.blocks[p_cls][new_base + j] = child;
                } else {
                    let ch = self.blocks[p_cls][p_base + j];
                    self.blocks[p_cls][new_base + j] = ch;
                    self.rc[ch as usize] += 1;
                }
            }
            child = self.alloc_internal(p_bm, p_cls as u8, new_base as u32, batch.tx);
        }
    }
    fn set_mut(&mut self, batch: &mut MapBatch, key: u64, value: u64) {
        let key_id = self.intern_key(key);
        if batch.root == NONE_U32 {
            batch.root = self.alloc_leaf(key_id, value, batch.tx);
            batch.size = 1;
            return;
        }
        let new_hash = mix_hash(key_id);
        let mut path_nodes = [0u32; 16];
        let mut path_slots = [0u32; 16];
        let mut path_len = 0usize;
        let mut cur = batch.root;
        let mut depth = 0u32;
        let mut slot = 0u32;
        let mut bit = 0u32;
        let mut hit_empty = false;
        while !self.is_leaf[cur as usize] {
            let ci = cur as usize;
            let chunk = chunk_at(new_hash, depth);
            bit = 1u32 << chunk;
            let bm = self.bitmap[ci];
            slot = (bm & (bit - 1)).count_ones();
            if (bm & bit) == 0 {
                hit_empty = true;
                break;
            }
            path_nodes[path_len] = cur;
            path_slots[path_len] = slot;
            path_len += 1;
            let cls = self.child_class[ci] as usize;
            let base = self.child_base[ci] as usize;
            cur = self.blocks[cls][base + slot as usize];
            depth += 1;
        }
        if hit_empty {
            let new_leaf = self.alloc_leaf(key_id, value, batch.tx);
            batch.size += 1;
            let ci = cur as usize;
            let old_bm = self.bitmap[ci];
            let old_cls = self.child_class[ci] as usize;
            let old_base = self.child_base[ci] as usize;
            let old_count = old_bm.count_ones();
            let new_bm = old_bm | bit;
            let new_cls = class_for_count(old_count + 1);
            let slot_u = slot as usize;
            let old_count_u = old_count as usize;
            if self.owner_tx[ci] == batch.tx && self.rc[ci] == 1 {
                if new_cls == old_cls {
                    for i in (slot_u + 1..=old_count_u).rev() {
                        self.blocks[old_cls][old_base + i] =
                            self.blocks[old_cls][old_base + i - 1];
                    }
                    self.blocks[old_cls][old_base + slot_u] = new_leaf;
                    self.bitmap[ci] = new_bm;
                } else {
                    let new_base = self.alloc_block(new_cls) as usize;
                    for j in 0..old_count_u {
                        let dst = if j < slot_u { j } else { j + 1 };
                        let ch = self.blocks[old_cls][old_base + j];
                        self.blocks[new_cls][new_base + dst] = ch;
                    }
                    self.blocks[new_cls][new_base + slot_u] = new_leaf;
                    self.free_block(old_cls, old_base as u32);
                    self.bitmap[ci] = new_bm;
                    self.child_class[ci] = new_cls as u8;
                    self.child_base[ci] = new_base as u32;
                }
                return;
            }
            let new_base = self.alloc_block(new_cls) as usize;
            for j in 0..old_count_u {
                let ch = self.blocks[old_cls][old_base + j];
                let dst = if j < slot_u { j } else { j + 1 };
                self.blocks[new_cls][new_base + dst] = ch;
                self.rc[ch as usize] += 1;
            }
            self.blocks[new_cls][new_base + slot_u] = new_leaf;
            let new_node = self.alloc_internal(new_bm, new_cls as u8, new_base as u32, batch.tx);
            self.rebuild_path(
                batch,
                &path_nodes[..path_len],
                &path_slots[..path_len],
                new_node,
            );
            return;
        }
        let ci = cur as usize;
        let old_key_id = self.leaf_key_id[ci];
        if old_key_id == key_id {
            if self.owner_tx[ci] == batch.tx && self.rc[ci] == 1 {
                self.values[self.leaf_val_slot[ci] as usize] = value;
            } else {
                let new_leaf = self.alloc_leaf(key_id, value, batch.tx);
                self.rebuild_path(
                    batch,
                    &path_nodes[..path_len],
                    &path_slots[..path_len],
                    new_leaf,
                );
            }
            return;
        }
        let new_leaf = self.alloc_leaf(key_id, value, batch.tx);
        let old_hash = mix_hash(old_key_id);
        batch.size += 1;
        let mut split_depth = depth;
        while split_depth < 12 && chunk_at(old_hash, split_depth) == chunk_at(new_hash, split_depth)
        {
            split_depth += 1;
        }
        let c_old = chunk_at(old_hash, split_depth);
        let c_new = chunk_at(new_hash, split_depth);
        let bm = (1u32 << c_old) | (1u32 << c_new);
        let base = self.alloc_block(0) as usize;
        if c_old < c_new {
            self.blocks[0][base] = cur;
            self.blocks[0][base + 1] = new_leaf;
        } else {
            self.blocks[0][base] = new_leaf;
            self.blocks[0][base + 1] = cur;
        }
        self.rc[ci] += 1;
        let mut top = self.alloc_internal(bm, 0, base as u32, batch.tx);
        let mut d = split_depth;
        while d > depth {
            d -= 1;
            let c = chunk_at(new_hash, d);
            let cbm = 1u32 << c;
            let cbase = self.alloc_block(0) as usize;
            self.blocks[0][cbase] = top;
            top = self.alloc_internal(cbm, 0, cbase as u32, batch.tx);
        }
        self.rebuild_path(batch, &path_nodes[..path_len], &path_slots[..path_len], top);
    }
    fn set(&mut self, snap: MapSnap, key: u64, value: u64) -> MapSnap {
        let mut batch = self.begin_batch(snap);
        self.set_mut(&mut batch, key, value);
        self.commit_batch(batch)
    }
}

pub fn row_persistent_map_hamt() -> u64 {
    const BASE_COUNT: u64 = 16384;
    const STEP_COUNT: u64 = 500;
    const PROBE_COUNT: u64 = 2000;
    let mut pool = HamtPool::new();
    let mut batch0 = pool.begin_batch(pool.empty_snap);
    for i in 0..BASE_COUNT {
        pool.set_mut(&mut batch0, mix(i + 1), (i * 3) + 7);
    }
    let base_snap = pool.commit_batch(batch0);

    let mut snaps = Vec::with_capacity(STEP_COUNT as usize);
    let mut acc = fold(FNV_INIT, base_snap.size);
    let mut cur = base_snap;
    for i in 0..STEP_COUNT {
        let next = pool.set(cur, mix(i + BASE_COUNT + 1), (i * 11) + 3);
        acc = fold(acc, next.size);
        snaps.push(next);
        cur = next;
    }

    let mut drag_batch = pool.begin_batch(base_snap);
    for i in 0..STEP_COUNT {
        pool.set_mut(&mut drag_batch, mix(i + 1), (i * 17) + 19);
    }
    let drag_snap = pool.commit_batch(drag_batch);

    for q in 0..PROBE_COUNT {
        let idx = mix(q.wrapping_add(0x9e3779b97f4a7c15)) % (BASE_COUNT + STEP_COUNT);
        let key = mix(idx + 1);
        let v_base = pool.get(base_snap, key);
        let v_drag = pool.get(drag_snap, key);
        acc = fold(acc, if v_base.is_some() { 1 } else { 0 });
        acc = fold(acc, v_base.unwrap_or(0));
        acc = fold(acc, if v_drag.is_some() { 1 } else { 0 });
        acc = fold(acc, v_drag.unwrap_or(0));
    }

    let mut bad = 0u64;
    for i in 0..STEP_COUNT {
        let got = pool.get(base_snap, mix(i + 1));
        if got != Some((i * 3) + 7) {
            bad += 1;
        }
    }

    for s in snaps {
        pool.release_snap(s);
    }
    pool.release_snap(drag_snap);
    pool.release_snap(base_snap);

    acc = fold(acc, bad);
    fold(acc, pool.live_nodes)
}

struct HamtSetPool {
    key_to_id: HashMap<u64, u32>,
    next_key_id: u32,
    blocks: [Vec<u32>; 5],
    free_blocks: [Vec<u32>; 5],
    bitmap: Vec<u32>,
    child_class: Vec<u8>,
    child_base: Vec<u32>,
    owner_tx: Vec<u32>,
    rc: Vec<u32>,
    is_leaf: Vec<bool>,
    leaf_key_id: Vec<u32>,
    free_nodes: Vec<u32>,
    live_nodes: u64,
    next_tx: u32,
    empty_snap: MapSnap,
}

impl HamtSetPool {
    fn new() -> Self {
        Self {
            key_to_id: HashMap::new(),
            next_key_id: 0,
            blocks: [Vec::new(), Vec::new(), Vec::new(), Vec::new(), Vec::new()],
            free_blocks: [Vec::new(), Vec::new(), Vec::new(), Vec::new(), Vec::new()],
            bitmap: Vec::new(),
            child_class: Vec::new(),
            child_base: Vec::new(),
            owner_tx: Vec::new(),
            rc: Vec::new(),
            is_leaf: Vec::new(),
            leaf_key_id: Vec::new(),
            free_nodes: Vec::new(),
            live_nodes: 0,
            next_tx: 1,
            empty_snap: MapSnap {
                root: NONE_U32,
                size: 0,
                tx: 0,
            },
        }
    }
    fn alloc_block(&mut self, cls: usize) -> u32 {
        if let Some(recycled) = self.free_blocks[cls].pop() {
            return recycled;
        }
        let cap = 2usize << cls;
        let base = self.blocks[cls].len() as u32;
        self.blocks[cls].resize(base as usize + cap, NONE_U32);
        base
    }
    fn free_block(&mut self, cls: usize, base: u32) {
        self.free_blocks[cls].push(base);
    }
    fn alloc_internal(&mut self, bm: u32, cls: u8, base: u32, tx: u32) -> u32 {
        self.live_nodes += 1;
        if let Some(id) = self.free_nodes.pop() {
            let ui = id as usize;
            self.bitmap[ui] = bm;
            self.child_class[ui] = cls;
            self.child_base[ui] = base;
            self.owner_tx[ui] = tx;
            self.rc[ui] = 1;
            self.is_leaf[ui] = false;
            self.leaf_key_id[ui] = NONE_U32;
            return id;
        }
        let id = self.rc.len() as u32;
        self.bitmap.push(bm);
        self.child_class.push(cls);
        self.child_base.push(base);
        self.owner_tx.push(tx);
        self.rc.push(1);
        self.is_leaf.push(false);
        self.leaf_key_id.push(NONE_U32);
        id
    }
    fn alloc_leaf(&mut self, key_id: u32, tx: u32) -> u32 {
        self.live_nodes += 1;
        if let Some(id) = self.free_nodes.pop() {
            let ui = id as usize;
            self.bitmap[ui] = 0;
            self.child_class[ui] = 0;
            self.child_base[ui] = NONE_U32;
            self.owner_tx[ui] = tx;
            self.rc[ui] = 1;
            self.is_leaf[ui] = true;
            self.leaf_key_id[ui] = key_id;
            return id;
        }
        let id = self.rc.len() as u32;
        self.bitmap.push(0);
        self.child_class.push(0);
        self.child_base.push(NONE_U32);
        self.owner_tx.push(tx);
        self.rc.push(1);
        self.is_leaf.push(true);
        self.leaf_key_id.push(key_id);
        id
    }
    fn intern_key(&mut self, key: u64) -> u32 {
        if let Some(&id) = self.key_to_id.get(&key) {
            return id;
        }
        let next_id = self.next_key_id;
        self.next_key_id += 1;
        self.key_to_id.insert(key, next_id);
        next_id
    }
    fn retain_snap(&mut self, snap: MapSnap) {
        if snap.root != NONE_U32 {
            self.rc[snap.root as usize] += 1;
        }
    }
    fn release_node(&mut self, node: u32) {
        if node == NONE_U32 {
            return;
        }
        let mut stack = vec![node];
        while let Some(cur) = stack.pop() {
            if cur == NONE_U32 {
                continue;
            }
            let ci = cur as usize;
            let cur_rc = self.rc[ci];
            if cur_rc == 0 {
                continue;
            }
            self.rc[ci] = cur_rc - 1;
            if cur_rc != 1 {
                continue;
            }
            if self.is_leaf[ci] {
                self.free_nodes.push(cur);
                self.live_nodes -= 1;
            } else {
                let bm = self.bitmap[ci];
                let cls = self.child_class[ci] as usize;
                let base = self.child_base[ci] as usize;
                let count = bm.count_ones() as usize;
                for i in 0..count {
                    stack.push(self.blocks[cls][base + i]);
                }
                self.free_block(cls, base as u32);
                self.bitmap[ci] = 0;
                self.child_base[ci] = NONE_U32;
                self.free_nodes.push(cur);
                self.live_nodes -= 1;
            }
        }
    }
    fn release_snap(&mut self, snap: MapSnap) {
        self.release_node(snap.root);
    }
    fn begin_batch(&mut self, snap: MapSnap) -> MapBatch {
        let tx = self.next_tx;
        self.next_tx += 1;
        self.retain_snap(snap);
        MapBatch {
            root: snap.root,
            size: snap.size,
            tx,
        }
    }
    fn commit_batch(&mut self, batch: MapBatch) -> MapSnap {
        self.next_tx += 1;
        MapSnap {
            root: batch.root,
            size: batch.size,
            tx: batch.tx,
        }
    }
    fn has(&self, snap: MapSnap, key: u64) -> bool {
        if snap.root == NONE_U32 {
            return false;
        }
        let key_id = match self.key_to_id.get(&key) {
            Some(&id) => id,
            None => return false,
        };
        let hash = mix_hash(key_id);
        let mut cur = snap.root;
        let mut depth = 0u32;
        loop {
            let ci = cur as usize;
            if self.is_leaf[ci] {
                return self.leaf_key_id[ci] == key_id;
            }
            let chunk = chunk_at(hash, depth);
            let bit = 1u32 << chunk;
            let bm = self.bitmap[ci];
            if (bm & bit) == 0 {
                return false;
            }
            let slot = (bm & (bit - 1)).count_ones() as usize;
            let cls = self.child_class[ci] as usize;
            let base = self.child_base[ci] as usize;
            cur = self.blocks[cls][base + slot];
            depth += 1;
        }
    }
    fn rebuild_path(
        &mut self,
        batch: &mut MapBatch,
        path_nodes: &[u32],
        path_slots: &[u32],
        mut child: u32,
    ) {
        let mut i = path_nodes.len();
        loop {
            if i == 0 {
                let old_root = batch.root;
                batch.root = child;
                self.release_node(old_root);
                return;
            }
            i -= 1;
            let parent = path_nodes[i] as usize;
            let slot = path_slots[i] as usize;
            let p_cls = self.child_class[parent] as usize;
            let p_base = self.child_base[parent] as usize;
            let p_bm = self.bitmap[parent];
            if self.owner_tx[parent] == batch.tx && self.rc[parent] == 1 {
                let old_ch = self.blocks[p_cls][p_base + slot];
                self.blocks[p_cls][p_base + slot] = child;
                self.release_node(old_ch);
                return;
            }
            let count = p_bm.count_ones() as usize;
            let new_base = self.alloc_block(p_cls) as usize;
            for j in 0..count {
                if j == slot {
                    self.blocks[p_cls][new_base + j] = child;
                } else {
                    let ch = self.blocks[p_cls][p_base + j];
                    self.blocks[p_cls][new_base + j] = ch;
                    self.rc[ch as usize] += 1;
                }
            }
            child = self.alloc_internal(p_bm, p_cls as u8, new_base as u32, batch.tx);
        }
    }
    fn add_mut(&mut self, batch: &mut MapBatch, key: u64) {
        let key_id = self.intern_key(key);
        if batch.root == NONE_U32 {
            batch.root = self.alloc_leaf(key_id, batch.tx);
            batch.size = 1;
            return;
        }
        let new_hash = mix_hash(key_id);
        let mut path_nodes = [0u32; 16];
        let mut path_slots = [0u32; 16];
        let mut path_len = 0usize;
        let mut cur = batch.root;
        let mut depth = 0u32;
        let mut slot = 0u32;
        let mut bit = 0u32;
        let mut hit_empty = false;
        while !self.is_leaf[cur as usize] {
            let ci = cur as usize;
            let chunk = chunk_at(new_hash, depth);
            bit = 1u32 << chunk;
            let bm = self.bitmap[ci];
            slot = (bm & (bit - 1)).count_ones();
            if (bm & bit) == 0 {
                hit_empty = true;
                break;
            }
            path_nodes[path_len] = cur;
            path_slots[path_len] = slot;
            path_len += 1;
            let cls = self.child_class[ci] as usize;
            let base = self.child_base[ci] as usize;
            cur = self.blocks[cls][base + slot as usize];
            depth += 1;
        }
        if hit_empty {
            let new_leaf = self.alloc_leaf(key_id, batch.tx);
            batch.size += 1;
            let ci = cur as usize;
            let old_bm = self.bitmap[ci];
            let old_cls = self.child_class[ci] as usize;
            let old_base = self.child_base[ci] as usize;
            let old_count = old_bm.count_ones();
            let new_bm = old_bm | bit;
            let new_cls = class_for_count(old_count + 1);
            let slot_u = slot as usize;
            let old_count_u = old_count as usize;
            if self.owner_tx[ci] == batch.tx && self.rc[ci] == 1 {
                if new_cls == old_cls {
                    for i in (slot_u + 1..=old_count_u).rev() {
                        self.blocks[old_cls][old_base + i] =
                            self.blocks[old_cls][old_base + i - 1];
                    }
                    self.blocks[old_cls][old_base + slot_u] = new_leaf;
                    self.bitmap[ci] = new_bm;
                } else {
                    let new_base = self.alloc_block(new_cls) as usize;
                    for j in 0..old_count_u {
                        let dst = if j < slot_u { j } else { j + 1 };
                        let ch = self.blocks[old_cls][old_base + j];
                        self.blocks[new_cls][new_base + dst] = ch;
                    }
                    self.blocks[new_cls][new_base + slot_u] = new_leaf;
                    self.free_block(old_cls, old_base as u32);
                    self.bitmap[ci] = new_bm;
                    self.child_class[ci] = new_cls as u8;
                    self.child_base[ci] = new_base as u32;
                }
                return;
            }
            let new_base = self.alloc_block(new_cls) as usize;
            for j in 0..old_count_u {
                let ch = self.blocks[old_cls][old_base + j];
                let dst = if j < slot_u { j } else { j + 1 };
                self.blocks[new_cls][new_base + dst] = ch;
                self.rc[ch as usize] += 1;
            }
            self.blocks[new_cls][new_base + slot_u] = new_leaf;
            let new_node = self.alloc_internal(new_bm, new_cls as u8, new_base as u32, batch.tx);
            self.rebuild_path(
                batch,
                &path_nodes[..path_len],
                &path_slots[..path_len],
                new_node,
            );
            return;
        }
        let ci = cur as usize;
        let old_key_id = self.leaf_key_id[ci];
        if old_key_id == key_id {
            return;
        }
        let new_leaf = self.alloc_leaf(key_id, batch.tx);
        let old_hash = mix_hash(old_key_id);
        batch.size += 1;
        let mut split_depth = depth;
        while split_depth < 12 && chunk_at(old_hash, split_depth) == chunk_at(new_hash, split_depth)
        {
            split_depth += 1;
        }
        let c_old = chunk_at(old_hash, split_depth);
        let c_new = chunk_at(new_hash, split_depth);
        let bm = (1u32 << c_old) | (1u32 << c_new);
        let base = self.alloc_block(0) as usize;
        if c_old < c_new {
            self.blocks[0][base] = cur;
            self.blocks[0][base + 1] = new_leaf;
        } else {
            self.blocks[0][base] = new_leaf;
            self.blocks[0][base + 1] = cur;
        }
        self.rc[ci] += 1;
        let mut top = self.alloc_internal(bm, 0, base as u32, batch.tx);
        let mut d = split_depth;
        while d > depth {
            d -= 1;
            let c = chunk_at(new_hash, d);
            let cbm = 1u32 << c;
            let cbase = self.alloc_block(0) as usize;
            self.blocks[0][cbase] = top;
            top = self.alloc_internal(cbm, 0, cbase as u32, batch.tx);
        }
        self.rebuild_path(batch, &path_nodes[..path_len], &path_slots[..path_len], top);
    }
    fn delete_mut(&mut self, batch: &mut MapBatch, key: u64) -> bool {
        if batch.root == NONE_U32 {
            return false;
        }
        let key_id = match self.key_to_id.get(&key) {
            Some(&id) => id,
            None => return false,
        };
        let hash = mix_hash(key_id);
        let mut path_nodes = [0u32; 16];
        let mut path_slots = [0u32; 16];
        let mut path_bits = [0u32; 16];
        let mut path_len = 0usize;
        let mut cur = batch.root;
        let mut depth = 0u32;
        while !self.is_leaf[cur as usize] {
            let ci = cur as usize;
            let chunk = chunk_at(hash, depth);
            let bit = 1u32 << chunk;
            let bm = self.bitmap[ci];
            if (bm & bit) == 0 {
                return false;
            }
            let slot = (bm & (bit - 1)).count_ones();
            path_nodes[path_len] = cur;
            path_slots[path_len] = slot;
            path_bits[path_len] = bit;
            path_len += 1;
            let cls = self.child_class[ci] as usize;
            let base = self.child_base[ci] as usize;
            cur = self.blocks[cls][base + slot as usize];
            depth += 1;
        }
        if self.leaf_key_id[cur as usize] != key_id {
            return false;
        }
        batch.size -= 1;
        while path_len > 0 {
            let idx = path_len - 1;
            let parent = path_nodes[idx] as usize;
            let slot = path_slots[idx] as usize;
            let bit = path_bits[idx];
            let old_bm = self.bitmap[parent];
            let old_cls = self.child_class[parent] as usize;
            let old_base = self.child_base[parent] as usize;
            let old_count = old_bm.count_ones();
            if old_count == 1 {
                path_len -= 1;
                continue;
            }
            let new_bm = old_bm & !bit;
            let new_count = old_count - 1;
            let new_cls = class_for_count(new_count);
            let old_count_u = old_count as usize;
            if self.owner_tx[parent] == batch.tx && self.rc[parent] == 1 {
                let dead = self.blocks[old_cls][old_base + slot];
                if new_cls == old_cls {
                    for j in slot..(old_count_u - 1) {
                        let ch = self.blocks[old_cls][old_base + j + 1];
                        self.blocks[old_cls][old_base + j] = ch;
                    }
                    self.blocks[old_cls][old_base + new_count as usize] = NONE_U32;
                    self.bitmap[parent] = new_bm;
                } else {
                    let new_base = self.alloc_block(new_cls) as usize;
                    let mut dst = 0usize;
                    for j in 0..old_count_u {
                        if j == slot {
                            continue;
                        }
                        let ch = self.blocks[old_cls][old_base + j];
                        self.blocks[new_cls][new_base + dst] = ch;
                        dst += 1;
                    }
                    self.free_block(old_cls, old_base as u32);
                    self.bitmap[parent] = new_bm;
                    self.child_class[parent] = new_cls as u8;
                    self.child_base[parent] = new_base as u32;
                }
                self.release_node(dead);
                return true;
            }
            let new_base = self.alloc_block(new_cls) as usize;
            let mut dst = 0usize;
            for j in 0..old_count_u {
                if j == slot {
                    continue;
                }
                let ch = self.blocks[old_cls][old_base + j];
                self.blocks[new_cls][new_base + dst] = ch;
                self.rc[ch as usize] += 1;
                dst += 1;
            }
            let new_node = self.alloc_internal(new_bm, new_cls as u8, new_base as u32, batch.tx);
            self.rebuild_path(batch, &path_nodes[..idx], &path_slots[..idx], new_node);
            return true;
        }
        let old_root = batch.root;
        batch.root = NONE_U32;
        self.release_node(old_root);
        true
    }
    fn add(&mut self, snap: MapSnap, key: u64) -> MapSnap {
        let mut batch = self.begin_batch(snap);
        self.add_mut(&mut batch, key);
        self.commit_batch(batch)
    }
    fn delete_key(&mut self, snap: MapSnap, key: u64) -> MapSnap {
        let mut batch = self.begin_batch(snap);
        let _ = self.delete_mut(&mut batch, key);
        self.commit_batch(batch)
    }
}

pub fn row_persistent_set_hamt() -> u64 {
    const BASE_COUNT: u64 = 16384;
    const STEP_COUNT: u64 = 500;
    const PROBE_COUNT: u64 = 4000;
    let mut pool = HamtSetPool::new();
    let mut batch0 = pool.begin_batch(pool.empty_snap);
    for i in 0..BASE_COUNT {
        pool.add_mut(&mut batch0, mix(i + 101));
    }
    let base_snap = pool.commit_batch(batch0);

    let mut snaps = Vec::with_capacity(STEP_COUNT as usize);
    let mut acc = fold(FNV_INIT, base_snap.size);
    let mut cur = base_snap;
    for i in 0..STEP_COUNT {
        let next = if (i & 1) == 0 {
            pool.add(cur, mix(i + BASE_COUNT + 101))
        } else {
            pool.delete_key(cur, mix((i / 2) + 101))
        };
        acc = fold(acc, next.size);
        snaps.push(next);
        cur = next;
    }

    for q in 0..PROBE_COUNT {
        let idx = mix(q.wrapping_add(0x517cc1b727220a95)) % 17000;
        let key = mix(idx + 101);
        acc = fold(acc, if pool.has(base_snap, key) { 1 } else { 0 });
        acc = fold(acc, if pool.has(cur, key) { 1 } else { 0 });
    }

    for s in snaps {
        pool.release_snap(s);
    }
    pool.release_snap(base_snap);

    fold(acc, pool.live_nodes)
}

#[derive(Clone, Copy)]
struct VecSnap {
    root: u32,
    tail: u32,
    len: u32,
    shift: u32,
    tx: u32,
}

#[derive(Clone, Copy)]
struct VecBatch {
    root: u32,
    tail: u32,
    len: u32,
    shift: u32,
    tx: u32,
}

#[inline(always)]
fn tail_offset(len: u32) -> u32 {
    if len < 32 {
        0
    } else {
        ((len - 1) >> 5) << 5
    }
}

struct VecTriePool {
    branches: Vec<u32>,
    branch_owner: Vec<u32>,
    branch_rc: Vec<u32>,
    free_branches: Vec<u32>,
    live_branches: u64,
    leaves: Vec<u64>,
    leaf_owner: Vec<u32>,
    leaf_rc: Vec<u32>,
    free_leaves: Vec<u32>,
    live_leaves: u64,
    next_tx: u32,
    empty_snap: VecSnap,
}

impl VecTriePool {
    fn new() -> Self {
        Self {
            branches: Vec::new(),
            branch_owner: Vec::new(),
            branch_rc: Vec::new(),
            free_branches: Vec::new(),
            live_branches: 0,
            leaves: Vec::new(),
            leaf_owner: Vec::new(),
            leaf_rc: Vec::new(),
            free_leaves: Vec::new(),
            live_leaves: 0,
            next_tx: 1,
            empty_snap: VecSnap {
                root: NONE_U32,
                tail: NONE_U32,
                len: 0,
                shift: 5,
                tx: 0,
            },
        }
    }
    fn alloc_branch(&mut self, tx: u32) -> u32 {
        self.live_branches += 1;
        if let Some(id) = self.free_branches.pop() {
            let base = id as usize * 32;
            self.branches[base..base + 32].fill(NONE_U32);
            self.branch_owner[id as usize] = tx;
            self.branch_rc[id as usize] = 1;
            return id;
        }
        let id = self.branch_rc.len() as u32;
        self.branches.resize(self.branches.len() + 32, NONE_U32);
        self.branch_owner.push(tx);
        self.branch_rc.push(1);
        id
    }
    fn clone_branch(&mut self, src: u32, level: u32, tx: u32) -> u32 {
        let dst = self.alloc_branch(tx);
        let sbase = src as usize * 32;
        let dbase = dst as usize * 32;
        for i in 0..32 {
            let ch = self.branches[sbase + i];
            self.branches[dbase + i] = ch;
            if ch != NONE_U32 {
                if level == 5 {
                    self.leaf_rc[ch as usize] += 1;
                } else {
                    self.branch_rc[ch as usize] += 1;
                }
            }
        }
        dst
    }
    fn alloc_leaf(&mut self, tx: u32) -> u32 {
        self.live_leaves += 1;
        if let Some(id) = self.free_leaves.pop() {
            let base = id as usize * 32;
            self.leaves[base..base + 32].fill(0);
            self.leaf_owner[id as usize] = tx;
            self.leaf_rc[id as usize] = 1;
            return id;
        }
        let id = self.leaf_rc.len() as u32;
        self.leaves.resize(self.leaves.len() + 32, 0);
        self.leaf_owner.push(tx);
        self.leaf_rc.push(1);
        id
    }
    fn clone_leaf(&mut self, src: u32, tx: u32) -> u32 {
        let dst = self.alloc_leaf(tx);
        let sbase = src as usize * 32;
        let dbase = dst as usize * 32;
        self.leaves.copy_within(sbase..sbase + 32, dbase);
        dst
    }
    fn release_leaf(&mut self, id: u32) {
        if id == NONE_U32 {
            return;
        }
        let ui = id as usize;
        let rc = self.leaf_rc[ui];
        if rc == 0 {
            return;
        }
        self.leaf_rc[ui] = rc - 1;
        if rc == 1 {
            self.free_leaves.push(id);
            self.live_leaves -= 1;
        }
    }
    fn release_branch(&mut self, root: u32, shift: u32) {
        if root == NONE_U32 {
            return;
        }
        let mut stack = vec![(root, shift)];
        while let Some((id, level)) = stack.pop() {
            if id == NONE_U32 {
                continue;
            }
            let ui = id as usize;
            let rc = self.branch_rc[ui];
            if rc == 0 {
                continue;
            }
            self.branch_rc[ui] = rc - 1;
            if rc != 1 {
                continue;
            }
            let base = ui * 32;
            for i in 0..32 {
                let ch = self.branches[base + i];
                if ch == NONE_U32 {
                    continue;
                }
                self.branches[base + i] = NONE_U32;
                if level == 5 {
                    self.release_leaf(ch);
                } else {
                    stack.push((ch, level - 5));
                }
            }
            self.free_branches.push(id);
            self.live_branches -= 1;
        }
    }
    fn retain_snap(&mut self, snap: VecSnap) {
        if snap.root != NONE_U32 {
            self.branch_rc[snap.root as usize] += 1;
        }
        if snap.tail != NONE_U32 {
            self.leaf_rc[snap.tail as usize] += 1;
        }
    }
    fn release_snap(&mut self, snap: VecSnap) {
        self.release_branch(snap.root, snap.shift);
        self.release_leaf(snap.tail);
    }
    fn begin_batch(&mut self, snap: VecSnap) -> VecBatch {
        let tx = self.next_tx;
        self.next_tx += 1;
        self.retain_snap(snap);
        VecBatch {
            root: snap.root,
            tail: snap.tail,
            len: snap.len,
            shift: snap.shift,
            tx,
        }
    }
    fn commit_batch(&mut self, batch: VecBatch) -> VecSnap {
        self.next_tx += 1;
        VecSnap {
            root: batch.root,
            tail: batch.tail,
            len: batch.len,
            shift: batch.shift,
            tx: batch.tx,
        }
    }
    fn get(&self, snap: VecSnap, idx: u32) -> Option<u64> {
        if idx >= snap.len {
            return None;
        }
        if idx >= tail_offset(snap.len) {
            return Some(self.leaves[snap.tail as usize * 32 + (idx & 31) as usize]);
        }
        let mut cur = snap.root;
        let mut level = snap.shift;
        loop {
            let slot = ((idx >> level) & 31) as usize;
            let ch = self.branches[cur as usize * 32 + slot];
            if level == 5 {
                return Some(self.leaves[ch as usize * 32 + (idx & 31) as usize]);
            }
            cur = ch;
            level -= 5;
        }
    }
    fn new_path(&mut self, level: u32, leaf: u32, tx: u32) -> u32 {
        let mut cur = leaf;
        let mut lv = 5u32;
        while lv <= level {
            let br = self.alloc_branch(tx);
            self.branches[br as usize * 32] = cur;
            cur = br;
            lv += 5;
        }
        cur
    }
    fn ensure_editable_branch(&mut self, id: u32, level: u32, tx: u32) -> u32 {
        if self.branch_owner[id as usize] == tx && self.branch_rc[id as usize] == 1 {
            return id;
        }
        let copy_id = self.clone_branch(id, level, tx);
        self.release_branch(id, level);
        copy_id
    }
    fn push_tail(&mut self, level: u32, parent0: u32, leaf_idx: u32, tail: u32, tx: u32) -> u32 {
        let parent = self.ensure_editable_branch(parent0, level, tx);
        let slot = ((leaf_idx >> level) & 31) as usize;
        let base = parent as usize * 32;
        if level == 5 {
            self.branches[base + slot] = tail;
            return parent;
        }
        let existing = self.branches[base + slot];
        self.branches[base + slot] = if existing != NONE_U32 {
            self.push_tail(level - 5, existing, leaf_idx, tail, tx)
        } else {
            self.new_path(level - 5, tail, tx)
        };
        parent
    }
    fn push_mut(&mut self, batch: &mut VecBatch, value: u64) {
        if batch.tail == NONE_U32 {
            let t = self.alloc_leaf(batch.tx);
            self.leaves[t as usize * 32] = value;
            batch.tail = t;
            batch.len = 1;
            return;
        }
        let tail_len = batch.len - tail_offset(batch.len);
        if tail_len < 32 {
            let ti = batch.tail as usize;
            if self.leaf_owner[ti] != batch.tx || self.leaf_rc[ti] != 1 {
                let nt = self.clone_leaf(batch.tail, batch.tx);
                self.release_leaf(batch.tail);
                batch.tail = nt;
            }
            self.leaves[batch.tail as usize * 32 + tail_len as usize] = value;
            batch.len += 1;
            return;
        }
        let old_tail = batch.tail;
        let leaf_idx = batch.len - 32;
        if batch.root == NONE_U32 {
            let r = self.alloc_branch(batch.tx);
            self.branches[r as usize * 32] = old_tail;
            batch.root = r;
            batch.shift = 5;
        } else if leaf_idx >= (1u32 << (batch.shift + 5)) {
            let new_root = self.alloc_branch(batch.tx);
            self.branches[new_root as usize * 32] = batch.root;
            self.branches[new_root as usize * 32 + 1] =
                self.new_path(batch.shift, old_tail, batch.tx);
            batch.root = new_root;
            batch.shift += 5;
        } else {
            batch.root = self.push_tail(batch.shift, batch.root, leaf_idx, old_tail, batch.tx);
        }
        let nt = self.alloc_leaf(batch.tx);
        self.leaves[nt as usize * 32] = value;
        batch.tail = nt;
        batch.len += 1;
    }
    fn set_mut(&mut self, batch: &mut VecBatch, idx: u32, value: u64) -> bool {
        if idx >= batch.len {
            return false;
        }
        if idx >= tail_offset(batch.len) {
            let ti = batch.tail as usize;
            if self.leaf_owner[ti] != batch.tx || self.leaf_rc[ti] != 1 {
                let nt = self.clone_leaf(batch.tail, batch.tx);
                self.release_leaf(batch.tail);
                batch.tail = nt;
            }
            self.leaves[batch.tail as usize * 32 + (idx & 31) as usize] = value;
            return true;
        }
        batch.root = self.ensure_editable_branch(batch.root, batch.shift, batch.tx);
        let mut cur = batch.root;
        let mut level = batch.shift;
        loop {
            let slot = ((idx >> level) & 31) as usize;
            let base = cur as usize * 32;
            let ch = self.branches[base + slot];
            if level == 5 {
                let ci = ch as usize;
                if self.leaf_owner[ci] != batch.tx || self.leaf_rc[ci] != 1 {
                    let nl = self.clone_leaf(ch, batch.tx);
                    self.branches[base + slot] = nl;
                    self.release_leaf(ch);
                    self.leaves[nl as usize * 32 + (idx & 31) as usize] = value;
                } else {
                    self.leaves[ci * 32 + (idx & 31) as usize] = value;
                }
                return true;
            }
            let next_br = self.ensure_editable_branch(ch, level - 5, batch.tx);
            self.branches[base + slot] = next_br;
            cur = next_br;
            level -= 5;
        }
    }
    fn get_leaf_at(&self, root: u32, shift: u32, idx: u32) -> u32 {
        let mut cur = root;
        let mut level = shift;
        loop {
            let slot = ((idx >> level) & 31) as usize;
            let ch = self.branches[cur as usize * 32 + slot];
            if level == 5 {
                return ch;
            }
            cur = ch;
            level -= 5;
        }
    }
    fn pop_tail(&mut self, level: u32, parent0: u32, leaf_idx: u32, tx: u32) -> u32 {
        let parent = self.ensure_editable_branch(parent0, level, tx);
        let slot = ((leaf_idx >> level) & 31) as usize;
        let base = parent as usize * 32;
        if level == 5 {
            let old_leaf = self.branches[base + slot];
            self.branches[base + slot] = NONE_U32;
            self.release_leaf(old_leaf);
        } else {
            let child = self.branches[base + slot];
            let next_child = self.pop_tail(level - 5, child, leaf_idx, tx);
            self.branches[base + slot] = next_child;
        }
        if slot == 0 && self.branches[base] == NONE_U32 {
            self.release_branch(parent, level);
            return NONE_U32;
        }
        parent
    }
    fn pop_mut(&mut self, batch: &mut VecBatch) -> Option<u64> {
        if batch.len == 0 {
            return None;
        }
        if batch.len == 1 {
            let val = self.leaves[batch.tail as usize * 32];
            self.release_leaf(batch.tail);
            batch.tail = NONE_U32;
            batch.root = NONE_U32;
            batch.len = 0;
            batch.shift = 5;
            return Some(val);
        }
        let tail_len = batch.len - tail_offset(batch.len);
        let val = self.leaves[batch.tail as usize * 32 + (tail_len - 1) as usize];
        if tail_len > 1 {
            batch.len -= 1;
            return Some(val);
        }
        self.release_leaf(batch.tail);
        let new_tail_idx = batch.len - 2;
        let new_tail = self.get_leaf_at(batch.root, batch.shift, new_tail_idx);
        self.leaf_rc[new_tail as usize] += 1;
        let mut new_root = self.pop_tail(batch.shift, batch.root, new_tail_idx, batch.tx);
        let mut new_shift = batch.shift;
        while new_shift > 5
            && new_root != NONE_U32
            && self.branches[new_root as usize * 32 + 1] == NONE_U32
        {
            let child = self.branches[new_root as usize * 32];
            self.branch_rc[child as usize] += 1;
            self.release_branch(new_root, new_shift);
            new_root = child;
            new_shift -= 5;
        }
        batch.root = new_root;
        batch.tail = new_tail;
        batch.shift = new_shift;
        batch.len -= 1;
        Some(val)
    }
    fn set(&mut self, snap: VecSnap, idx: u32, value: u64) -> VecSnap {
        let mut batch = self.begin_batch(snap);
        let _ = self.set_mut(&mut batch, idx, value);
        self.commit_batch(batch)
    }
    fn push(&mut self, snap: VecSnap, value: u64) -> VecSnap {
        let mut batch = self.begin_batch(snap);
        self.push_mut(&mut batch, value);
        self.commit_batch(batch)
    }
    fn pop(&mut self, snap: VecSnap) -> (VecSnap, Option<u64>) {
        let mut batch = self.begin_batch(snap);
        let v = self.pop_mut(&mut batch);
        (self.commit_batch(batch), v)
    }
}

pub fn row_persistent_vec_trie() -> u64 {
    const BASE_COUNT: u64 = 32768;
    const SET_COUNT: u64 = 1000;
    const PP_COUNT: u64 = 500;
    const READ_COUNT: u64 = 4000;
    let mut pool = VecTriePool::new();
    let mut batch0 = pool.begin_batch(pool.empty_snap);
    for i in 0..BASE_COUNT {
        pool.push_mut(&mut batch0, mix(i + 202));
    }
    let base_snap = pool.commit_batch(batch0);

    let mut snaps = Vec::with_capacity((SET_COUNT + PP_COUNT) as usize);
    let mut acc = fold(FNV_INIT, base_snap.len as u64);
    let mut cur = base_snap;
    for i in 0..SET_COUNT {
        let idx = (mix(i.wrapping_add(0x9e3779b97f4a7c15)) % BASE_COUNT) as u32;
        let next = pool.set(cur, idx, mix(i + 50000));
        acc = fold(acc, next.len as u64);
        snaps.push(next);
        cur = next;
    }
    for i in 0..PP_COUNT {
        if (i & 1) == 0 {
            let next = pool.push(cur, mix(i + 60000));
            acc = fold(acc, next.len as u64);
            snaps.push(next);
            cur = next;
        } else {
            let (next, val) = pool.pop(cur);
            acc = fold(acc, next.len as u64);
            acc = fold(acc, val.unwrap_or(0));
            snaps.push(next);
            cur = next;
        }
    }
    for q in 0..READ_COUNT {
        let idx = (mix(q.wrapping_add(0x2545f4914f6cdd1d)) % BASE_COUNT) as u32;
        acc = fold(acc, pool.get(base_snap, idx).unwrap_or(0));
        acc = fold(acc, pool.get(cur, idx).unwrap_or(0));
    }
    for s in snaps {
        pool.release_snap(s);
    }
    pool.release_snap(base_snap);
    acc = fold(acc, pool.live_branches);
    fold(acc, pool.live_leaves)
}

#[derive(Clone, Copy)]
struct StackSnap {
    head: u32,
    len: u32,
}

struct StackPool {
    values: Vec<u64>,
    nexts: Vec<u32>,
    rc: Vec<u32>,
    free_nodes: Vec<u32>,
    live_nodes: u64,
    empty_snap: StackSnap,
}

impl StackPool {
    fn new() -> Self {
        Self {
            values: Vec::new(),
            nexts: Vec::new(),
            rc: Vec::new(),
            free_nodes: Vec::new(),
            live_nodes: 0,
            empty_snap: StackSnap {
                head: NONE_U32,
                len: 0,
            },
        }
    }
    fn release_snap(&mut self, snap: StackSnap) {
        let mut cur = snap.head;
        while cur != NONE_U32 {
            let ci = cur as usize;
            let rc = self.rc[ci];
            if rc == 0 {
                break;
            }
            self.rc[ci] = rc - 1;
            if rc != 1 {
                break;
            }
            let nxt = self.nexts[ci];
            self.values[ci] = 0;
            self.nexts[ci] = NONE_U32;
            self.free_nodes.push(cur);
            self.live_nodes -= 1;
            cur = nxt;
        }
    }
    fn push(&mut self, snap: StackSnap, value: u64) -> StackSnap {
        if snap.head != NONE_U32 {
            self.rc[snap.head as usize] += 1;
        }
        self.live_nodes += 1;
        let id = if let Some(recycled) = self.free_nodes.pop() {
            let ri = recycled as usize;
            self.values[ri] = value;
            self.nexts[ri] = snap.head;
            self.rc[ri] = 1;
            recycled
        } else {
            let idx = self.rc.len() as u32;
            self.values.push(value);
            self.nexts.push(snap.head);
            self.rc.push(1);
            idx
        };
        StackSnap {
            head: id,
            len: snap.len + 1,
        }
    }
    fn pop(&mut self, snap: StackSnap) -> (StackSnap, Option<u64>) {
        if snap.head == NONE_U32 {
            return (self.empty_snap, None);
        }
        let ci = snap.head as usize;
        let val = self.values[ci];
        let nxt = self.nexts[ci];
        if nxt != NONE_U32 {
            self.rc[nxt as usize] += 1;
        }
        (
            StackSnap {
                head: nxt,
                len: snap.len - 1,
            },
            Some(val),
        )
    }
}

pub fn row_persistent_stack_share() -> u64 {
    const BASE_DEPTH: u64 = 4096;
    const FORK_COUNT: u64 = 512;
    const PUSH_COUNT: u64 = 32;
    const POP_COUNT: u64 = 16;
    let mut pool = StackPool::new();
    let mut base = pool.empty_snap;
    for i in 0..BASE_DEPTH {
        let prev = base;
        base = pool.push(prev, mix(i + 303));
        pool.release_snap(prev);
    }
    let mut acc = fold(FNV_INIT, base.len as u64);
    for f in 0..FORK_COUNT {
        let mut cur = base;
        for p in 0..PUSH_COUNT {
            let prev = cur;
            cur = pool.push(prev, mix(f.wrapping_mul(64) + p + 10000));
            if p != 0 {
                pool.release_snap(prev);
            }
        }
        for _ in 0..POP_COUNT {
            let prev = cur;
            let (next, val) = pool.pop(prev);
            pool.release_snap(prev);
            acc = fold(acc, val.unwrap_or(0));
            cur = next;
        }
        acc = fold(acc, cur.len as u64);
        pool.release_snap(cur);
    }
    pool.release_snap(base);
    fold(acc, pool.live_nodes)
}

struct HistoryVecSnap {
    past: Vec<VecSnap>,
    head: u32,
    count: u32,
    max_history: u32,
    present: VecSnap,
    future: Vec<VecSnap>,
}

impl HistoryVecSnap {
    fn new(initial: VecSnap, max_history: u32) -> Self {
        Self {
            past: vec![initial; max_history as usize],
            head: 0,
            count: 0,
            max_history,
            present: initial,
            future: Vec::new(),
        }
    }
    fn commit(&mut self, next: VecSnap, evicted: &mut Vec<VecSnap>) {
        evicted.clear();
        evicted.extend(self.future.drain(..));
        if self.count < self.max_history {
            let idx = ((self.head + self.count) % self.max_history) as usize;
            self.past[idx] = self.present;
            self.count += 1;
        } else {
            evicted.push(self.past[self.head as usize]);
            self.past[self.head as usize] = self.present;
            self.head = (self.head + 1) % self.max_history;
        }
        self.present = next;
    }
    fn undo(&mut self) -> bool {
        if self.count == 0 {
            return false;
        }
        self.future.push(self.present);
        self.count -= 1;
        let idx = ((self.head + self.count) % self.max_history) as usize;
        self.present = self.past[idx];
        true
    }
    fn redo(&mut self) -> bool {
        let fs = match self.future.pop() {
            Some(s) => s,
            None => return false,
        };
        let idx = ((self.head + self.count) % self.max_history) as usize;
        self.past[idx] = self.present;
        self.count += 1;
        self.present = fs;
        true
    }
    fn timeline_length(&self) -> u32 {
        self.count + self.future.len() as u32 + 1
    }
    fn jump_to(&mut self, target: u32) -> bool {
        if target >= self.timeline_length() {
            return false;
        }
        while self.count > target {
            self.undo();
        }
        while self.count < target {
            self.redo();
        }
        true
    }
    fn clear_history(&mut self, dropped: &mut Vec<VecSnap>) {
        dropped.clear();
        for i in 0..self.count {
            let idx = ((self.head + i) % self.max_history) as usize;
            dropped.push(self.past[idx]);
        }
        dropped.extend(self.future.drain(..));
        self.head = 0;
        self.count = 0;
    }
}

pub fn row_history_time_travel() -> u64 {
    const BASE_LEN: u64 = 128;
    const STEP_COUNT: u64 = 2000;
    let mut pool = VecTriePool::new();
    let mut batch0 = pool.begin_batch(pool.empty_snap);
    for i in 0..BASE_LEN {
        pool.push_mut(&mut batch0, mix(i + 404));
    }
    let base_snap = pool.commit_batch(batch0);
    let mut hist = HistoryVecSnap::new(base_snap, 64);
    let mut evicted = Vec::new();
    let mut acc = FNV_INIT;

    for step in 0..STEP_COUNT {
        let phase = step & 63;
        if phase == 16 {
            let did_u = hist.undo();
            acc = fold(acc, if did_u { 1 } else { 0 });
        } else if phase == 17 {
            let did_r = hist.redo();
            acc = fold(acc, if did_r { 1 } else { 0 });
        } else if phase == 48 {
            let tl = hist.timeline_length();
            if tl != 0 {
                let target = (mix(step) % (tl as u64)) as u32;
                let did_j = hist.jump_to(target);
                acc = fold(acc, if did_j { 1 } else { 0 });
            }
        } else {
            let cur_present = hist.present;
            let cur_len = cur_present.len as u64;
            let mut b = pool.begin_batch(cur_present);
            let i0 = (mix((step * 4) + 1) % cur_len) as u32;
            let i1 = (mix((step * 4) + 2) % cur_len) as u32;
            let i2 = (mix((step * 4) + 3) % cur_len) as u32;
            let ok0 = pool.set_mut(&mut b, i0, mix((step * 4) + 1001));
            let ok1 = pool.set_mut(&mut b, i1, mix((step * 4) + 1002));
            let ok2 = pool.set_mut(&mut b, i2, mix((step * 4) + 1003));
            pool.push_mut(&mut b, mix((step * 4) + 1004));
            let next_snap = pool.commit_batch(b);
            hist.commit(next_snap, &mut evicted);
            for &es in &evicted {
                pool.release_snap(es);
            }
            let ok_bits = (ok0 as u64) + ((ok1 as u64) << 1) + ((ok2 as u64) << 2);
            acc = fold(acc, ok_bits);
        }
        let now_present = hist.present;
        let probe_idx = (mix(step.wrapping_add(0x9e3779b97f4a7c15)) % now_present.len as u64) as u32;
        let sample = pool.get(now_present, probe_idx);
        acc = fold(acc, now_present.len as u64);
        acc = fold(acc, sample.unwrap_or(0));
    }

    hist.clear_history(&mut evicted);
    for &es in &evicted {
        pool.release_snap(es);
    }
    pool.release_snap(hist.present);
    acc = fold(acc, pool.live_branches);
    fold(acc, pool.live_leaves)
}
