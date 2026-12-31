use std::cmp::Ordering;
use std::collections::{HashMap, HashSet};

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
fn round_to_u64(x: f64) -> u64 {
    if x <= 0.0 {
        0
    } else {
        x.round() as u64
    }
}

fn make_prefixed_word(idx: u64) -> Vec<u8> {
    let r = mix(idx.wrapping_add(0xbf58476d1ce4e5b9));
    let pid = r & 31;
    let len = (4 + ((r >> 5) % 9)) as usize;
    let mut buf = Vec::with_capacity(len);
    buf.push(b'a' + (pid & 7) as u8);
    buf.push(b'a' + ((pid >> 3) & 3) as u8);
    for j in 2..len {
        let ch = b'a' + (mix(r.wrapping_add((j as u64).wrapping_mul(17))) & 7) as u8;
        buf.push(ch);
    }
    buf
}

fn make_miss_word(idx: u64) -> Vec<u8> {
    let r = mix(idx.wrapping_add(0x94d049bb133111eb));
    let len = (4 + (r % 9)) as usize;
    let mut buf = Vec::with_capacity(len);
    buf.push(b'i' + (r % 18) as u8);
    for j in 1..len {
        let ch = b'a' + (mix(r.wrapping_add((j as u64).wrapping_mul(31))) % 26) as u8;
        buf.push(ch);
    }
    buf
}

fn make_prefix2(pid: u64) -> [u8; 2] {
    [b'a' + (pid & 7) as u8, b'a' + ((pid >> 3) & 7) as u8]
}

fn common_prefix(
    edge_bytes: &[u8],
    edge_start: u32,
    edge_len: u32,
    word: &[u8],
    pos: usize,
) -> u32 {
    let max_len = (edge_len as usize).min(word.len() - pos);
    let mut i = 0usize;
    while i < max_len {
        if edge_bytes[edge_start as usize + i] != word[pos + i] {
            break;
        }
        i += 1;
    }
    i as u32
}

struct TrieNode {
    edge_start: u32,
    edge_len: u32,
    first_child: u32,
    next_sibling: u32,
    val_slot: u32,
}

struct RadixTrie {
    nodes: Vec<TrieNode>,
    edge_bytes: Vec<u8>,
    values: Vec<Option<u64>>,
    free_vals: Vec<u32>,
    size: u64,
}

impl RadixTrie {
    fn new() -> Self {
        Self {
            nodes: vec![TrieNode {
                edge_start: 0,
                edge_len: 0,
                first_child: NONE_U32,
                next_sibling: NONE_U32,
                val_slot: NONE_U32,
            }],
            edge_bytes: Vec::new(),
            values: Vec::new(),
            free_vals: Vec::new(),
            size: 0,
        }
    }

    fn alloc_val(&mut self, val: u64) -> u32 {
        if let Some(reused) = self.free_vals.pop() {
            self.values[reused as usize] = Some(val);
            return reused;
        }
        let slot = self.values.len() as u32;
        self.values.push(Some(val));
        slot
    }

    fn free_val(&mut self, slot: u32) -> Option<u64> {
        let out = self.values[slot as usize].take();
        self.free_vals.push(slot);
        out
    }

    fn find_child(&self, parent: u32, first_byte: u8) -> (u32, u32) {
        let mut prev = NONE_U32;
        let mut cur = self.nodes[parent as usize].first_child;
        while cur != NONE_U32 {
            let b = self.edge_bytes[self.nodes[cur as usize].edge_start as usize];
            if b == first_byte {
                return (prev, cur);
            }
            if b > first_byte {
                return (prev, NONE_U32);
            }
            prev = cur;
            cur = self.nodes[cur as usize].next_sibling;
        }
        (prev, NONE_U32)
    }

    fn insert_child(&mut self, parent: u32, prev: u32, child: u32) {
        if prev == NONE_U32 {
            let fc = self.nodes[parent as usize].first_child;
            self.nodes[child as usize].next_sibling = fc;
            self.nodes[parent as usize].first_child = child;
        } else {
            let ns = self.nodes[prev as usize].next_sibling;
            self.nodes[child as usize].next_sibling = ns;
            self.nodes[prev as usize].next_sibling = child;
        }
    }

    fn put(&mut self, key: &[u8], val: u64) -> bool {
        let mut cur = 0u32;
        let mut pos = 0usize;
        loop {
            if pos == key.len() {
                let slot = self.nodes[cur as usize].val_slot;
                if slot != NONE_U32 {
                    self.values[slot as usize] = Some(val);
                    return true;
                }
                let vs = self.alloc_val(val);
                self.nodes[cur as usize].val_slot = vs;
                self.size += 1;
                return false;
            }
            let (prev, child) = self.find_child(cur, key[pos]);
            if child == NONE_U32 {
                let e_start = self.edge_bytes.len() as u32;
                let e_len = (key.len() - pos) as u32;
                self.edge_bytes.extend_from_slice(&key[pos..]);
                let vs = self.alloc_val(val);
                let leaf = self.nodes.len() as u32;
                self.nodes.push(TrieNode {
                    edge_start: e_start,
                    edge_len: e_len,
                    first_child: NONE_U32,
                    next_sibling: NONE_U32,
                    val_slot: vs,
                });
                self.insert_child(cur, prev, leaf);
                self.size += 1;
                return false;
            }
            let ce_start = self.nodes[child as usize].edge_start;
            let ce_len = self.nodes[child as usize].edge_len;
            let matched = common_prefix(&self.edge_bytes, ce_start, ce_len, key, pos);
            if matched == ce_len {
                cur = child;
                pos += matched as usize;
                continue;
            }
            let split = self.nodes.len() as u32;
            let rem_start = ce_start + matched;
            let rem_len = ce_len - matched;
            let old_next = self.nodes[child as usize].next_sibling;
            self.nodes[child as usize].edge_start = rem_start;
            self.nodes[child as usize].edge_len = rem_len;
            self.nodes[child as usize].next_sibling = NONE_U32;
            let next_pos = pos + matched as usize;
            let split_val = if next_pos == key.len() {
                self.size += 1;
                self.alloc_val(val)
            } else {
                NONE_U32
            };
            self.nodes.push(TrieNode {
                edge_start: ce_start,
                edge_len: matched,
                first_child: child,
                next_sibling: old_next,
                val_slot: split_val,
            });
            if prev == NONE_U32 {
                self.nodes[cur as usize].first_child = split;
            } else {
                self.nodes[prev as usize].next_sibling = split;
            }
            if next_pos == key.len() {
                return false;
            }
            let e_start = self.edge_bytes.len() as u32;
            let e_len = (key.len() - next_pos) as u32;
            self.edge_bytes.extend_from_slice(&key[next_pos..]);
            let vs = self.alloc_val(val);
            let leaf = self.nodes.len() as u32;
            self.nodes.push(TrieNode {
                edge_start: e_start,
                edge_len: e_len,
                first_child: NONE_U32,
                next_sibling: NONE_U32,
                val_slot: vs,
            });
            let old_b = self.edge_bytes[rem_start as usize];
            if key[next_pos] < old_b {
                self.nodes[leaf as usize].next_sibling = child;
                self.nodes[split as usize].first_child = leaf;
            } else {
                self.nodes[child as usize].next_sibling = leaf;
            }
            self.size += 1;
            return false;
        }
    }

    fn get(&self, key: &[u8]) -> Option<u64> {
        let mut cur = 0u32;
        let mut pos = 0usize;
        while pos < key.len() {
            let (_, child) = self.find_child(cur, key[pos]);
            if child == NONE_U32 {
                return None;
            }
            let cn = &self.nodes[child as usize];
            let matched = common_prefix(&self.edge_bytes, cn.edge_start, cn.edge_len, key, pos);
            if matched < cn.edge_len {
                return None;
            }
            cur = child;
            pos += matched as usize;
        }
        let vs = self.nodes[cur as usize].val_slot;
        if vs == NONE_U32 {
            None
        } else {
            self.values[vs as usize]
        }
    }

