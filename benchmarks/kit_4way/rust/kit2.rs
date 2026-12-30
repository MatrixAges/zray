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

pub fn row_circular_buffer_ring() -> u64 {
    const CAP: usize = 512;
    let mut items: Vec<Option<u64>> = vec![None; CAP];
    let mut head: usize = 0;
    let mut count: usize = 0;
    let mut acc = FNV_INIT;

    for i in 0..200_000u64 {
        let r = mix(i.wrapping_add(0x9e3779b97f4a7c15));
        if (r & 7) == 0 {
            if count > 0 {
                if let Some(popped) = items[head].take() {
                    acc = fold(acc, popped);
                }
                head = (head + 1) % CAP;
                count -= 1;
            }
        } else if count == CAP {
            if let Some(evicted) = items[head] {
                acc = fold(acc, evicted);
            }
            items[head] = Some(r);
            head = (head + 1) % CAP;
        } else {
            items[(head + count) % CAP] = Some(r);
            count += 1;
        }
        if (i & 31) == 0 && count > 0 {
            let idx = ((r >> 20) as usize) % count;
            acc = fold(acc, items[(head + idx) % CAP].unwrap_or(0));
        }
    }

    for j in 0..count {
        if let Some(v) = items[(head + j) % CAP] {
            acc = fold(acc, v);
        }
    }
    fold(acc, count as u64)
}

#[derive(Clone, Copy)]
struct LhmNode {
    prev: u32,
    next: u32,
    active: bool,
}

struct LinkedHashMapU64 {
    index: HashMap<u64, u32>,
    nodes: Vec<LhmNode>,
    keys: Vec<Option<u64>>,
    values: Vec<Option<u64>>,
    free: Vec<u32>,
    head: u32,
    tail: u32,
    count: u64,
}

