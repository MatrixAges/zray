mod kit2;
mod kit3;
mod kit4;
mod kit5;

use std::collections::HashMap;
use std::env;
use std::time::Instant;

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

#[derive(Clone, Copy)]
struct LinkNode {
    prev: u32,
    next: u32,
    active: bool,
}

struct LinkedList<T> {
    nodes: Vec<LinkNode>,
    values: Vec<Option<T>>,
    free: Vec<u32>,
    head: u32,
    tail: u32,
    count: u64,
}

impl<T> LinkedList<T> {
    fn new() -> Self {
        Self {
            nodes: Vec::new(),
            values: Vec::new(),
            free: Vec::new(),
            head: NONE_U32,
            tail: NONE_U32,
            count: 0,
        }
    }

    fn alloc_slot(&mut self, value: T) -> u32 {
        if let Some(slot) = self.free.pop() {
            self.nodes[slot as usize] = LinkNode {
                prev: NONE_U32,
                next: NONE_U32,
                active: true,
            };
            self.values[slot as usize] = Some(value);
            return slot;
        }
        let slot = self.nodes.len() as u32;
        self.nodes.push(LinkNode {
            prev: NONE_U32,
            next: NONE_U32,
            active: true,
        });
        self.values.push(Some(value));
        slot
    }

    fn unlink(&mut self, slot: u32) {
        let node = self.nodes[slot as usize];
        if node.prev == NONE_U32 {
            self.head = node.next;
        } else {
            self.nodes[node.prev as usize].next = node.next;
        }
        if node.next == NONE_U32 {
            self.tail = node.prev;
        } else {
            self.nodes[node.next as usize].prev = node.prev;
        }
        self.nodes[slot as usize].prev = NONE_U32;
        self.nodes[slot as usize].next = NONE_U32;
    }

    fn link_head(&mut self, slot: u32) {
        let old_head = self.head;
        self.nodes[slot as usize].prev = NONE_U32;
        self.nodes[slot as usize].next = old_head;
        if old_head == NONE_U32 {
            self.tail = slot;
        } else {
            self.nodes[old_head as usize].prev = slot;
        }
        self.head = slot;
    }

    fn link_tail(&mut self, slot: u32) {
        let old_tail = self.tail;
        self.nodes[slot as usize].prev = old_tail;
        self.nodes[slot as usize].next = NONE_U32;
        if old_tail == NONE_U32 {
            self.head = slot;
        } else {
            self.nodes[old_tail as usize].next = slot;
        }
        self.tail = slot;
    }

    fn push_back(&mut self, value: T) -> u32 {
        let slot = self.alloc_slot(value);
        self.link_tail(slot);
        self.count += 1;
        slot
    }

    fn push_front(&mut self, value: T) -> u32 {
        let slot = self.alloc_slot(value);
        self.link_head(slot);
        self.count += 1;
        slot
    }

    fn move_to_front(&mut self, slot: u32) {
        if (slot as usize) >= self.nodes.len() || !self.nodes[slot as usize].active {
            return;
        }
        if self.head == slot {
            return;
        }
        self.unlink(slot);
        self.link_head(slot);
    }

    fn remove(&mut self, slot: u32) -> Option<T> {
        if (slot as usize) >= self.nodes.len() || !self.nodes[slot as usize].active {
            return None;
        }
        self.unlink(slot);
        let value = self.values[slot as usize].take();
        self.nodes[slot as usize].active = false;
        self.free.push(slot);
        self.count -= 1;
        value
    }
}

struct Deque<T> {
    items: Vec<Option<T>>,
    head: usize,
    count: usize,
}

impl<T> Deque<T> {
    fn new() -> Self {
        Self {
            items: Vec::new(),
            head: 0,
            count: 0,
        }
    }

    fn ensure_capacity(&mut self) {
        if self.count < self.items.len() {
            return;
        }
        let new_cap = if self.items.is_empty() {
            8
        } else {
            self.items.len() * 2
        };
        let mut new_items: Vec<Option<T>> = Vec::with_capacity(new_cap);
        new_items.resize_with(new_cap, || None);
        if !self.items.is_empty() {
            let mask = self.items.len() - 1;
            for i in 0..self.count {
                new_items[i] = self.items[(self.head + i) & mask].take();
            }
        }
        self.items = new_items;
        self.head = 0;
    }

    fn push_back(&mut self, value: T) {
        self.ensure_capacity();
        let mask = self.items.len() - 1;
        let idx = (self.head + self.count) & mask;
        self.items[idx] = Some(value);
        self.count += 1;
    }