    fn longest_prefix(&self, text: &[u8]) -> Option<(usize, u64)> {
        let mut cur = 0u32;
        let mut pos = 0usize;
        let mut found = false;
        let mut best_len = 0usize;
        let mut best_val = 0u64;
        if self.nodes[0].val_slot != NONE_U32 {
            found = true;
            best_val = self.values[self.nodes[0].val_slot as usize].unwrap();
        }
        while pos < text.len() {
            let (_, child) = self.find_child(cur, text[pos]);
            if child == NONE_U32 {
                break;
            }
            let cn = &self.nodes[child as usize];
            let matched = common_prefix(&self.edge_bytes, cn.edge_start, cn.edge_len, text, pos);
            if matched < cn.edge_len {
                break;
            }
            pos += matched as usize;
            cur = child;
            if cn.val_slot != NONE_U32 {
                found = true;
                best_len = pos;
                best_val = self.values[cn.val_slot as usize].unwrap();
            }
        }
        if found {
            Some((best_len, best_val))
        } else {
            None
        }
    }

    fn delete_key(&mut self, key: &[u8]) -> Option<u64> {
        let mut cur = 0u32;
        let mut pos = 0usize;
        while pos < key.len() {
            let (_, child) = self.find_child(cur, key[pos]);
            if child == NONE_U32 {
                return None;
            }
            let cn = &self.nodes[child as usize];
            let matched = common_prefix(&self.edge_bytes, cn.edge_start, cn.edge_len, key, pos);
            if matched < cn.edge_len {
                return None;
            }
            cur = child;
            pos += matched as usize;
        }
        let vs = self.nodes[cur as usize].val_slot;
        if vs == NONE_U32 {
            return None;
        }
        self.nodes[cur as usize].val_slot = NONE_U32;
        self.size -= 1;
        self.free_val(vs)
    }

    fn locate_prefix(&self, prefix: &[u8]) -> Option<(u32, usize)> {
        let mut cur = 0u32;
        let mut pos = 0usize;
        while pos < prefix.len() {
            let (_, child) = self.find_child(cur, prefix[pos]);
            if child == NONE_U32 {
                return None;
            }
            let cn = &self.nodes[child as usize];
            let matched = common_prefix(&self.edge_bytes, cn.edge_start, cn.edge_len, prefix, pos);
            if pos + matched as usize == prefix.len() {
                return Some((child, (cn.edge_len - matched) as usize));
            }
            if matched < cn.edge_len {
                return None;
            }
            cur = child;
            pos += matched as usize;
        }
        Some((cur, 0))
    }
}

pub fn row_trie_radix_prefix() -> u64 {
    let word_count = 2000usize;
    let words: Vec<Vec<u8>> = (0..word_count).map(|i| make_prefixed_word(i as u64)).collect();
    let misses: Vec<Vec<u8>> = (0..512).map(|i| make_miss_word(i as u64)).collect();
    let mut trie = RadixTrie::new();
    let mut acc = FNV_INIT;
    for w in &words {
        let updated = trie.put(w, 1);
        acc = fold(acc, if !updated { 1 } else { 0 });
    }
    for i in 0..10000u64 {
        let r = mix(i.wrapping_add(0x9e3779b97f4a7c15));
        let q = if (r & 3) != 3 {
            &words[((r >> 8) as usize) % word_count]
        } else {
            &misses[((r >> 8) & 511) as usize]
        };
        acc = fold(acc, if trie.get(q).is_some() { 1 } else { 0 });
    }
    for i in 0..5000u64 {
        let r = mix(i.wrapping_add(0x517cc1b727220a95));
        let q = if (r & 1) == 0 {
            &words[((r >> 8) as usize) % word_count]
        } else {
            &misses[((r >> 8) & 511) as usize]
        };
        let lp_len = trie.longest_prefix(q).map(|(l, _)| l as u64).unwrap_or(0);
        acc = fold(acc, lp_len);
    }
    let mut stack: Vec<(u32, usize)> = Vec::new();
    for p in 0..64u64 {
        let pref = make_prefix2(p);
        let mut count = 0u64;
        let mut len_sum = 0u64;
        let mut byte_sum = 0u64;
        if let Some((start_node, extra_len)) = trie.locate_prefix(&pref) {
            stack.clear();
            stack.push((start_node, pref.len() + extra_len));
            while let Some((nid, cur_len)) = stack.pop() {
                let node = &trie.nodes[nid as usize];
                if node.val_slot != NONE_U32 {
                    count += 1;
                    len_sum = len_sum.wrapping_add(cur_len as u64);
                    byte_sum = byte_sum.wrapping_add(if cur_len > 0 { pref[0] as u64 } else { 0 });
                }
                let mut child = node.first_child;
                while child != NONE_U32 {
                    let cn = &trie.nodes[child as usize];
                    stack.push((child, cur_len + cn.edge_len as usize));
                    child = cn.next_sibling;
                }
            }
        }
        acc = fold(acc, count);
        acc = fold(acc, len_sum);
        acc = fold(acc, byte_sum);
    }
    for i in 0..500usize {
        let removed = trie.delete_key(&words[i * 3]);
        acc = fold(acc, if removed.is_some() { 1 } else { 0 });
    }
    fold(acc, trie.size)
}

pub fn row_trie_map_lookup() -> u64 {
    let word_count = 2000usize;
    let words: Vec<Vec<u8>> = (0..word_count).map(|i| make_prefixed_word(i as u64)).collect();
    let misses: Vec<Vec<u8>> = (0..512).map(|i| make_miss_word(i as u64)).collect();
    let mut tm = RadixTrie::new();
    let mut acc = FNV_INIT;
    for (idx, w) in words.iter().enumerate() {
        let val = mix((idx as u64).wrapping_add(0x2545f4914f6cdd1d));
        let updated = tm.put(w, val);
        acc = fold(acc, if updated { 1 } else { 0 });
    }
    for i in 0..10000u64 {
        let r = mix(i.wrapping_add(0x9e3779b97f4a7c15));
        let q = if (r & 3) != 3 {
            &words[((r >> 8) as usize) % word_count]
        } else {
            &misses[((r >> 8) & 511) as usize]
        };
        acc = fold(acc, tm.get(q).unwrap_or(0));
    }
    for i in 0..5000u64 {
        let r = mix(i.wrapping_add(0x517cc1b727220a95));
        let q = if (r & 1) == 0 {
            &words[((r >> 8) as usize) % word_count]
        } else {
            &misses[((r >> 8) & 511) as usize]
        };
        if let Some((l, v)) = tm.longest_prefix(q) {
            acc = fold(acc, (l as u64) ^ v);
        } else {
            acc = fold(acc, 0);
        }
    }
    let mut stack: Vec<u32> = Vec::new();
    for p in 0..64u64 {
        let pref = make_prefix2(p);
        let mut count = 0u64;
        let mut val_sum = 0u64;
        if let Some((start_node, _)) = tm.locate_prefix(&pref) {
            stack.clear();
            stack.push(start_node);
            while let Some(nid) = stack.pop() {
                let node = &tm.nodes[nid as usize];
                if node.val_slot != NONE_U32 {
                    count += 1;
                    val_sum = val_sum.wrapping_add(tm.values[node.val_slot as usize].unwrap());
                }
                let mut child = node.first_child;
                while child != NONE_U32 {
                    stack.push(child);
                    child = tm.nodes[child as usize].next_sibling;
                }
            }
        }
        acc = fold(acc, count);
        acc = fold(acc, val_sum);
    }
    for i in 0..500usize {
        acc = fold(acc, tm.delete_key(&words[i * 3]).unwrap_or(0));
    }
    fold(acc, tm.size)
}