impl LinkedHashMapU64 {
    fn new() -> Self {
        Self {
            index: HashMap::new(),
            nodes: Vec::new(),
            keys: Vec::new(),
            values: Vec::new(),
            free: Vec::new(),
            head: NONE_U32,
            tail: NONE_U32,
            count: 0,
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

    fn set(&mut self, key: u64, value: u64) -> Option<u64> {
        if let Some(&slot) = self.index.get(&key) {
            let old = self.values[slot as usize];
            self.values[slot as usize] = Some(value);
            return old;
        }
        let slot = if let Some(reused) = self.free.pop() {
            let idx = reused as usize;
            self.nodes[idx] = LhmNode {
                prev: NONE_U32,
                next: NONE_U32,
                active: true,
            };
            self.keys[idx] = Some(key);
            self.values[idx] = Some(value);
            reused
        } else {
            let idx = self.nodes.len() as u32;
            self.nodes.push(LhmNode {
                prev: NONE_U32,
                next: NONE_U32,
                active: true,
            });
            self.keys.push(Some(key));
            self.values.push(Some(value));
            idx
        };
        self.link_tail(slot);
        self.index.insert(key, slot);
        self.count += 1;
        None
    }

    fn delete_key(&mut self, key: u64) -> Option<u64> {
        let slot = self.index.remove(&key)?;
        let idx = slot as usize;
        let out = self.values[idx].take();
        self.unlink(slot);
        self.keys[idx] = None;
        self.nodes[idx] = LhmNode {
            prev: NONE_U32,
            next: NONE_U32,
            active: false,
        };
        self.count -= 1;
        self.free.push(slot);
        out
    }

    fn pop_slot(&mut self, slot: u32) -> Option<(u64, u64)> {
        if slot == NONE_U32 {
            return None;
        }
        let k = self.keys[slot as usize]?;
        let v = self.delete_key(k)?;
        Some((k, v))
    }
}

pub fn row_linked_hash_map_order() -> u64 {
    let mut map = LinkedHashMapU64::new();
    let mut acc = FNV_INIT;

    for i in 0..100_000u64 {
        let r = mix(i.wrapping_add(0x2545f4914f6cdd1d));
        let key = (r >> 8) & 1023;
        let op = r & 15;
        if op < 7 {
            if let Some(prev) = map.set(key, r) {
                acc = fold(acc, prev);
            }
        } else if op < 11 {
            if let Some(&slot) = map.index.get(&key) {
                if let Some(hit) = map.values[slot as usize] {
                    acc = fold(acc, hit);
                }
            }
        } else if op < 13 {
            if let Some(del) = map.delete_key(key) {
                acc = fold(acc, del);
            }
        } else if op == 13 {
            let head = map.head;
            if let Some((k, v)) = map.pop_slot(head) {
                acc = fold(acc, k ^ v);
            }
        } else {
            let tail = map.tail;
            if let Some((k, v)) = map.pop_slot(tail) {
                acc = fold(acc, k ^ v);
            }
        }
    }

    let mut cur = map.head;
    while cur != NONE_U32 {
        let idx = cur as usize;
        let k = map.keys[idx].unwrap();
        let v = map.values[idx].unwrap();
        acc = fold(acc, k ^ v);
        cur = map.nodes[idx].next;
    }
    fold(acc, map.count)
}

#[derive(Clone, Copy)]
struct TopKEntry {
    score: f64,
    seq: u64,
    slot: u32,
}

#[inline(always)]
fn tk_is_worse(a: TopKEntry, b: TopKEntry) -> bool {
    if a.score != b.score {
        a.score < b.score
    } else {
        a.seq > b.seq
    }
}

pub fn row_top_k_stream() -> u64 {
    const K: usize = 64;
    let mut entries: Vec<TopKEntry> = Vec::with_capacity(K);
    let mut values: Vec<u64> = Vec::with_capacity(K);
    let mut next_seq: u64 = 0;
    let mut accepted: u64 = 0;
    let mut acc = FNV_INIT;

    for i in 0..200_000u64 {
        let r = mix(i.wrapping_add(0x94d049bb133111eb));
        let score = ((r & 1023) + (i >> 10)) as f64;
        let seq = next_seq;
        next_seq += 1;

        if entries.len() < K {
            let mut pos = entries.len();
            let slot = values.len() as u32;
            values.push(r);
            entries.push(TopKEntry { score, seq, slot });
            while pos > 0 {
                let parent = (pos - 1) >> 1;
                if tk_is_worse(entries[pos], entries[parent]) {
                    entries.swap(pos, parent);
                    pos = parent;
                } else {
                    break;
                }
            }
            accepted += 1;
        } else if score > entries[0].score {
            let root_slot = entries[0].slot;
            entries[0] = TopKEntry {
                score,
                seq,
                slot: root_slot,
            };
            values[root_slot as usize] = r;
            let mut pos = 0usize;
            let len = entries.len();
            loop {
                let left = (pos << 1) + 1;
                if left >= len {
                    break;
                }
                let mut pick = left;
                let right = left + 1;
                if right < len && tk_is_worse(entries[right], entries[left]) {
                    pick = right;
                }
                if tk_is_worse(entries[pick], entries[pos]) {
                    entries.swap(pos, pick);
                    pos = pick;
                } else {
                    break;
                }
            }
            accepted += 1;
        }
    }

    acc = fold(acc, accepted);
    entries.sort_unstable_by(|a, b| {
        if a.score > b.score {
            std::cmp::Ordering::Less
        } else if a.score < b.score {
            std::cmp::Ordering::Greater
        } else {
            a.seq.cmp(&b.seq)
        }
    });
    for e in &entries {
        let score_u64 = e.score as u64;
        acc = fold(acc, score_u64);
        acc = fold(acc, values[e.slot as usize]);
    }
    fold(acc, entries.len() as u64)
}

#[derive(Clone, Copy)]
struct KeySpan {
    head: u32,
    tail: u32,
    count: u32,
}

pub fn row_multi_map_chains() -> u64 {
    let mut spans: HashMap<u64, KeySpan> = HashMap::new();
    let mut next_slot: Vec<u32> = Vec::new();
    let mut values: Vec<u64> = Vec::new();
    let mut free: Vec<u32> = Vec::new();
    let mut total: u64 = 0;
    let mut acc = FNV_INIT;

    for i in 0..120_000u64 {
        let r = mix(i.wrapping_add(0xbf58476d1ce4e5b9));
        let key = (r >> 8) & 1023;
        let op = r & 7;
        if op < 5 {
            let slot = if let Some(reused) = free.pop() {
                next_slot[reused as usize] = NONE_U32;
                values[reused as usize] = r;
                reused
            } else {
                let idx = next_slot.len() as u32;
                next_slot.push(NONE_U32);
                values.push(r);
                idx
            };
            if let Some(sp) = spans.get_mut(&key) {
                next_slot[sp.tail as usize] = slot;
                sp.tail = slot;
                sp.count += 1;
            } else {
                spans.insert(
                    key,
                    KeySpan {
                        head: slot,
                        tail: slot,
                        count: 1,
                    },
                );
            }
            total += 1;
        } else if op < 7 {
            let cnt = spans.get(&key).map(|sp| sp.count as u64).unwrap_or(0);
            acc = fold(acc, cnt);
        } else if let Some(sp) = spans.remove(&key) {
            let mut cur = sp.head;
            while cur != NONE_U32 {
                let idx = cur as usize;
                let nxt = next_slot[idx];
                values[idx] = 0;
                next_slot[idx] = NONE_U32;
                free.push(cur);
                cur = nxt;
            }
            total = total.saturating_sub(sp.count as u64);
            acc = fold(acc, sp.count as u64);
        } else {
            acc = fold(acc, 0);
        }
    }

    let mut k = 0u64;
    while k < 1024 {
        if let Some(sp) = spans.get(&k) {
            let mut cur = sp.head;
            while cur != NONE_U32 {
                let idx = cur as usize;
                acc = fold(acc, values[idx]);
                cur = next_slot[idx];
            }
        }
        k += 16;
    }
    fold(acc, total)
}

struct MultiSetU64 {
    counts: HashMap<u64, u64>,
    total: u64,
}

impl MultiSetU64 {
    fn new() -> Self {
        Self {
            counts: HashMap::new(),
            total: 0,
        }
    }

    fn count_of(&self, key: u64) -> u64 {
        self.counts.get(&key).copied().unwrap_or(0)
    }

    fn add_count(&mut self, key: u64, delta: u64) -> u64 {
        let cur = self.count_of(key);
        if delta == 0 {
            return cur;
        }
        let next = cur + delta;
        self.counts.insert(key, next);
        self.total += delta;
        next
    }

    fn remove_count(&mut self, key: u64, delta: u64) -> u64 {
        let cur = self.count_of(key);
        if cur == 0 || delta == 0 {
            return cur;
        }
        let rem = delta.min(cur);
        let next = cur - rem;
        if next == 0 {
            self.counts.remove(&key);
        } else {
            self.counts.insert(key, next);
        }
        self.total = self.total.saturating_sub(rem);
        next
    }
}

pub fn row_multi_set_ops() -> u64 {
    let mut a = MultiSetU64::new();
    let mut b = MultiSetU64::new();
    let mut acc = FNV_INIT;

    for i in 0..120_000u64 {
        let r = mix(i.wrapping_add(0x517cc1b727220a95));
        let key = (r >> 8) & 1023;
        let delta = 1 + ((r >> 20) & 7);
        let op = r & 7;
        if op < 3 {
            acc = fold(acc, a.add_count(key, delta));
        } else if op < 6 {
            acc = fold(acc, b.add_count(key, delta));
        } else if op == 6 {
            acc = fold(acc, a.remove_count(key, delta));
        } else {
            acc = fold(acc, b.remove_count(key, delta));
        }
    }

    let mut merged = MultiSetU64::new();
    let mut common = MultiSetU64::new();
    let mut only_a = MultiSetU64::new();

    for (&k, &av) in &a.counts {
        let bv = b.count_of(k);
        let best = av.max(bv);
        if best > 0 {
            merged.add_count(k, best);
        }
        if bv > 0 {
            common.add_count(k, av.min(bv));
        }
        if av > bv {
            only_a.add_count(k, av - bv);
        }
    }
    for (&k, &bv) in &b.counts {
        if !a.counts.contains_key(&k) && bv > 0 {
            merged.add_count(k, bv);
        }
    }

    acc = fold(acc, merged.total);
    acc = fold(acc, common.total);
    acc = fold(acc, only_a.total);

    let mut k = 0u64;
    while k < 1024 {
        acc = fold(acc, merged.count_of(k));
        acc = fold(acc, common.count_of(k));
        acc = fold(acc, only_a.count_of(k));
        k += 8;
    }
    acc
}

pub fn row_bi_map_churn() -> u64 {
    let mut forward: HashMap<u64, u64> = HashMap::new();
    let mut inverse: HashMap<u64, u64> = HashMap::new();
    let mut acc = FNV_INIT;

    for i in 0..100_000u64 {
        let r = mix(i.wrapping_add(0x2545f4914f6cdd1d));
        let left = (r >> 8) & 1023;
        let right = ((r >> 20) & 1023) + 10000;
        let op = r & 7;
        if op < 4 {
            if let Some(old_r) = forward.get(&left).copied() {
                inverse.remove(&old_r);
            }
            if let Some(old_l) = inverse.get(&right).copied() {
                forward.remove(&old_l);
            }
            forward.insert(left, right);
            inverse.insert(right, left);
        } else if op == 4 {
            if let Some(&v) = forward.get(&left) {
                acc = fold(acc, v);
            }
        } else if op == 5 {
            if let Some(&v) = inverse.get(&right) {
                acc = fold(acc, v);
            }
        } else if op == 6 {
            if let Some(v) = forward.remove(&left) {
                inverse.remove(&v);
                acc = fold(acc, v);
            }
        } else if let Some(v) = inverse.remove(&right) {
            forward.remove(&v);
            acc = fold(acc, v);
        }
    }

    let mut live = 0u64;
    for k in 0..1024u64 {
        if let Some(&v) = forward.get(&k) {
            live += 1;
            acc = fold(acc, (k << 16) ^ v);
        }
    }
    acc = fold(acc, forward.len() as u64);
    acc = fold(acc, inverse.len() as u64);
    fold(acc, live)
}

#[inline(always)]
fn ds_find(parent: &mut [u32], x: u32) -> u32 {
    let mut cur = x;
    while parent[cur as usize] != cur {
        let p = parent[cur as usize];
        let gp = parent[p as usize];
        parent[cur as usize] = gp;
        cur = gp;
    }
    cur
}

pub fn row_disjoint_set_uf() -> u64 {
    const N: usize = 16384;
    let mut parent: Vec<u32> = (0..(N as u32)).collect();
    let mut sizes: Vec<u32> = vec![1u32; N];
    let mut merges = 0u64;
    let mut acc = FNV_INIT;

    for i in 0..200_000u64 {
        let r = mix(i.wrapping_add(0x9e3779b97f4a7c15));
        let a = (r & 16383) as u32;
        let b = ((r >> 16) & 16383) as u32;
        let op = (r >> 32) & 15;
        if op == 0 {
            let ra = ds_find(&mut parent, a);
            let rb = ds_find(&mut parent, b);
            if ra != rb {
                if sizes[ra as usize] < sizes[rb as usize] {
                    parent[ra as usize] = rb;
                    sizes[rb as usize] += sizes[ra as usize];
                } else {
                    parent[rb as usize] = ra;
                    sizes[ra as usize] += sizes[rb as usize];
                }
                merges += 1;
            }
        } else if op < 9 {
            if ds_find(&mut parent, a) == ds_find(&mut parent, b) {
                acc = fold(acc, a as u64);
            }
        } else {
            let ra = ds_find(&mut parent, a);
            acc = fold(acc, sizes[ra as usize] as u64);
        }
    }

    acc = fold(acc, merges);
    let mut roots = 0u64;
    for x in 0..(N as u32) {
        if ds_find(&mut parent, x) == x {
            let ra = ds_find(&mut parent, x);
            roots += 1;
            acc = fold(acc, sizes[ra as usize] as u64);
        }
    }
    fold(acc, roots)
}

pub fn row_sparse_set_ops() -> u64 {
    const CAP: usize = 8192;
    let mut dense = vec![0u32; CAP];
    let mut sparse = vec![NONE_U32; CAP];
    let mut count = 0usize;
    let mut cursor = 0usize;
    let mut acc = FNV_INIT;

    for i in 0..200_000u64 {
        let r = mix(i.wrapping_add(0x94d049bb133111eb));
        let val = ((r >> 8) & 8191) as u32;
        if (i & 16383) == 0 && i != 0 {
            count = 0;
            cursor = 0;
            acc = fold(acc, i);
        } else {
            let op = r & 7;
            let pos = sparse[val as usize] as usize;
            let present = pos < count && dense[pos] == val;
            if op < 4 {
                if !present {
                    dense[count] = val;
                    sparse[val as usize] = count as u32;
                    count += 1;
                    acc = fold(acc, val as u64);
                }
            } else if op < 6 {
                if present {
                    acc = fold(acc, val as u64);
                }
            } else if op == 6 {
                if present {
                    let last_pos = count - 1;
                    let last_val = dense[last_pos];
                    dense[pos] = last_val;
                    sparse[last_val as usize] = pos as u32;
                    count = last_pos;
                    if cursor > count {
                        cursor = count;
                    }
                    acc = fold(acc, val as u64);
                }
            } else if cursor < count {
                acc = fold(acc, dense[cursor] as u64);
                cursor += 1;
            }
        }
    }

    for &v in &dense[..count] {
        acc = fold(acc, v as u64);
    }
    fold(acc, count as u64)
}

pub fn row_sparse_map_ops() -> u64 {
    const CAP: usize = 8192;
    let mut dense = vec![0u32; CAP];
    let mut sparse = vec![NONE_U32; CAP];
    let mut values: Vec<Option<u64>> = vec![None; CAP];
    let mut count = 0usize;
    let mut acc = FNV_INIT;

    for i in 0..200_000u64 {
        let r = mix(i.wrapping_add(0xbf58476d1ce4e5b9));
        let key = ((r >> 8) & 8191) as u32;
        if (i & 16383) == 0 && i != 0 {
            for slot in &mut values[..count] {
                *slot = None;
            }
            count = 0;
            acc = fold(acc, i);
        } else {
            let op = r & 7;
            let pos = sparse[key as usize] as usize;
            let present = pos < count && dense[pos] == key;
            if op < 4 {
                if present {
                    values[pos] = Some(r);
                    acc = fold(acc, key as u64);
                } else {
                    dense[count] = key;
                    sparse[key as usize] = count as u32;
                    values[count] = Some(r);
                    count += 1;
                }
            } else if op < 7 {
                if present {
                    if let Some(v) = values[pos] {
                        acc = fold(acc, v);
                    }
                }
            } else if present {
                let rem = values[pos];
                let last_pos = count - 1;
                if pos != last_pos {
                    let last_key = dense[last_pos];
                    dense[pos] = last_key;
                    sparse[last_key as usize] = pos as u32;
                    values[pos] = values[last_pos];
                }
                values[last_pos] = None;
                count = last_pos;
                if let Some(v) = rem {
                    acc = fold(acc, v);
                }
            }
        }
    }

    for j in 0..count {
        if let Some(v) = values[j] {
            acc = fold(acc, (dense[j] as u64) ^ v);
        }
    }
    fold(acc, count as u64)
}

fn bv_rank1(words: &[u64], blocks: &[u64], bit_len: usize, limit: usize) -> u64 {
    let clamped = limit.min(bit_len);
    if clamped == 0 {
        return 0;
    }
    let full_word = clamped >> 6;
    let rem = clamped & 63;
    let block_idx = full_word >> 3;
    let mut sum = blocks[block_idx];
    for &w in &words[(block_idx << 3)..full_word] {
        sum += w.count_ones() as u64;
    }
    if rem == 0 {
        return sum;
    }
    let mask = (1u64 << rem) - 1;
    sum + (words[full_word] & mask).count_ones() as u64
}

fn bv_select1(words: &[u64], blocks: &[u64], bit_len: usize, target: u64) -> u64 {
    let block_count = blocks.len() - 1;
    if target >= blocks[block_count] {
        return 0;
    }
    let mut lo = 0usize;
    let mut hi = block_count;
    while lo + 1 < hi {
        let mid = lo + ((hi - lo) >> 1);
        if blocks[mid] <= target {
            lo = mid;
        } else {
            hi = mid;
        }
    }
    let start_w = lo << 3;
    let end_w = (start_w + 8).min(words.len());
    let mut rem = target - blocks[lo];
    for (offset, &word) in words[start_w..end_w].iter().enumerate() {
        let pop = word.count_ones() as u64;
        if rem < pop {
            let mut x = word;
            while rem > 0 {
                x &= x - 1;
                rem -= 1;
            }
            let pos = ((start_w + offset) << 6) + x.trailing_zeros() as usize;
            return if pos < bit_len { pos as u64 } else { 0 };
        }
        rem -= pop;
    }
    0
}

pub fn row_bit_vector_rank_select() -> u64 {
    const BITS: usize = 65536;
    let word_len = (BITS + 63) >> 6;
    let mut words = vec![0u64; word_len];

    for i in 0..BITS {
        let r = mix((i as u64).wrapping_add(0x517cc1b727220a95));
        if (r & 3) == 0 {
            words[i >> 6] |= 1u64 << (i & 63);
        } else if (r & 31) == 4 && i >= 16 {
            let p = i - 16;
            words[p >> 6] &= !(1u64 << (p & 63));
        }
    }

    let block_count = (word_len + 7) >> 3;
    let mut blocks = vec![0u64; block_count + 1];
    let mut sum = 0u64;
    for b in 0..block_count {
        let start = b << 3;
        let end = (start + 8).min(word_len);
        for &w in &words[start..end] {
            sum += w.count_ones() as u64;
        }
        blocks[b + 1] = sum;
    }

    let total_ones = bv_rank1(&words, &blocks, BITS, BITS);
    let mut acc = fold(FNV_INIT, total_ones);

    for i in 0..100_000u64 {
        let r = mix(i.wrapping_add(0x2545f4914f6cdd1d));
        let limit = (r & 65535) as usize;
        let r1 = bv_rank1(&words, &blocks, BITS, limit);
        let r0 = (limit as u64).saturating_sub(r1);
        acc = fold(acc, r1);
        acc = fold(acc, r0);
        if total_ones > 0 {
            let target = (r >> 20) % total_ones;
            acc = fold(acc, bv_select1(&words, &blocks, BITS, target));
        }
    }
    acc
}

pub fn row_bloom_filter_blocked() -> u64 {
    const NUM_BLOCKS: u64 = 2048;
    const K_HASHES: u64 = 7;
    let mut words = vec![0u64; (NUM_BLOCKS << 3) as usize];

    for i in 0..16_384u64 {
        let key = mix(i.wrapping_add(0x9e3779b97f4a7c15));
        let h1 = mix(key.wrapping_add(0x9e3779b97f4a7c15));
        let h2 = mix(key ^ 0x517cc1b727220a95) | 1;
        let base = ((h1 % NUM_BLOCKS) << 3) as usize;
        for j in 0..K_HASHES {
            let bit = (h1.wrapping_add(j.wrapping_mul(h2)) >> 23) & 511;
            words[base + ((bit >> 6) as usize)] |= 1u64 << (bit & 63);
        }
    }

    let mut acc = FNV_INIT;
    let mut hits = 0u64;
    for i in 0..200_000u64 {
        let r = mix(i.wrapping_add(0x94d049bb133111eb));
        let key = if (i & 1) == 0 {
            mix((r & 16383).wrapping_add(0x9e3779b97f4a7c15))
        } else {
            r
        };
        let h1 = mix(key.wrapping_add(0x9e3779b97f4a7c15));
        let h2 = mix(key ^ 0x517cc1b727220a95) | 1;
        let base = ((h1 % NUM_BLOCKS) << 3) as usize;
        let mut found = true;
        for j in 0..K_HASHES {
            let bit = (h1.wrapping_add(j.wrapping_mul(h2)) >> 23) & 511;
            if (words[base + ((bit >> 6) as usize)] & (1u64 << (bit & 63))) == 0 {
                found = false;
                break;
            }
        }
        if found {
            hits += 1;
            if (i & 15) == 0 {
                acc = fold(acc, i);
            }
        }
    }
    fold(acc, hits)
}