    fn push_front(&mut self, value: T) {
        self.ensure_capacity();
        let mask = self.items.len() - 1;
        self.head = self.head.wrapping_sub(1) & mask;
        self.items[self.head] = Some(value);
        self.count += 1;
    }

    fn pop_front(&mut self) -> Option<T> {
        if self.count == 0 {
            return None;
        }
        let mask = self.items.len() - 1;
        let value = self.items[self.head].take();
        self.head = (self.head + 1) & mask;
        self.count -= 1;
        value
    }

    fn pop_back(&mut self) -> Option<T> {
        if self.count == 0 {
            return None;
        }
        let mask = self.items.len() - 1;
        self.count -= 1;
        let idx = (self.head + self.count) & mask;
        self.items[idx].take()
    }

    fn get(&self, idx: usize) -> Option<&T> {
        if idx >= self.count {
            return None;
        }
        let mask = self.items.len() - 1;
        self.items[(self.head + idx) & mask].as_ref()
    }
}

#[derive(Clone, Copy)]
struct LruNode {
    prev: u32,
    next: u32,
    entry_bytes: u64,
    active: bool,
}

struct LruCache<K, V> {
    index: HashMap<K, u32>,
    nodes: Vec<LruNode>,
    keys: Vec<Option<K>>,
    values: Vec<Option<V>>,
    free: Vec<u32>,
    head: u32,
    tail: u32,
    count: u64,
    bytes: u64,
    max_entries: u64,
    max_bytes: u64,
    evictions: u64,
}

impl<K: Copy + Eq + std::hash::Hash, V: Copy> LruCache<K, V> {
    fn new(max_entries: u64, max_bytes: u64) -> Self {
        Self {
            index: HashMap::new(),
            nodes: Vec::new(),
            keys: Vec::new(),
            values: Vec::new(),
            free: Vec::new(),
            head: NONE_U32,
            tail: NONE_U32,
            count: 0,
            bytes: 0,
            max_entries,
            max_bytes,
            evictions: 0,
        }
    }

    fn unlink(&mut self, slot: u32) {
        let node = self.nodes[slot as usize];
        if node.prev == NONE_U32 {
            self.head = node.next;
        } else {
            self.nodes[node.prev as usize].next = node.next;
        }
        if node.next == NONE_U32 {
            self.tail = node.prev;
        } else {
            self.nodes[node.next as usize].prev = node.prev;
        }
        self.nodes[slot as usize].prev = NONE_U32;
        self.nodes[slot as usize].next = NONE_U32;
    }

    fn link_head(&mut self, slot: u32) {
        let old_head = self.head;
        self.nodes[slot as usize].prev = NONE_U32;
        self.nodes[slot as usize].next = old_head;
        if old_head == NONE_U32 {
            self.tail = slot;
        } else {
            self.nodes[old_head as usize].prev = slot;
        }
        self.head = slot;
    }

    fn get(&mut self, key: K) -> Option<V> {
        let slot = *self.index.get(&key)?;
        if self.head != slot {
            self.unlink(slot);
            self.link_head(slot);
        }
        self.values[slot as usize]
    }

    fn evict_excess(&mut self) {
        while self.tail != NONE_U32
            && (self.count > self.max_entries || self.bytes > self.max_bytes)
        {
            let ev_slot = self.tail;
            let ev_key = self.keys[ev_slot as usize].take().unwrap();
            self.unlink(ev_slot);
            self.bytes -= self.nodes[ev_slot as usize].entry_bytes;
            self.nodes[ev_slot as usize].entry_bytes = 0;
            self.nodes[ev_slot as usize].active = false;
            self.values[ev_slot as usize] = None;
            self.index.remove(&ev_key);
            self.free.push(ev_slot);
            self.count -= 1;
            self.evictions += 1;
        }
    }