fn sa_build(text: &[u8]) -> (Vec<u32>, Vec<u32>) {
    let n = text.len();
    let mut sa: Vec<u32> = (0..n as u32).collect();
    let mut tmp_sa = vec![0u32; n];
    let mut rank: Vec<u32> = text.iter().map(|&b| b as u32).collect();
    let mut next_rank = vec![0u32; n];
    let mut cnt = vec![0u32; n.max(256) + 2];
    let mut max_class = 256usize;
    let mut k = 1usize;
    while k < n {
        let buckets = max_class + 1;
        cnt[..buckets].fill(0);
        for &idx in &sa {
            let iu = idx as usize;
            let key2 = if iu + k < n { rank[iu + k] as usize + 1 } else { 0 };
            cnt[key2] += 1;
        }
        for i in 1..buckets {
            cnt[i] += cnt[i - 1];
        }
        for i in (0..n).rev() {
            let idx = sa[i];
            let iu = idx as usize;
            let key2 = if iu + k < n { rank[iu + k] as usize + 1 } else { 0 };
            cnt[key2] -= 1;
            tmp_sa[cnt[key2] as usize] = idx;
        }
        cnt[..buckets].fill(0);
        for &idx in &tmp_sa {
            cnt[rank[idx as usize] as usize] += 1;
        }
        for i in 1..buckets {
            cnt[i] += cnt[i - 1];
        }
        for i in (0..n).rev() {
            let idx = tmp_sa[i];
            let key1 = rank[idx as usize] as usize;
            cnt[key1] -= 1;
            sa[cnt[key1] as usize] = idx;
        }
        next_rank[sa[0] as usize] = 0;
        let mut classes = 1u32;
        for j in 1..n {
            let prev = sa[j - 1] as usize;
            let cur = sa[j] as usize;
            let r2_prev = if prev + k < n { rank[prev + k] + 1 } else { 0 };
            let r2_cur = if cur + k < n { rank[cur + k] + 1 } else { 0 };
            if rank[prev] != rank[cur] || r2_prev != r2_cur {
                classes += 1;
            }
            next_rank[cur] = classes - 1;
        }
        rank.copy_from_slice(&next_rank);
        max_class = classes as usize + 1;
        if classes as usize == n {
            break;
        }
        k <<= 1;
    }
    let mut lcp = vec![0u32; n];
    let mut h = 0usize;
    for i in 0..n {
        let r = rank[i] as usize;
        if r == 0 {
            h = 0;
            continue;
        }
        let prev = sa[r - 1] as usize;
        while i + h < n && prev + h < n && text[i + h] == text[prev + h] {
            h += 1;
        }
        lcp[r] = h as u32;
        if h > 0 {
            h -= 1;
        }
    }
    (sa, lcp)
}

fn sa_cmp(text: &[u8], suffix_start: usize, pat: &[u8]) -> Ordering {
    let avail = text.len() - suffix_start;
    let len = avail.min(pat.len());
    for i in 0..len {
        let a = text[suffix_start + i];
        let b = pat[i];
        if a != b {
            return a.cmp(&b);
        }
    }
    if avail < pat.len() {
        Ordering::Less
    } else {
        Ordering::Equal
    }
}