    fn put(&mut self, key: K, value: V, entry_bytes: u64) -> bool {
        if let Some(&slot) = self.index.get(&key) {
            self.bytes = self.bytes - self.nodes[slot as usize].entry_bytes + entry_bytes;
            self.nodes[slot as usize].entry_bytes = entry_bytes;
            self.values[slot as usize] = Some(value);
            if self.head != slot {
                self.unlink(slot);
                self.link_head(slot);
            }
            self.evict_excess();
            return true;
        }
        let slot = if let Some(reused) = self.free.pop() {
            self.nodes[reused as usize] = LruNode {
                prev: NONE_U32,
                next: NONE_U32,
                entry_bytes,
                active: true,
            };
            self.keys[reused as usize] = Some(key);
            self.values[reused as usize] = Some(value);
            reused
        } else {
            let idx = self.nodes.len() as u32;
            self.nodes.push(LruNode {
                prev: NONE_U32,
                next: NONE_U32,
                entry_bytes,
                active: true,
            });
            self.keys.push(Some(key));
            self.values.push(Some(value));
            idx
        };
        self.index.insert(key, slot);
        self.link_head(slot);
        self.count += 1;
        self.bytes += entry_bytes;
        self.evict_excess();
        false
    }
}

#[derive(Clone, Copy)]
struct HeapEntry {
    priority: f64,
    slot: u32,
}

struct HeapPopItem<T> {
    slot: u32,
    value: T,
}

#[inline(always)]
fn heap_less(a: HeapEntry, b: HeapEntry) -> bool {
    if a.priority != b.priority {
        a.priority < b.priority
    } else {
        a.slot < b.slot
    }
}

struct MinHeap<T> {
    entries: Vec<HeapEntry>,
    pos_by_slot: Vec<u32>,
    values: Vec<Option<T>>,
    free: Vec<u32>,
}

impl<T> MinHeap<T> {
    fn new() -> Self {
        Self {
            entries: Vec::new(),
            pos_by_slot: Vec::new(),
            values: Vec::new(),
            free: Vec::new(),
        }
    }

    fn sift_up(&mut self, start: usize) {
        let mut pos = start;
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

    fn sift_down(&mut self, start: usize) {
        let len = self.entries.len();
        let mut pos = start;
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

    fn push(&mut self, priority: f64, value: T) -> u32 {
        let slot = if let Some(reused) = self.free.pop() {
            self.values[reused as usize] = Some(value);
            reused
        } else {
            let idx = self.values.len() as u32;
            self.values.push(Some(value));
            self.pos_by_slot.push(NONE_U32);
            idx
        };
        let pos = self.entries.len();
        self.entries.push(HeapEntry { priority, slot });
        self.pos_by_slot[slot as usize] = pos as u32;
        self.sift_up(pos);
        slot
    }

    fn pop(&mut self) -> Option<HeapPopItem<T>> {
        if self.entries.is_empty() {
            return None;
        }
        let root = self.entries[0];
        let value = self.values[root.slot as usize].take().unwrap();
        self.pos_by_slot[root.slot as usize] = NONE_U32;
        self.free.push(root.slot);
        let last = self.entries.pop().unwrap();
        if !self.entries.is_empty() {
            self.entries[0] = last;
            self.pos_by_slot[last.slot as usize] = 0;
            self.sift_down(0);
        }
        Some(HeapPopItem {
            slot: root.slot,
            value,
        })
    }

    fn update_priority(&mut self, slot: u32, new_priority: f64) {
        if (slot as usize) >= self.pos_by_slot.len() {
            return;
        }
        let pos = self.pos_by_slot[slot as usize];
        if pos == NONE_U32 {
            return;
        }
        let old_priority = self.entries[pos as usize].priority;
        self.entries[pos as usize].priority = new_priority;
        if new_priority < old_priority {
            self.sift_up(pos as usize);
        } else if new_priority > old_priority {
            self.sift_down(pos as usize);
        }
    }
}

fn row_linked_list_churn() -> u64 {
    const N_OPS: u64 = 120000;
    const SLOTS_CAP: usize = 1024;
    let mut active_slots: Vec<u32> = Vec::new();
    let mut list: LinkedList<u64> = LinkedList::new();
    let mut acc = FNV_INIT;

    for i in 0..N_OPS {
        let r = mix(i.wrapping_add(0x9e3779b97f4a7c15));
        let op = r & 3;
        if active_slots.len() < 256 || (op < 2 && active_slots.len() < SLOTS_CAP) {
            let val = r >> 8;
            let slot = if (r & 1) == 0 {
                list.push_back(val)
            } else {
                list.push_front(val)
            };
            active_slots.push(slot);
            acc = fold(acc, slot as u64);
        } else if op == 2 {
            let idx = ((r >> 16) as usize) % active_slots.len();
            let slot = active_slots[idx];
            list.move_to_front(slot);
            acc = fold(acc, slot as u64);
        } else {
            let idx = ((r >> 16) as usize) % active_slots.len();
            let slot = active_slots[idx];
            let last = active_slots[active_slots.len() - 1];
            active_slots[idx] = last;
            active_slots.pop();
            let removed = list.remove(slot).unwrap_or(0);
            acc = fold(acc, removed);
        }
    }

    let mut cur = list.head;
    while cur != NONE_U32 {
        if let Some(v) = list.values[cur as usize] {
            acc = fold(acc, v);
        }
        cur = list.nodes[cur as usize].next;
    }
    fold(acc, list.count)
}

fn row_deque_window() -> u64 {
    const N_OPS: u64 = 200000;
    const WIN: usize = 512;
    let mut dq: Deque<u64> = Deque::new();
    let mut acc = FNV_INIT;

    for i in 0..N_OPS {
        let r = mix(i.wrapping_add(0x517cc1b727220a95));
        if dq.count < WIN {
            if (r & 1) == 0 {
                dq.push_back(r);
            } else {
                dq.push_front(r);
            }
        } else {
            let popped = if (r & 2) == 0 {
                dq.pop_front()
            } else {
                dq.pop_back()
            };
            acc = fold(acc, popped.unwrap_or(0));
            if (r & 1) == 0 {
                dq.push_back(r);
            } else {
                dq.push_front(r);
            }
        }
        if (i & 15) == 0 && dq.count > 0 {
            let idx = ((r >> 20) as usize) % dq.count;
            acc = fold(acc, dq.get(idx).copied().unwrap_or(0));
        }
    }

    for idx in 0..dq.count {
        if let Some(&v) = dq.get(idx) {
            acc = fold(acc, v);
        }
    }
    fold(acc, dq.count as u64)
}

fn row_lru_dual_bound() -> u64 {
    const N_OPS: u64 = 120000;
    let mut cache: LruCache<u64, u64> = LruCache::new(1024, 16384);
    let mut acc = FNV_INIT;

    for i in 0..N_OPS {
        let r = mix(i.wrapping_add(0x2545f4914f6cdd1d));
        let key = if (r % 10) < 7 {
            r & 511
        } else {
            (r >> 12) & 4095
        };
        if (r & 3) == 0 {
            let eb = 8 + ((r >> 24) & 31);
            let replaced = cache.put(key, r, eb);
            acc = fold(acc, if replaced { 1 } else { 0 });
        } else if let Some(hit) = cache.get(key) {
            acc = fold(acc, hit);
        } else {
            let eb = 8 + ((r >> 24) & 31);
            let _ = cache.put(key, r ^ key, eb);
            acc = fold(acc, key);
        }
    }

    let mut cur = cache.head;
    while cur != NONE_U32 {
        let k = cache.keys[cur as usize].unwrap();
        let v = cache.values[cur as usize].unwrap();
        acc = fold(acc, k ^ v);
        cur = cache.nodes[cur as usize].next;
    }
    acc = fold(acc, cache.count);
    acc = fold(acc, cache.bytes);
    fold(acc, cache.evictions)
}

fn row_heap_d4_update() -> u64 {
    const N_ITEMS: usize = 4096;
    const N_UPDATES: u64 = 120000;
    let mut heap: MinHeap<u64> = MinHeap::new();
    let mut slots: Vec<u32> = Vec::with_capacity(N_ITEMS);
    let mut acc = FNV_INIT;

    for i in 0..(N_ITEMS as u64) {
        let r = mix(i.wrapping_add(0x94d049bb133111eb));
        let prio = (r & 1048575) as f64;
        let slot = heap.push(prio, r);
        slots.push(slot);
    }

    for i in 0..N_UPDATES {
        let r = mix(i.wrapping_add(0xbf58476d1ce4e5b9));
        let idx = ((r >> 16) as usize) % N_ITEMS;
        let new_prio = (r & 1048575) as f64;
        heap.update_priority(slots[idx], new_prio);
        if (i & 31) == 0 {
            let top = heap.pop().unwrap();
            acc = fold(acc, (top.slot as u64) ^ top.value);
            let new_slot = heap.push(new_prio + 1.0, r);
            slots[idx] = new_slot;
        }
    }

    while let Some(item) = heap.pop() {
        acc = fold(acc, (item.slot as u64) ^ item.value);
    }
    acc
}

fn run_row(name: &str, f: fn() -> u64) {
    let mut ck = f();
    let mut times = [0u64; 5];
    for slot in &mut times {
        let t0 = Instant::now();
        ck = std::hint::black_box(f());
        let dt = t0.elapsed().as_nanos() as u64;
        *slot = if dt > 0 { dt } else { 1 };
    }
    times.sort_unstable();
    println!("ROW {} {} {} {}", name, ck, times[2], times[0]);
}

fn main() {
    let args: Vec<String> = env::args().collect();
    if args.len() < 2 {
        eprintln!("missing row name");
        std::process::exit(2);
    }
    match args[1].as_str() {
        "linked_list_churn" => run_row("linked_list_churn", row_linked_list_churn),
        "deque_window" => run_row("deque_window", row_deque_window),
        "lru_dual_bound" => run_row("lru_dual_bound", row_lru_dual_bound),
        "heap_d4_update" => run_row("heap_d4_update", row_heap_d4_update),
        "circular_buffer_ring" => run_row("circular_buffer_ring", kit2::row_circular_buffer_ring),
        "linked_hash_map_order" => {
            run_row("linked_hash_map_order", kit2::row_linked_hash_map_order)
        }
        "top_k_stream" => run_row("top_k_stream", kit2::row_top_k_stream),
        "multi_map_chains" => run_row("multi_map_chains", kit2::row_multi_map_chains),
        "multi_set_ops" => run_row("multi_set_ops", kit2::row_multi_set_ops),
        "bi_map_churn" => run_row("bi_map_churn", kit2::row_bi_map_churn),
        "disjoint_set_uf" => run_row("disjoint_set_uf", kit2::row_disjoint_set_uf),
        "sparse_set_ops" => run_row("sparse_set_ops", kit2::row_sparse_set_ops),
        "sparse_map_ops" => run_row("sparse_map_ops", kit2::row_sparse_map_ops),
        "bit_vector_rank_select" => {
            run_row("bit_vector_rank_select", kit2::row_bit_vector_rank_select)
        }
        "bloom_filter_blocked" => run_row("bloom_filter_blocked", kit2::row_bloom_filter_blocked),
        "ordered_map_btree" => run_row("ordered_map_btree", kit3::row_ordered_map_btree),
        "ordered_set_rank" => run_row("ordered_set_rank", kit3::row_ordered_set_rank),
        "skip_list_ordered" => run_row("skip_list_ordered", kit3::row_skip_list_ordered),
        "fenwick_prefix" => run_row("fenwick_prefix", kit3::row_fenwick_prefix),
        "segment_tree_lazy" => run_row("segment_tree_lazy", kit3::row_segment_tree_lazy),
        "matrix_ikj_mul" => run_row("matrix_ikj_mul", kit3::row_matrix_ikj_mul),
        "trie_radix_prefix" => run_row("trie_radix_prefix", kit4::row_trie_radix_prefix),
        "trie_map_lookup" => run_row("trie_map_lookup", kit4::row_trie_map_lookup),
        "suffix_array_lcp" => run_row("suffix_array_lcp", kit4::row_suffix_array_lcp),
        "inverted_index_gallop" => {
            run_row("inverted_index_gallop", kit4::row_inverted_index_gallop)
        }
        "symspell_lookup" => run_row("symspell_lookup", kit4::row_symspell_lookup),
        "fuzzy_map_myers" => run_row("fuzzy_map_myers", kit4::row_fuzzy_map_myers),
        "interval_tree_stab" => run_row("interval_tree_stab", kit4::row_interval_tree_stab),
        "kd_tree_knn" => run_row("kd_tree_knn", kit4::row_kd_tree_knn),
        "bk_tree_hamming" => run_row("bk_tree_hamming", kit4::row_bk_tree_hamming),
        "vp_tree_metric" => run_row("vp_tree_metric", kit4::row_vp_tree_metric),
        "graph_csr_algos" => run_row("graph_csr_algos", kit5::row_graph_csr_algos),
        "persistent_map_hamt" => run_row("persistent_map_hamt", kit5::row_persistent_map_hamt),
        "persistent_set_hamt" => run_row("persistent_set_hamt", kit5::row_persistent_set_hamt),
        "persistent_vec_trie" => run_row("persistent_vec_trie", kit5::row_persistent_vec_trie),
        "persistent_stack_share" => {
            run_row("persistent_stack_share", kit5::row_persistent_stack_share)
        }
        "history_time_travel" => run_row("history_time_travel", kit5::row_history_time_travel),
        other => {
            eprintln!("unknown row: {}", other);
            std::process::exit(2);
        }
    }
}