fn sa_bounds(text: &[u8], sa: &[u32], pat: &[u8]) -> (usize, usize) {
    let mut lo = 0usize;
    let mut hi = sa.len();
    while lo < hi {
        let mid = lo + ((hi - lo) >> 1);
        if sa_cmp(text, sa[mid] as usize, pat) == Ordering::Less {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    let left = lo;
    hi = sa.len();
    while lo < hi {
        let mid = lo + ((hi - lo) >> 1);
        if sa_cmp(text, sa[mid] as usize, pat) != Ordering::Greater {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    (left, lo)
}

fn make_sa_pattern(pid: u64, buf: &mut [u8; 5]) -> &[u8] {
    let r = mix(pid.wrapping_add(0x6a09e667f3bcc908));
    let len = (3 + (r % 3)) as usize;
    for j in 0..len {
        buf[j] = b'a' + (mix(pid.wrapping_mul(17).wrapping_add(j as u64).wrapping_add(0x2222)) & 7) as u8;
    }
    &buf[..len]
}

pub fn row_suffix_array_lcp() -> u64 {
    let text_len = 4096usize;
    let text: Vec<u8> = (0..text_len).map(|i| b'a' + (mix(i as u64) & 7) as u8).collect();
    let (sa, lcp) = sa_build(&text);
    let mut acc = FNV_INIT;
    let mut pat_buf = [0u8; 5];
    for p in 0..256u64 {
        let pat = make_sa_pattern(p, &mut pat_buf);
        let (lo, hi) = sa_bounds(&text, &sa, pat);
        acc = fold(acc, if hi > lo { 1 } else { 0 });
        acc = fold(acc, (hi - lo) as u64);
    }
    for p in 0..32u64 {
        let pat = make_sa_pattern(p, &mut pat_buf);
        let (lo, hi) = sa_bounds(&text, &sa, pat);
        let mut off_sum = 0u64;
        for &off in &sa[lo..hi] {
            off_sum = off_sum.wrapping_add(off as u64);
        }
        acc = fold(acc, (hi - lo) as u64);
        acc = fold(acc, off_sum);
    }
    let mut best_len = 0u32;
    let mut lcp_sum = 0u64;
    for (i, &v) in lcp.iter().enumerate() {
        lcp_sum = lcp_sum.wrapping_add(v as u64);
        if i > 0 && v > best_len {
            best_len = v;
        }
    }
    acc = fold(acc, best_len as u64);
    fold(acc, lcp_sum)
}

fn gallop_find(slice: &[u32], start: usize, target: u32) -> usize {
    if start >= slice.len() || slice[start] >= target {
        return start;
    }
    let mut step = 1usize;
    let mut hi = start + step;
    while hi < slice.len() && slice[hi] < target {
        step <<= 1;
        hi = start + step;
    }
    let mut lo = start + (step >> 1);
    if hi > slice.len() {
        hi = slice.len();
    }
    while lo < hi {
        let mid = lo + ((hi - lo) >> 1);
        if slice[mid] < target {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    lo
}

fn fold_ids(acc: u64, ids: &[u32]) -> u64 {
    let mut x = 0u64;
    for &id in ids {
        x ^= id as u64;
    }
    fold(fold(acc, ids.len() as u64), x)
}

pub fn row_inverted_index_gallop() -> u64 {
    let vocab_size = 128usize;
    let doc_count = 1000usize;
    let mut raw_lists: Vec<Vec<u32>> = vec![Vec::new(); vocab_size];
    for d in 0..doc_count {
        for j in 0..16u64 {
            let raw = mix((d as u64).wrapping_mul(31).wrapping_add(j).wrapping_add(0x41c6ce57)) & 255;
            let tid = ((raw * raw) >> 9) as usize;
            raw_lists[tid].push(d as u32);
        }
    }
    let mut spans = vec![(0usize, 0usize); vocab_size];
    let mut postings: Vec<u32> = Vec::new();
    for tid in 0..vocab_size {
        raw_lists[tid].sort_unstable();
        let start = postings.len();
        let mut last = NONE_U32;
        for &doc_id in &raw_lists[tid] {
            if doc_id != last {
                postings.push(doc_id);
                last = doc_id;
            }
        }
        spans[tid] = (start, postings.len() - start);
    }
    let mut acc = FNV_INIT;
    let mut buf_a: Vec<u32> = Vec::new();
    let mut buf_b: Vec<u32> = Vec::new();
    for q in 0..2000u64 {
        let r = mix(q.wrapping_add(0x9e3779b97f4a7c15));
        let three = ((r >> 16) & 1) != 0;
        let t_ids = [
            (r & 127) as usize,
            ((r >> 8) & 127) as usize,
            ((r >> 24) & 127) as usize,
        ];
        let t_len = if three { 3 } else { 2 };
        let mut order = [0usize, 1, 2];
        for i in 1..t_len {
            let mut j = i;
            while j > 0 && spans[t_ids[order[j]]].1 < spans[t_ids[order[j - 1]]].1 {
                order.swap(j, j - 1);
                j -= 1;
            }
        }
        buf_a.clear();
        let (s0, l0) = spans[t_ids[order[0]]];
        buf_a.extend_from_slice(&postings[s0..s0 + l0]);
        for oi in 1..t_len {
            if buf_a.is_empty() {
                break;
            }
            let (si, li) = spans[t_ids[order[oi]]];
            let plist = &postings[si..si + li];
            buf_b.clear();
            let mut pos = 0usize;
            for &target in &buf_a {
                pos = gallop_find(plist, pos, target);
                if pos >= plist.len() {
                    break;
                }
                if plist[pos] == target {
                    buf_b.push(target);
                    pos += 1;
                }
            }
            std::mem::swap(&mut buf_a, &mut buf_b);
        }
        acc = fold_ids(acc, &buf_a);
    }
    for q in 0..500u64 {
        let r = mix(q.wrapping_add(0x517cc1b727220a95));
        let (s0, l0) = spans[(r & 127) as usize];
        let (s1, l1) = spans[((r >> 8) & 127) as usize];
        let a = &postings[s0..s0 + l0];
        let b = &postings[s1..s1 + l1];
        buf_a.clear();
        let (mut ia, mut ib) = (0usize, 0usize);
        while ia < a.len() && ib < b.len() {
            if a[ia] < b[ib] {
                buf_a.push(a[ia]);
                ia += 1;
            } else if a[ia] > b[ib] {
                buf_a.push(b[ib]);
                ib += 1;
            } else {
                buf_a.push(a[ia]);
                ia += 1;
                ib += 1;
            }
        }
        buf_a.extend_from_slice(&a[ia..]);
        buf_a.extend_from_slice(&b[ib..]);
        acc = fold_ids(acc, &buf_a);
    }
    for q in 0..500u64 {
        let r = mix(q.wrapping_add(0x2545f4914f6cdd1d));
        let (s0, l0) = spans[(r & 127) as usize];
        let (s1, l1) = spans[((r >> 8) & 127) as usize];
        let (sx, lx) = spans[((r >> 16) & 127) as usize];
        let a = &postings[s0..s0 + l0];
        let b = &postings[s1..s1 + l1];
        let exc = &postings[sx..sx + lx];
        buf_a.clear();
        let mut pos = 0usize;
        for &target in a {
            pos = gallop_find(b, pos, target);
            if pos >= b.len() {
                break;
            }
            if b[pos] == target {
                buf_a.push(target);
                pos += 1;
            }
        }
        buf_b.clear();
        let mut epos = 0usize;
        for &target in &buf_a {
            epos = gallop_find(exc, epos, target);
            if epos < exc.len() && exc[epos] == target {
                continue;
            }
            buf_b.push(target);
        }
        acc = fold_ids(acc, &buf_b);
    }
    acc
}

fn make_sym_word(idx: u64) -> Vec<u8> {
    let r = mix(idx.wrapping_add(0xbf58476d1ce4e5b9));
    let len = (5 + (r % 5)) as usize;
    let mut buf = Vec::with_capacity(len);
    for j in 0..len {
        buf.push(b'a' + (mix(r.wrapping_add((j as u64).wrapping_mul(29))) % 26) as u8);
    }
    buf
}

fn mutate_sym_word(base: &[u8], seed: u64) -> Vec<u8> {
    let n = base.len();
    let mode = mix(seed.wrapping_add(1)) % 3;
    let pos = (mix(seed.wrapping_add(3)) % (n as u64 - 1)) as usize;
    let mut out = Vec::with_capacity(n);
    for j in 0..n {
        if mode == 1 && j == pos {
            continue;
        }
        let ch = if mode == 0 && j == pos {
            b'a' + (mix(seed.wrapping_add(5)) % 26) as u8
        } else if mode == 2 && j == pos {
            base[pos + 1]
        } else if mode == 2 && j == pos + 1 {
            base[pos]
        } else {
            base[j]
        };
        out.push(ch);
    }
    if (mix(seed.wrapping_add(11)) & 1) != 0 {
        let pos2 = (mix(seed.wrapping_add(13)) % out.len() as u64) as usize;
        out[pos2] = b'a' + (mix(seed.wrapping_add(19)) % 26) as u8;
    }
    out
}

fn damerau_distance(raw_a: &[u8], raw_b: &[u8], max_dist: u32) -> u32 {
    let (s_a, s_b) = if raw_a.len() < raw_b.len() {
        (raw_b, raw_a)
    } else {
        (raw_a, raw_b)
    };
    let la = s_a.len();
    let lb = s_b.len();
    let too_far = max_dist + 1;
    if la - lb > max_dist as usize {
        return too_far;
    }
    if lb == 0 {
        return if la <= max_dist as usize { la as u32 } else { too_far };
    }
    let stride = lb + 1;
    let mut buf = [0u32; 3 * 65];
    let (mut o2, mut o1, mut o0) = (0usize, stride, stride * 2);
    for j in 0..stride {
        buf[stride + j] = if j <= max_dist as usize { j as u32 } else { too_far };
    }
    for i in 1..=la {
        let ch_a = s_a[i - 1];
        let first_cost = (buf[o1] + 1).min(too_far);
        buf[o0] = first_cost;
        let mut row_min = first_cost;
        for j in 1..=lb {
            let ch_b = s_b[j - 1];
            let del_c = (buf[o1 + j] + 1).min(too_far);
            let ins_c = (buf[o0 + j - 1] + 1).min(too_far);
            let diag = buf[o1 + j - 1];
            let rep_c = if ch_a == ch_b { diag } else { (diag + 1).min(too_far) };
            let mut best = del_c.min(ins_c.min(rep_c));
            if i > 1 && j > 1 && ch_a == s_b[j - 2] && s_a[i - 2] == ch_b {
                best = best.min((buf[o2 + j - 2] + 1).min(too_far));
            }
            buf[o0 + j] = best;
            if best < row_min {
                row_min = best;
            }
        }
        if row_min > max_dist {
            return too_far;
        }
        let old = o2;
        o2 = o1;
        o1 = o0;
        o0 = old;
    }
    buf[o1 + lb]
}

fn gen_deletes(word: &[u8], max_edit: u32) -> Vec<Vec<u8>> {
    let mut out: Vec<Vec<u8>> = Vec::new();
    let mut queue: Vec<(Vec<u8>, u32)> = vec![(word.to_vec(), 0)];
    let mut seen: HashSet<Vec<u8>> = HashSet::new();
    let mut head = 0usize;
    while head < queue.len() {
        let (cur, d) = queue[head].clone();
        head += 1;
        for pos in 0..cur.len() {
            let mut del = Vec::with_capacity(cur.len() - 1);
            del.extend_from_slice(&cur[..pos]);
            del.extend_from_slice(&cur[pos + 1..]);
            if seen.insert(del.clone()) {
                out.push(del.clone());
                if d + 1 < max_edit {
                    queue.push((del, d + 1));
                }
            }
        }
    }
    out
}

pub fn row_symspell_lookup() -> u64 {
    let word_count = 500usize;
    let words: Vec<Vec<u8>> = (0..word_count).map(|i| make_sym_word(i as u64)).collect();
    let mut dict_words: Vec<Vec<u8>> = Vec::new();
    let mut freqs: Vec<u64> = Vec::new();
    let mut word_index: HashMap<Vec<u8>, u32> = HashMap::new();
    let mut del_head: HashMap<Vec<u8>, u32> = HashMap::new();
    let mut del_word: Vec<u32> = Vec::new();
    let mut del_next: Vec<u32> = Vec::new();
    for (i, w) in words.iter().enumerate() {
        let freq = 1 + (mix((i as u64).wrapping_add(0x7f4a7c159e3779b9)) & 1023);
        if let Some(&wid) = word_index.get(w) {
            freqs[wid as usize] += freq;
            continue;
        }
        let wid = dict_words.len() as u32;
        dict_words.push(w.clone());
        freqs.push(freq);
        word_index.insert(w.clone(), wid);
        for del in gen_deletes(w, 2) {
            let entry = del_head.entry(del).or_insert(NONE_U32);
            let node = del_word.len() as u32;
            del_word.push(wid);
            del_next.push(*entry);
            *entry = node;
        }
    }
    let mut seen = vec![false; dict_words.len()];
    let mut touched: Vec<u32> = Vec::new();
    let mut hits: Vec<(u32, u64, usize)> = Vec::new();
    let mut acc = FNV_INIT;
    for q in 0..200u64 {
        let r = mix(q.wrapping_add(0x3c6ef372fe94f82b));
        let q_word = mutate_sym_word(&words[(r as usize) % word_count], r);
        hits.clear();
        touched.clear();
        let dels = gen_deletes(&q_word, 2);
        for ki in 0..=dels.len() {
            let key = if ki == 0 { &q_word } else { &dels[ki - 1] };
            if let Some(&eid) = word_index.get(key) {
                if !seen[eid as usize] {
                    seen[eid as usize] = true;
                    touched.push(eid);
                    let dist = damerau_distance(&q_word, &dict_words[eid as usize], 2);
                    if dist <= 2 {
                        hits.push((dist, freqs[eid as usize], eid as usize));
                    }
                }
            }
            let mut node = del_head.get(key).copied().unwrap_or(NONE_U32);
            while node != NONE_U32 {
                let wid = del_word[node as usize];
                if !seen[wid as usize] {
                    seen[wid as usize] = true;
                    touched.push(wid);
                    let dist = damerau_distance(&q_word, &dict_words[wid as usize], 2);
                    if dist <= 2 {
                        hits.push((dist, freqs[wid as usize], wid as usize));
                    }
                }
                node = del_next[node as usize];
            }
        }
        for &wid in &touched {
            seen[wid as usize] = false;
        }
        hits.sort_unstable_by(|a, b| {
            a.0.cmp(&b.0)
                .then_with(|| b.1.cmp(&a.1))
                .then_with(|| dict_words[a.2].cmp(&dict_words[b.2]))
        });
        let take = hits.len().min(5);
        let mut d_sum = 0u64;
        let mut f_sum = 0u64;
        let mut b_sum = 0u64;
        for &(d, f, wi) in &hits[..take] {
            d_sum = d_sum.wrapping_add(d as u64);
            f_sum = f_sum.wrapping_add(f);
            b_sum = b_sum.wrapping_add(*dict_words[wi].first().unwrap_or(&0) as u64);
        }
        acc = fold(acc, take as u64);
        acc = fold(acc, d_sum);
        acc = fold(acc, f_sum);
        acc = fold(acc, b_sum);
    }
    acc
}

fn make_fuzzy_key(idx: u64) -> Vec<u8> {
    let r = mix(idx.wrapping_add(0xbf58476d1ce4e5b9));
    let len = (5 + (r % 8)) as usize;
    let mut buf = Vec::with_capacity(len);
    for j in 0..len {
        buf.push(b'a' + (mix(r.wrapping_add((j as u64).wrapping_mul(23))) % 26) as u8);
    }
    buf
}

fn mutate_fuzzy_key(base: &[u8], seed: u64) -> Vec<u8> {
    let n = base.len();
    let mode = mix(seed.wrapping_add(1)) % 3;
    let pos = (mix(seed.wrapping_add(3)) % n as u64) as usize;
    let mut out = Vec::with_capacity(n);
    for j in 0..n {
        if mode == 1 && j == pos {
            continue;
        }
        let ch = if mode == 0 && j == pos {
            b'a' + (mix(seed.wrapping_add(7)) % 26) as u8
        } else {
            base[j]
        };
        out.push(ch);
    }
    if (mix(seed.wrapping_add(11)) & 1) != 0 {
        let pos2 = (mix(seed.wrapping_add(13)) % out.len() as u64) as usize;
        out[pos2] = b'a' + (mix(seed.wrapping_add(17)) % 26) as u8;
    }
    out
}

fn myers_distance(raw_a: &[u8], raw_b: &[u8]) -> u32 {
    let (pat, txt) = if raw_a.len() > raw_b.len() {
        (raw_b, raw_a)
    } else {
        (raw_a, raw_b)
    };
    if pat.is_empty() {
        return txt.len() as u32;
    }
    let mut peq = [0u64; 256];
    for (i, &ch) in pat.iter().enumerate() {
        peq[ch as usize] |= 1u64 << i;
    }
    let last_bit = 1u64 << (pat.len() - 1);
    let mut pv = u64::MAX;
    let mut mv = 0u64;
    let mut score = pat.len() as u32;
    for &ch in txt {
        let eq = peq[ch as usize];
        let xv = eq | mv;
        let eq_pv = eq & pv;
        let xh = ((eq_pv.wrapping_add(pv)) ^ pv) | eq;
        let ph = mv | !(xh | pv);
        let mh = pv & xh;
        if (ph & last_bit) != 0 {
            score += 1;
        }
        if (mh & last_bit) != 0 {
            score -= 1;
        }
        let ph_s = (ph << 1) | 1;
        let mh_s = mh << 1;
        pv = mh_s | !(xv | ph_s);
        mv = ph_s & xv;
    }
    score
}

pub fn row_fuzzy_map_myers() -> u64 {
    let key_count = 500usize;
    let keys: Vec<Vec<u8>> = (0..key_count).map(|i| make_fuzzy_key(i as u64)).collect();
    let mut fm_keys: Vec<Vec<u8>> = Vec::new();
    let mut fm_vals: Vec<u64> = Vec::new();
    let mut exact: HashMap<Vec<u8>, u32> = HashMap::new();
    let mut gram_head: HashMap<u32, u32> = HashMap::new();
    let mut gram_entry: Vec<u32> = Vec::new();
    let mut gram_next: Vec<u32> = Vec::new();
    let mut acc = FNV_INIT;
    for (i, k) in keys.iter().enumerate() {
        let val = mix((i as u64).wrapping_add(0x94d049bb133111eb));
        if let Some(&eid) = exact.get(k) {
            fm_vals[eid as usize] = val;
            acc = fold(acc, 1);
            continue;
        }
        let eid = fm_keys.len() as u32;
        fm_keys.push(k.clone());
        fm_vals.push(val);
        exact.insert(k.clone(), eid);
        let mut local_grams = [0u32; 16];
        let mut ng = 0usize;
        if k.len() >= 3 {
            for j in 0..=k.len() - 3 {
                let g = ((k[j] as u32) << 16) | ((k[j + 1] as u32) << 8) | k[j + 2] as u32;
                if !local_grams[..ng].contains(&g) {
                    local_grams[ng] = g;
                    ng += 1;
                    let entry = gram_head.entry(g).or_insert(NONE_U32);
                    let node = gram_entry.len() as u32;
                    gram_entry.push(eid);
                    gram_next.push(*entry);
                    *entry = node;
                }
            }
        }
        acc = fold(acc, 0);
    }
    let mut seen = vec![false; fm_keys.len()];
    let mut touched: Vec<u32> = Vec::new();
    let mut hits: Vec<(u32, usize)> = Vec::new();
    for q in 0..400u64 {
        let r = mix(q.wrapping_add(0x517cc1b727220a95));
        let query = mutate_fuzzy_key(&keys[(r as usize) % key_count], r);
        let scan_all = query.len() < 3 || 2 > (query.len() - 3) / 3;
        hits.clear();
        if scan_all {
            for (i, k) in fm_keys.iter().enumerate() {
                let dist = myers_distance(&query, k);
                if dist <= 2 {
                    hits.push((dist, i));
                }
            }
        } else {
            touched.clear();
            if let Some(&eid) = exact.get(&query) {
                seen[eid as usize] = true;
                touched.push(eid);
                hits.push((0, eid as usize));
            }
            for j in 0..=query.len() - 3 {
                let g = ((query[j] as u32) << 16)
                    | ((query[j + 1] as u32) << 8)
                    | query[j + 2] as u32;
                let mut node = gram_head.get(&g).copied().unwrap_or(NONE_U32);
                while node != NONE_U32 {
                    let eid = gram_entry[node as usize];
                    if !seen[eid as usize] {
                        seen[eid as usize] = true;
                        touched.push(eid);
                        let dist = myers_distance(&query, &fm_keys[eid as usize]);
                        if dist <= 2 {
                            hits.push((dist, eid as usize));
                        }
                    }
                    node = gram_next[node as usize];
                }
            }
            for &eid in &touched {
                seen[eid as usize] = false;
            }
        }
        hits.sort_unstable_by(|a, b| a.0.cmp(&b.0).then_with(|| fm_keys[a.1].cmp(&fm_keys[b.1])));
        let take = hits.len().min(3);
        let mut d_sum = 0u64;
        let mut v_sum = 0u64;
        for &(d, idx) in &hits[..take] {
            d_sum = d_sum.wrapping_add(d as u64);
            v_sum = v_sum.wrapping_add(fm_vals[idx]);
        }
        acc = fold(acc, take as u64);
        acc = fold(acc, d_sum);
        acc = fold(acc, v_sum);
    }
    for q in 0..200u64 {
        let r = mix(q.wrapping_add(0x2545f4914f6cdd1d));
        let base = &keys[(r as usize) % key_count];
        let found = if (q & 1) == 0 {
            exact.get(base).map(|&eid| fm_vals[eid as usize]).unwrap_or(0)
        } else {
            let alt = mutate_fuzzy_key(base, r);
            exact.get(&alt).map(|&eid| fm_vals[eid as usize]).unwrap_or(0)
        };
        acc = fold(acc, found);
    }
    acc
}

pub fn row_interval_tree_stab() -> u64 {
    let n = 4096usize;
    let mut items: Vec<(f64, f64, u32)> = (0..n)
        .map(|i| {
            let r = mix((i as u64).wrapping_add(0x9e3779b97f4a7c15));
            let lo = (r & 16383) as f64;
            let hi = lo + ((r >> 16) & 511) as f64;
            (lo, hi, i as u32)
        })
        .collect();
    items.sort_unstable_by(|a, b| {
        a.0.partial_cmp(&b.0)
            .unwrap()
            .then_with(|| a.1.partial_cmp(&b.1).unwrap())
            .then_with(|| a.2.cmp(&b.2))
    });
    let mut lows = vec![0.0f64; n];
    let mut highs = vec![0.0f64; n];
    let mut max_highs = vec![0.0f64; n];
    let mut origs = vec![0u32; n];
    let mut lefts = vec![NONE_U32; n];
    let mut rights = vec![NONE_U32; n];
    for (i, &(lo, hi, orig)) in items.iter().enumerate() {
        lows[i] = lo;
        highs[i] = hi;
        max_highs[i] = hi;
        origs[i] = orig;
    }
    let mut bstack: Vec<(usize, usize, u32, bool)> = vec![(0, n, NONE_U32, false)];
    let mut order: Vec<u32> = Vec::with_capacity(n);
    let mut root = NONE_U32;
    while let Some((lo, hi, parent, is_left)) = bstack.pop() {
        if lo >= hi {
            continue;
        }
        let mid = lo + ((hi - lo) >> 1);
        let mu = mid as u32;
        if parent == NONE_U32 {
            root = mu;
        } else if is_left {
            lefts[parent as usize] = mu;
        } else {
            rights[parent as usize] = mu;
        }
        order.push(mu);
        bstack.push((mid + 1, hi, mu, false));
        bstack.push((lo, mid, mu, true));
    }
    for &node in order.iter().rev() {
        let ni = node as usize;
        let mut mh = highs[ni];
        let l = lefts[ni];
        let r = rights[ni];
        if l != NONE_U32 && max_highs[l as usize] > mh {
            mh = max_highs[l as usize];
        }
        if r != NONE_U32 && max_highs[r as usize] > mh {
            mh = max_highs[r as usize];
        }
        max_highs[ni] = mh;
    }
    let mut qstack: Vec<u32> = Vec::new();
    let mut acc = FNV_INIT;
    for q in 0..5000u64 {
        let pt = (mix(q.wrapping_add(0x517cc1b727220a95)) & 16383) as f64;
        let mut count = 0u64;
        let mut xr = 0u64;
        qstack.clear();
        qstack.push(root);
        while let Some(node) = qstack.pop() {
            let ni = node as usize;
            if max_highs[ni] < pt {
                continue;
            }
            if lows[ni] <= pt && pt <= highs[ni] {
                count += 1;
                xr ^= origs[ni] as u64;
            }
            let l = lefts[ni];
            let r = rights[ni];
            if r != NONE_U32 && lows[ni] <= pt {
                qstack.push(r);
            }
            if l != NONE_U32 && max_highs[l as usize] >= pt {
                qstack.push(l);
            }
        }
        acc = fold(fold(acc, count), xr);
    }
    for q in 0..2000u64 {
        let r = mix(q.wrapping_add(0x2545f4914f6cdd1d));
        let q_lo = (r & 16383) as f64;
        let q_hi = q_lo + (1 + ((r >> 16) & 63)) as f64;
        let mut count = 0u64;
        let mut xr = 0u64;
        qstack.clear();
        qstack.push(root);
        while let Some(node) = qstack.pop() {
            let ni = node as usize;
            if max_highs[ni] < q_lo {
                continue;
            }
            if lows[ni] <= q_hi && highs[ni] >= q_lo {
                count += 1;
                xr ^= origs[ni] as u64;
            }
            let l = lefts[ni];
            let rn = rights[ni];
            if rn != NONE_U32 && lows[ni] <= q_hi {
                qstack.push(rn);
            }
            if l != NONE_U32 && max_highs[l as usize] >= q_lo {
                qstack.push(l);
            }
        }
        acc = fold(fold(acc, count), xr);
    }
    acc
}

fn quickselect_2d(
    indices: &mut [u32],
    xs: &[f64],
    ys: &[f64],
    mut lo: usize,
    mut hi: usize,
    target: usize,
    axis: u8,
) {
    while lo < hi {
        let mid = lo + ((hi - lo) >> 1);
        let pivot = if axis == 0 {
            xs[indices[mid] as usize]
        } else {
            ys[indices[mid] as usize]
        };
        indices.swap(mid, hi);
        let mut store = lo;
        for i in lo..hi {
            let v = if axis == 0 {
                xs[indices[i] as usize]
            } else {
                ys[indices[i] as usize]
            };
            if v < pivot {
                indices.swap(store, i);
                store += 1;
            }
        }
        indices.swap(store, hi);
        if store == target {
            return;
        }
        if store < target {
            lo = store + 1;
        } else {
            if store == 0 {
                return;
            }
            hi = store - 1;
        }
    }
}

#[inline(always)]
fn kd_earlier(ad: f64, ao: u32, bd: f64, bo: u32) -> bool {
    ad < bd || (ad == bd && ao < bo)
}

pub fn row_kd_tree_knn() -> u64 {
    let n = 4096usize;
    let mut raw_x = vec![0.0f64; n];
    let mut raw_y = vec![0.0f64; n];
    let mut indices = vec![0u32; n];
    for i in 0..n {
        let r = mix((i as u64).wrapping_add(0x9e3779b97f4a7c15));
        raw_x[i] = (r & 4095) as f64;
        raw_y[i] = ((r >> 12) & 4095) as f64;
        indices[i] = i as u32;
    }
    let mut t_x = vec![0.0f64; n];
    let mut t_y = vec![0.0f64; n];
    let mut t_orig = vec![0u32; n];
    let mut t_axis = vec![0u8; n];
    let mut t_left = vec![NONE_U32; n];
    let mut t_right = vec![NONE_U32; n];
    let mut bstack: Vec<(usize, usize, u32, u32, bool)> = vec![(0, n, 0, NONE_U32, false)];
    let mut root = NONE_U32;
    let mut node_count = 0usize;
    while let Some((lo, hi, depth, parent, is_left)) = bstack.pop() {
        if lo >= hi {
            continue;
        }
        let axis = (depth & 1) as u8;
        let mid = lo + ((hi - lo) >> 1);
        quickselect_2d(&mut indices, &raw_x, &raw_y, lo, hi - 1, mid, axis);
        let orig = indices[mid];
        let nid = node_count;
        node_count += 1;
        t_x[nid] = raw_x[orig as usize];
        t_y[nid] = raw_y[orig as usize];
        t_orig[nid] = orig;
        t_axis[nid] = axis;
        if parent == NONE_U32 {
            root = nid as u32;
        } else if is_left {
            t_left[parent as usize] = nid as u32;
        } else {
            t_right[parent as usize] = nid as u32;
        }
        if mid + 1 < hi {
            bstack.push((mid + 1, hi, depth + 1, nid as u32, false));
        }
        if lo < mid {
            bstack.push((lo, mid, depth + 1, nid as u32, true));
        }
    }
    let mut qstack: Vec<(u32, f64)> = Vec::new();
    let mut acc = FNV_INIT;
    for q in 0..2000u64 {
        let r = mix(q.wrapping_add(0x517cc1b727220a95));
        let qx = (r & 4095) as f64;
        let qy = ((r >> 12) & 4095) as f64;
        let mut best_d = f64::MAX;
        let mut best_o = NONE_U32;
        qstack.clear();
        qstack.push((root, 0.0));
        while let Some((nid, min_sq)) = qstack.pop() {
            if best_o != NONE_U32 && min_sq > best_d {
                continue;
            }
            let ni = nid as usize;
            let dx = qx - t_x[ni];
            let dy = qy - t_y[ni];
            let d_sq = dx * dx + dy * dy;
            let orig = t_orig[ni];
            if best_o == NONE_U32 || kd_earlier(d_sq, orig, best_d, best_o) {
                best_d = d_sq;
                best_o = orig;
            }
            let diff = if t_axis[ni] == 0 { dx } else { dy };
            let plane_sq = diff * diff;
            let (near_c, far_c) = if diff <= 0.0 {
                (t_left[ni], t_right[ni])
            } else {
                (t_right[ni], t_left[ni])
            };
            if far_c != NONE_U32 && plane_sq <= best_d {
                qstack.push((far_c, plane_sq));
            }
            if near_c != NONE_U32 {
                qstack.push((near_c, 0.0));
            }
        }
        acc = fold(fold(acc, best_o as u64), round_to_u64(best_d));
    }
    for q in 0..500u64 {
        let r = mix(q.wrapping_add(0x2545f4914f6cdd1d));
        let qx = (r & 4095) as f64;
        let qy = ((r >> 12) & 4095) as f64;
        let mut top_d = [0.0f64; 5];
        let mut top_o = [0u32; 5];
        let mut top_len = 0usize;
        qstack.clear();
        qstack.push((root, 0.0));
        while let Some((nid, min_sq)) = qstack.pop() {
            if top_len == 5 && min_sq > top_d[4] {
                continue;
            }
            let ni = nid as usize;
            let dx = qx - t_x[ni];
            let dy = qy - t_y[ni];
            let d_sq = dx * dx + dy * dy;
            let orig = t_orig[ni];
            if top_len < 5 || kd_earlier(d_sq, orig, top_d[4], top_o[4]) {
                let mut pos = if top_len < 5 { top_len } else { 4 };
                if top_len < 5 {
                    top_len += 1;
                }
                top_d[pos] = d_sq;
                top_o[pos] = orig;
                while pos > 0 && kd_earlier(top_d[pos], top_o[pos], top_d[pos - 1], top_o[pos - 1])
                {
                    top_d.swap(pos, pos - 1);
                    top_o.swap(pos, pos - 1);
                    pos -= 1;
                }
            }
            let diff = if t_axis[ni] == 0 { dx } else { dy };
            let plane_sq = diff * diff;
            let (near_c, far_c) = if diff <= 0.0 {
                (t_left[ni], t_right[ni])
            } else {
                (t_right[ni], t_left[ni])
            };
            if far_c != NONE_U32 && (top_len < 5 || plane_sq <= top_d[4]) {
                qstack.push((far_c, plane_sq));
            }
            if near_c != NONE_U32 {
                qstack.push((near_c, 0.0));
            }
        }
        for j in 0..top_len {
            acc = fold(fold(acc, top_o[j] as u64), round_to_u64(top_d[j]));
        }
    }
    let mut rstack: Vec<u32> = Vec::new();
    let rad_sq = 128.0f64 * 128.0f64;
    for q in 0..500u64 {
        let r = mix(q.wrapping_add(0x3c6ef372fe94f82b));
        let qx = (r & 4095) as f64;
        let qy = ((r >> 12) & 4095) as f64;
        let mut count = 0u64;
        let mut xr = 0u64;
        rstack.clear();
        rstack.push(root);
        while let Some(nid) = rstack.pop() {
            let ni = nid as usize;
            let dx = qx - t_x[ni];
            let dy = qy - t_y[ni];
            if dx * dx + dy * dy <= rad_sq {
                count += 1;
                xr ^= t_orig[ni] as u64;
            }
            let diff = if t_axis[ni] == 0 { dx } else { dy };
            let (near_c, far_c) = if diff <= 0.0 {
                (t_left[ni], t_right[ni])
            } else {
                (t_right[ni], t_left[ni])
            };
            if far_c != NONE_U32 && diff * diff <= rad_sq {
                rstack.push(far_c);
            }
            if near_c != NONE_U32 {
                rstack.push(near_c);
            }
        }
        acc = fold(fold(acc, count), xr);
    }
    acc
}

#[inline(always)]
fn make_cluster_hash(idx: u64, seed: u64) -> u64 {
    let base = mix((idx & 15).wrapping_add(0x9e3779b97f4a7c15));
    let r = mix(idx.wrapping_add(seed));
    let f0 = 1u64 << (r & 63);
    let f1 = 1u64 << ((r >> 8) & 63);
    let f2 = 1u64 << ((r >> 16) & 63);
    let f3 = 1u64 << ((r >> 24) & 63);
    base ^ f0 ^ f1 ^ f2 ^ f3
}

pub fn row_bk_tree_hamming() -> u64 {
    let n = 2048usize;
    let mut keys = vec![0u64; n];
    let mut vals = vec![0u64; n];
    let mut first_edge = vec![NONE_U32; n];
    let mut edge_dist = vec![0u32; n];
    let mut edge_child = vec![0u32; n];
    let mut edge_next = vec![0u32; n];
    let mut node_count = 0usize;
    let mut edge_count = 0usize;
    let mut acc = FNV_INIT;
    for i in 0..n {
        let key = make_cluster_hash(i as u64, 0x1122334455667788);
        if node_count == 0 {
            keys[0] = key;
            vals[0] = i as u64;
            first_edge[0] = NONE_U32;
            node_count = 1;
            acc = fold(acc, 0);
            continue;
        }
        let mut cur = 0usize;
        let mut updated = false;
        loop {
            let d = (key ^ keys[cur]).count_ones();
            if d == 0 {
                vals[cur] = i as u64;
                updated = true;
                break;
            }
            let mut e = first_edge[cur];
            let mut found = NONE_U32;
            while e != NONE_U32 {
                if edge_dist[e as usize] == d {
                    found = edge_child[e as usize];
                    break;
                }
                e = edge_next[e as usize];
            }
            if found != NONE_U32 {
                cur = found as usize;
            } else {
                let nid = node_count;
                node_count += 1;
                keys[nid] = key;
                vals[nid] = i as u64;
                first_edge[nid] = NONE_U32;
                let eid = edge_count;
                edge_count += 1;
                edge_dist[eid] = d;
                edge_child[eid] = nid as u32;
                edge_next[eid] = first_edge[cur];
                first_edge[cur] = eid as u32;
                break;
            }
        }
        acc = fold(acc, if updated { 1 } else { 0 });
    }
    let mut stack: Vec<u32> = Vec::new();
    for q in 0..1000u64 {
        let query = make_cluster_hash(q, 0x7766554433221100);
        let mut count = 0u64;
        let mut xr = 0u64;
        stack.clear();
        stack.push(0);
        while let Some(nid) = stack.pop() {
            let ni = nid as usize;
            let d = (query ^ keys[ni]).count_ones();
            if d <= 8 {
                count += 1;
                xr ^= (d as u64) ^ vals[ni];
            }
            let lo = d.saturating_sub(8);
            let hi = d + 8;
            let mut e = first_edge[ni];
            while e != NONE_U32 {
                let ed = edge_dist[e as usize];
                if ed >= lo && ed <= hi {
                    stack.push(edge_child[e as usize]);
                }
                e = edge_next[e as usize];
            }
        }
        acc = fold(fold(acc, count), xr);
    }
    acc
}

#[inline(always)]
fn l1_dist4(coords: &[f64], idx: usize, q0: f64, q1: f64, q2: f64, q3: f64) -> f64 {
    let b = idx * 4;
    (coords[b] - q0).abs()
        + (coords[b + 1] - q1).abs()
        + (coords[b + 2] - q2).abs()
        + (coords[b + 3] - q3).abs()
}

fn quickselect_vp(
    indices: &mut [u32],
    dists: &mut [f64],
    mut lo: usize,
    mut hi: usize,
    target: usize,
) {
    while lo < hi {
        let mid = lo + ((hi - lo) >> 1);
        let pivot = dists[mid];
        indices.swap(mid, hi);
        dists.swap(mid, hi);
        let mut store = lo;
        for i in lo..hi {
            if dists[i] < pivot {
                indices.swap(store, i);
                dists.swap(store, i);
                store += 1;
            }
        }
        indices.swap(store, hi);
        dists.swap(store, hi);
        if store == target {
            return;
        }
        if store < target {
            lo = store + 1;
        } else {
            if store == 0 {
                return;
            }
            hi = store - 1;
        }
    }
}

pub fn row_vp_tree_metric() -> u64 {
    let n = 2048usize;
    let mut coords = vec![0.0f64; n * 4];
    let mut indices = vec![0u32; n];
    let mut dists = vec![0.0f64; n];
    for i in 0..n {
        let r = mix((i as u64).wrapping_add(0x9e3779b97f4a7c15));
        let b = i * 4;
        coords[b] = (r & 255) as f64;
        coords[b + 1] = ((r >> 8) & 255) as f64;
        coords[b + 2] = ((r >> 16) & 255) as f64;
        coords[b + 3] = ((r >> 24) & 255) as f64;
        indices[i] = i as u32;
    }
    let mut vp_orig = vec![0u32; n];
    let mut vp_tau = vec![0.0f64; n];
    let mut vp_left = vec![NONE_U32; n];
    let mut vp_right = vec![NONE_U32; n];
    let mut bstack: Vec<(usize, usize, u32, bool)> = vec![(0, n, NONE_U32, false)];
    let mut root = NONE_U32;
    let mut node_count = 0usize;
    while let Some((lo, hi, parent, is_left)) = bstack.pop() {
        if lo >= hi {
            continue;
        }
        let orig = indices[lo];
        let nid = node_count;
        node_count += 1;
        vp_orig[nid] = orig;
        vp_tau[nid] = 0.0;
        if parent == NONE_U32 {
            root = nid as u32;
        } else if is_left {
            vp_left[parent as usize] = nid as u32;
        } else {
            vp_right[parent as usize] = nid as u32;
        }
        let rest_lo = lo + 1;
        if rest_lo >= hi {
            continue;
        }
        let b = (orig as usize) * 4;
        let (p0, p1, p2, p3) = (coords[b], coords[b + 1], coords[b + 2], coords[b + 3]);
        for i in rest_lo..hi {
            dists[i] = l1_dist4(&coords, indices[i] as usize, p0, p1, p2, p3);
        }
        let mid = rest_lo + ((hi - rest_lo) >> 1);
        quickselect_vp(&mut indices, &mut dists, rest_lo, hi - 1, mid);
        vp_tau[nid] = dists[mid];
        if mid < hi {
            bstack.push((mid, hi, nid as u32, false));
        }
        if rest_lo < mid {
            bstack.push((rest_lo, mid, nid as u32, true));
        }
    }
    let mut qstack: Vec<u32> = Vec::new();
    let mut acc = FNV_INIT;
    for q in 0..500u64 {
        let r = mix(q.wrapping_add(0x517cc1b727220a95));
        let q0 = (r & 255) as f64;
        let q1 = ((r >> 8) & 255) as f64;
        let q2 = ((r >> 16) & 255) as f64;
        let q3 = ((r >> 24) & 255) as f64;
        let mut top_d = [0.0f64; 5];
        let mut top_o = [0u32; 5];
        let mut top_len = 0usize;
        qstack.clear();
        qstack.push(root);
        while let Some(nid) = qstack.pop() {
            let ni = nid as usize;
            let orig = vp_orig[ni];
            let d = l1_dist4(&coords, orig as usize, q0, q1, q2, q3);
            if top_len < 5 || kd_earlier(d, orig, top_d[4], top_o[4]) {
                let mut pos = if top_len < 5 { top_len } else { 4 };
                if top_len < 5 {
                    top_len += 1;
                }
                top_d[pos] = d;
                top_o[pos] = orig;
                while pos > 0 && kd_earlier(top_d[pos], top_o[pos], top_d[pos - 1], top_o[pos - 1])
                {
                    top_d.swap(pos, pos - 1);
                    top_o.swap(pos, pos - 1);
                    pos -= 1;
                }
            }
            let l = vp_left[ni];
            let rn = vp_right[ni];
            if l == NONE_U32 && rn == NONE_U32 {
                continue;
            }
            let tau = vp_tau[ni];
            let bound = if top_len == 5 { top_d[4] } else { f64::MAX };
            if d < tau {
                if rn != NONE_U32 && (top_len < 5 || d + bound >= tau) {
                    qstack.push(rn);
                }
                if l != NONE_U32 && (top_len < 5 || d - bound <= tau) {
                    qstack.push(l);
                }
            } else {
                if l != NONE_U32 && (top_len < 5 || d - bound <= tau) {
                    qstack.push(l);
                }
                if rn != NONE_U32 && (top_len < 5 || d + bound >= tau) {
                    qstack.push(rn);
                }
            }
        }
        for j in 0..top_len {
            acc = fold(fold(acc, top_o[j] as u64), round_to_u64(top_d[j]));
        }
    }
    for q in 0..500u64 {
        let r = mix(q.wrapping_add(0x2545f4914f6cdd1d));
        let q0 = (r & 255) as f64;
        let q1 = ((r >> 8) & 255) as f64;
        let q2 = ((r >> 16) & 255) as f64;
        let q3 = ((r >> 24) & 255) as f64;
        let radius = 120.0f64;
        let mut count = 0u64;
        let mut xr = 0u64;
        qstack.clear();
        qstack.push(root);
        while let Some(nid) = qstack.pop() {
            let ni = nid as usize;
            let orig = vp_orig[ni];
            let d = l1_dist4(&coords, orig as usize, q0, q1, q2, q3);
            if d <= radius {
                count += 1;
                xr ^= orig as u64;
            }
            let l = vp_left[ni];
            let rn = vp_right[ni];
            let tau = vp_tau[ni];
            if rn != NONE_U32 && d + radius >= tau {
                qstack.push(rn);
            }
            if l != NONE_U32 && d - radius <= tau {
                qstack.push(l);
            }
        }
        acc = fold(fold(acc, count), xr);
    }
    acc
}
