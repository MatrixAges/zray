const FNV_INIT: u64 = 0xcbf29ce484222325;
const FNV_PRIME: u64 = 0x100000001b3;
const NONE_NODE: u32 = u32::MAX;
const MAX_KEYS: usize = 15;
const MIN_KEYS: usize = 7;
const KEY_STRIDE: usize = 15;
const CHILD_STRIDE: usize = 16;
const SKIP_MAX_LEVEL: usize = 16;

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
fn key_shift_u64(k: i64) -> u64 {
    (k + 65536) as u64
}

#[derive(Clone, Copy)]
struct BNodeMeta {
    len: usize,
    subtree_size: u32,
    is_leaf: bool,
}

fn b_find_pos(keys: &[i64], node: u32, len: usize, key: i64) -> usize {
    let base = (node as usize) * KEY_STRIDE;
    let mut lo = 0usize;
    let mut hi = len;
    while lo < hi {
        let mid = lo + ((hi - lo) >> 1);
        if keys[base + mid] < key {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    lo
}

fn b_find_upper(keys: &[i64], node: u32, len: usize, key: i64) -> usize {
    let base = (node as usize) * KEY_STRIDE;
    let mut lo = 0usize;
    let mut hi = len;
    while lo < hi {
        let mid = lo + ((hi - lo) >> 1);
        if keys[base + mid] <= key {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    lo
}

struct OrderedMapU64 {
    node_meta: Vec<BNodeMeta>,
    node_keys: Vec<i64>,
    node_vals: Vec<u32>,
    node_children: Vec<u32>,
    free_nodes: Vec<u32>,
    values: Vec<Option<u64>>,
    free_vals: Vec<u32>,
    root: u32,
    size: u64,
}

impl OrderedMapU64 {
    fn new() -> Self {
        Self {
            node_meta: Vec::new(),
            node_keys: Vec::new(),
            node_vals: Vec::new(),
            node_children: Vec::new(),
            free_nodes: Vec::new(),
            values: Vec::new(),
            free_vals: Vec::new(),
            root: NONE_NODE,
            size: 0,
        }
    }

    fn alloc_node(&mut self, is_leaf: bool) -> u32 {
        if let Some(reused) = self.free_nodes.pop() {
            let idx = reused as usize;
            self.node_meta[idx] = BNodeMeta {
                len: 0,
                subtree_size: 0,
                is_leaf,
            };
            let kb = idx * KEY_STRIDE;
            let cb = idx * CHILD_STRIDE;
            self.node_keys[kb..kb + KEY_STRIDE].fill(0);
            self.node_vals[kb..kb + KEY_STRIDE].fill(NONE_NODE);
            self.node_children[cb..cb + CHILD_STRIDE].fill(NONE_NODE);
            return reused;
        }
        let idx = self.node_meta.len() as u32;
        self.node_meta.push(BNodeMeta {
            len: 0,
            subtree_size: 0,
            is_leaf,
        });
        self.node_keys.resize(self.node_keys.len() + KEY_STRIDE, 0);
        self.node_vals
            .resize(self.node_vals.len() + KEY_STRIDE, NONE_NODE);
        self.node_children
            .resize(self.node_children.len() + CHILD_STRIDE, NONE_NODE);
        idx
    }

    fn alloc_val(&mut self, value: u64) -> u32 {
        if let Some(reused) = self.free_vals.pop() {
            self.values[reused as usize] = Some(value);
            return reused;
        }
        let idx = self.values.len() as u32;
        self.values.push(Some(value));
        idx
    }

    fn free_val(&mut self, vslot: u32) -> Option<u64> {
        if vslot == NONE_NODE {
            return None;
        }
        let out = self.values[vslot as usize].take();
        self.free_vals.push(vslot);
        out
    }

    fn recompute_size(&mut self, node: u32) {
        let ni = node as usize;
        let len = self.node_meta[ni].len;
        let is_leaf = self.node_meta[ni].is_leaf;
        let mut total = len as u32;
        if !is_leaf {
            let cb = ni * CHILD_STRIDE;
            for i in 0..=len {
                let c = self.node_children[cb + i];
                if c != NONE_NODE {
                    total += self.node_meta[c as usize].subtree_size;
                }
            }
        }
        self.node_meta[ni].subtree_size = total;
    }

    fn split_child(&mut self, parent: u32, idx: usize) {
        let pb = (parent as usize) * KEY_STRIDE;
        let pc = (parent as usize) * CHILD_STRIDE;
        let left = self.node_children[pc + idx];
        let left_leaf = self.node_meta[left as usize].is_leaf;
        let right = self.alloc_node(left_leaf);
        let lb = (left as usize) * KEY_STRIDE;
        let lc = (left as usize) * CHILD_STRIDE;
        let rb = (right as usize) * KEY_STRIDE;
        let rc = (right as usize) * CHILD_STRIDE;

        for j in 0..MIN_KEYS {
            self.node_keys[rb + j] = self.node_keys[lb + MIN_KEYS + 1 + j];
            self.node_vals[rb + j] = self.node_vals[lb + MIN_KEYS + 1 + j];
            self.node_keys[lb + MIN_KEYS + 1 + j] = 0;
            self.node_vals[lb + MIN_KEYS + 1 + j] = NONE_NODE;
        }
        if !left_leaf {
            for j in 0..=MIN_KEYS {
                self.node_children[rc + j] = self.node_children[lc + MIN_KEYS + 1 + j];
                self.node_children[lc + MIN_KEYS + 1 + j] = NONE_NODE;
            }
        }

        let promoted_k = self.node_keys[lb + MIN_KEYS];
        let promoted_v = self.node_vals[lb + MIN_KEYS];
        self.node_keys[lb + MIN_KEYS] = 0;
        self.node_vals[lb + MIN_KEYS] = NONE_NODE;
        self.node_meta[left as usize].len = MIN_KEYS;
        self.node_meta[right as usize].len = MIN_KEYS;

        let plen = self.node_meta[parent as usize].len;
        let mut s = plen;
        while s > idx {
            self.node_keys[pb + s] = self.node_keys[pb + s - 1];
            self.node_vals[pb + s] = self.node_vals[pb + s - 1];
            self.node_children[pc + s + 1] = self.node_children[pc + s];
            s -= 1;
        }
        self.node_keys[pb + idx] = promoted_k;
        self.node_vals[pb + idx] = promoted_v;
        self.node_children[pc + idx + 1] = right;
        self.node_meta[parent as usize].len = plen + 1;

        self.recompute_size(left);
        self.recompute_size(right);
        self.recompute_size(parent);
    }

    fn get(&self, key: i64) -> Option<u64> {
        let mut cur = self.root;
        while cur != NONE_NODE {
            let meta = self.node_meta[cur as usize];
            let pos = b_find_pos(&self.node_keys, cur, meta.len, key);
            let kb = (cur as usize) * KEY_STRIDE;
            if pos < meta.len && self.node_keys[kb + pos] == key {
                let vslot = self.node_vals[kb + pos];
                return if vslot == NONE_NODE {
                    None
                } else {
                    self.values[vslot as usize]
                };
            }
            if meta.is_leaf {
                return None;
            }
            cur = self.node_children[(cur as usize) * CHILD_STRIDE + pos];
        }
        None
    }

    fn put(&mut self, key: i64, value: u64) -> bool {
        if self.root == NONE_NODE {
            let root = self.alloc_node(true);
            let vslot = self.alloc_val(value);
            let kb = (root as usize) * KEY_STRIDE;
            self.node_keys[kb] = key;
            self.node_vals[kb] = vslot;
            self.node_meta[root as usize] = BNodeMeta {
                len: 1,
                subtree_size: 1,
                is_leaf: true,
            };
            self.root = root;
            self.size = 1;
            return false;
        }

        if self.node_meta[self.root as usize].len == MAX_KEYS {
            let old_root = self.root;
            let new_root = self.alloc_node(false);
            self.node_children[(new_root as usize) * CHILD_STRIDE] = old_root;
            self.root = new_root;
            self.split_child(new_root, 0);
        }

        let mut path = [0u32; 32];
        let mut path_len = 0usize;
        let mut cur = self.root;
        loop {
            let meta = self.node_meta[cur as usize];
            let mut pos = b_find_pos(&self.node_keys, cur, meta.len, key);
            let kb = (cur as usize) * KEY_STRIDE;
            if pos < meta.len && self.node_keys[kb + pos] == key {
                let vslot = self.node_vals[kb + pos];
                self.values[vslot as usize] = Some(value);
                return true;
            }
            if meta.is_leaf {
                let vslot = self.alloc_val(value);
                let mut i = meta.len;
                while i > pos {
                    self.node_keys[kb + i] = self.node_keys[kb + i - 1];
                    self.node_vals[kb + i] = self.node_vals[kb + i - 1];
                    i -= 1;
                }
                self.node_keys[kb + pos] = key;
                self.node_vals[kb + pos] = vslot;
                self.node_meta[cur as usize].len = meta.len + 1;
                self.node_meta[cur as usize].subtree_size += 1;
                for &p in &path[..path_len] {
                    self.node_meta[p as usize].subtree_size += 1;
                }
                self.size += 1;
                return false;
            }
            let cb = (cur as usize) * CHILD_STRIDE;
            let child = self.node_children[cb + pos];
            if self.node_meta[child as usize].len == MAX_KEYS {
                self.split_child(cur, pos);
                let promoted = self.node_keys[kb + pos];
                if key == promoted {
                    let vslot = self.node_vals[kb + pos];
                    self.values[vslot as usize] = Some(value);
                    return true;
                }
                if key > promoted {
                    pos += 1;
                }
            }
            path[path_len] = cur;
            path_len += 1;
            cur = self.node_children[cb + pos];
        }
    }

    fn borrow_prev(&mut self, parent: u32, pos: usize) {
        let pb = (parent as usize) * KEY_STRIDE;
        let pc = (parent as usize) * CHILD_STRIDE;
        let child = self.node_children[pc + pos];
        let sib = self.node_children[pc + pos - 1];
        let clen = self.node_meta[child as usize].len;
        let slen = self.node_meta[sib as usize].len;
        let cb = (child as usize) * KEY_STRIDE;
        let cc = (child as usize) * CHILD_STRIDE;
        let sb = (sib as usize) * KEY_STRIDE;
        let sc = (sib as usize) * CHILD_STRIDE;

        let mut i = clen;
        while i > 0 {
            self.node_keys[cb + i] = self.node_keys[cb + i - 1];
            self.node_vals[cb + i] = self.node_vals[cb + i - 1];
            i -= 1;
        }
        if !self.node_meta[child as usize].is_leaf {
            let mut j = clen + 1;
            while j > 0 {
                self.node_children[cc + j] = self.node_children[cc + j - 1];
                j -= 1;
            }
            self.node_children[cc] = self.node_children[sc + slen];
            self.node_children[sc + slen] = NONE_NODE;
        }
        self.node_keys[cb] = self.node_keys[pb + pos - 1];
        self.node_vals[cb] = self.node_vals[pb + pos - 1];
        self.node_keys[pb + pos - 1] = self.node_keys[sb + slen - 1];
        self.node_vals[pb + pos - 1] = self.node_vals[sb + slen - 1];
        self.node_keys[sb + slen - 1] = 0;
        self.node_vals[sb + slen - 1] = NONE_NODE;
        self.node_meta[child as usize].len = clen + 1;
        self.node_meta[sib as usize].len = slen - 1;
        self.recompute_size(sib);
        self.recompute_size(child);
        self.recompute_size(parent);
    }

    fn borrow_next(&mut self, parent: u32, pos: usize) {
        let pb = (parent as usize) * KEY_STRIDE;
        let pc = (parent as usize) * CHILD_STRIDE;
        let child = self.node_children[pc + pos];
        let sib = self.node_children[pc + pos + 1];
        let clen = self.node_meta[child as usize].len;
        let slen = self.node_meta[sib as usize].len;
        let cb = (child as usize) * KEY_STRIDE;
        let cc = (child as usize) * CHILD_STRIDE;
        let sb = (sib as usize) * KEY_STRIDE;
        let sc = (sib as usize) * CHILD_STRIDE;

        self.node_keys[cb + clen] = self.node_keys[pb + pos];
        self.node_vals[cb + clen] = self.node_vals[pb + pos];
        self.node_keys[pb + pos] = self.node_keys[sb];
        self.node_vals[pb + pos] = self.node_vals[sb];
        for i in 0..(slen - 1) {
            self.node_keys[sb + i] = self.node_keys[sb + i + 1];
            self.node_vals[sb + i] = self.node_vals[sb + i + 1];
        }
        self.node_keys[sb + slen - 1] = 0;
        self.node_vals[sb + slen - 1] = NONE_NODE;
        if !self.node_meta[child as usize].is_leaf {
            self.node_children[cc + clen + 1] = self.node_children[sc];
            for i in 0..slen {
                self.node_children[sc + i] = self.node_children[sc + i + 1];
            }
            self.node_children[sc + slen] = NONE_NODE;
        }
        self.node_meta[child as usize].len = clen + 1;
        self.node_meta[sib as usize].len = slen - 1;
        self.recompute_size(sib);
        self.recompute_size(child);
        self.recompute_size(parent);
    }

    fn merge_children(&mut self, parent: u32, idx: usize) {
        let pb = (parent as usize) * KEY_STRIDE;
        let pc = (parent as usize) * CHILD_STRIDE;
        let left = self.node_children[pc + idx];
        let right = self.node_children[pc + idx + 1];
        let llen = self.node_meta[left as usize].len;
        let rlen = self.node_meta[right as usize].len;
        let lb = (left as usize) * KEY_STRIDE;
        let lc = (left as usize) * CHILD_STRIDE;
        let rb = (right as usize) * KEY_STRIDE;
        let rc = (right as usize) * CHILD_STRIDE;

        self.node_keys[lb + llen] = self.node_keys[pb + idx];
        self.node_vals[lb + llen] = self.node_vals[pb + idx];
        for i in 0..rlen {
            self.node_keys[lb + llen + 1 + i] = self.node_keys[rb + i];
            self.node_vals[lb + llen + 1 + i] = self.node_vals[rb + i];
            self.node_keys[rb + i] = 0;
            self.node_vals[rb + i] = NONE_NODE;
        }
        if !self.node_meta[left as usize].is_leaf {
            for i in 0..=rlen {
                self.node_children[lc + llen + 1 + i] = self.node_children[rc + i];
                self.node_children[rc + i] = NONE_NODE;
            }
        }
        self.node_meta[left as usize].len = llen + 1 + rlen;
        self.node_meta[right as usize].len = 0;
        self.node_meta[right as usize].subtree_size = 0;
        self.free_nodes.push(right);

        let plen = self.node_meta[parent as usize].len;
        for s in idx..(plen - 1) {
            self.node_keys[pb + s] = self.node_keys[pb + s + 1];
            self.node_vals[pb + s] = self.node_vals[pb + s + 1];
            self.node_children[pc + s + 1] = self.node_children[pc + s + 2];
        }
        self.node_keys[pb + plen - 1] = 0;
        self.node_vals[pb + plen - 1] = NONE_NODE;
        self.node_children[pc + plen] = NONE_NODE;
        self.node_meta[parent as usize].len = plen - 1;
        self.recompute_size(left);
        self.recompute_size(parent);
    }

    fn peek_extreme(&self, start: u32, go_right: bool) -> (i64, u32) {
        let mut cur = start;
        while !self.node_meta[cur as usize].is_leaf {
            let idx = if go_right {
                self.node_meta[cur as usize].len
            } else {
                0
            };
            cur = self.node_children[(cur as usize) * CHILD_STRIDE + idx];
        }
        let idx = if go_right {
            self.node_meta[cur as usize].len - 1
        } else {
            0
        };
        let kb = (cur as usize) * KEY_STRIDE;
        (self.node_keys[kb + idx], self.node_vals[kb + idx])
    }

    fn delete_key(&mut self, key: i64) -> Option<u64> {
        if self.root == NONE_NODE {
            return None;
        }
        let mut path = [0u32; 32];
        let mut path_len = 0usize;
        let mut cur = self.root;
        let mut target = key;
        let mut removing_moved = false;
        let mut removed_val: Option<u64> = None;

        loop {
            let meta = self.node_meta[cur as usize];
            let pos = b_find_pos(&self.node_keys, cur, meta.len, target);
            let kb = (cur as usize) * KEY_STRIDE;
            let cb = (cur as usize) * CHILD_STRIDE;
            let hit = pos < meta.len && self.node_keys[kb + pos] == target;

            if meta.is_leaf {
                if hit {
                    let vslot = self.node_vals[kb + pos];
                    for i in pos..(meta.len - 1) {
                        self.node_keys[kb + i] = self.node_keys[kb + i + 1];
                        self.node_vals[kb + i] = self.node_vals[kb + i + 1];
                    }
                    self.node_keys[kb + meta.len - 1] = 0;
                    self.node_vals[kb + meta.len - 1] = NONE_NODE;
                    self.node_meta[cur as usize].len = meta.len - 1;
                    self.node_meta[cur as usize].subtree_size -= 1;
                    if !removing_moved {
                        removed_val = self.free_val(vslot);
                    }
                    for &p in &path[..path_len] {
                        self.node_meta[p as usize].subtree_size -= 1;
                    }
                    self.size -= 1;
                    if cur == self.root && self.node_meta[cur as usize].len == 0 {
                        self.free_nodes.push(cur);
                        self.root = NONE_NODE;
                    }
                }
                return removed_val;
            }

            if hit {
                let left = self.node_children[cb + pos];
                let right = self.node_children[cb + pos + 1];
                if self.node_meta[left as usize].len > MIN_KEYS {
                    let (pk, pv) = self.peek_extreme(left, true);
                    if !removing_moved {
                        let old_vs = self.node_vals[kb + pos];
                        removed_val = self.free_val(old_vs);
                    }
                    self.node_keys[kb + pos] = pk;
                    self.node_vals[kb + pos] = pv;
                    path[path_len] = cur;
                    path_len += 1;
                    target = pk;
                    removing_moved = true;
                    cur = left;
                } else if self.node_meta[right as usize].len > MIN_KEYS {
                    let (sk, sv) = self.peek_extreme(right, false);
                    if !removing_moved {
                        let old_vs = self.node_vals[kb + pos];
                        removed_val = self.free_val(old_vs);
                    }
                    self.node_keys[kb + pos] = sk;
                    self.node_vals[kb + pos] = sv;
                    path[path_len] = cur;
                    path_len += 1;
                    target = sk;
                    removing_moved = true;
                    cur = right;
                } else {
                    self.merge_children(cur, pos);
                    if cur == self.root && self.node_meta[cur as usize].len == 0 {
                        self.root = left;
                        self.free_nodes.push(cur);
                        path_len = 0;
                    } else {
                        path[path_len] = cur;
                        path_len += 1;
                    }
                    cur = left;
                }
            } else {
                let child = self.node_children[cb + pos];
                if self.node_meta[child as usize].len > MIN_KEYS {
                    path[path_len] = cur;
                    path_len += 1;
                    cur = child;
                } else if pos > 0
                    && self.node_meta[self.node_children[cb + pos - 1] as usize].len > MIN_KEYS
                {
                    self.borrow_prev(cur, pos);
                    path[path_len] = cur;
                    path_len += 1;
                    cur = self.node_children[cb + pos];
                } else if pos < meta.len
                    && self.node_meta[self.node_children[cb + pos + 1] as usize].len > MIN_KEYS
                {
                    self.borrow_next(cur, pos);
                    path[path_len] = cur;
                    path_len += 1;
                    cur = self.node_children[cb + pos];
                } else {
                    let merge_idx = if pos < meta.len { pos } else { pos - 1 };
                    self.merge_children(cur, merge_idx);
                    let merged = self.node_children[cb + merge_idx];
                    if cur == self.root && self.node_meta[cur as usize].len == 0 {
                        self.root = merged;
                        self.free_nodes.push(cur);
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

    fn lower_bound(&self, key: i64) -> Option<(i64, u64)> {
        if self.root == NONE_NODE {
            return None;
        }
        let mut cur = self.root;
        let mut best_node = NONE_NODE;
        let mut best_idx = 0usize;
        loop {
            let meta = self.node_meta[cur as usize];
            let pos = b_find_pos(&self.node_keys, cur, meta.len, key);
            let kb = (cur as usize) * KEY_STRIDE;
            if pos < meta.len {
                best_node = cur;
                best_idx = pos;
                if self.node_keys[kb + pos] == key {
                    break;
                }
            }
            if meta.is_leaf {
                break;
            }
            cur = self.node_children[(cur as usize) * CHILD_STRIDE + pos];
        }
        if best_node == NONE_NODE {
            return None;
        }
        let kb = (best_node as usize) * KEY_STRIDE;
        let vslot = self.node_vals[kb + best_idx];
        if vslot == NONE_NODE {
            return None;
        }
        self.values[vslot as usize].map(|v| (self.node_keys[kb + best_idx], v))
    }

    fn select_by_rank(&self, rank: u64) -> Option<(i64, u64)> {
        if self.root == NONE_NODE || rank >= self.size {
            return None;
        }
        let mut cur = self.root;
        let mut rem = rank;
        loop {
            let meta = self.node_meta[cur as usize];
            let cb = (cur as usize) * CHILD_STRIDE;
            let mut i = 0usize;
            let mut found = false;
            while i < meta.len {
                let left_sz = if meta.is_leaf {
                    0u64
                } else {
                    let c = self.node_children[cb + i];
                    if c == NONE_NODE {
                        0u64
                    } else {
                        self.node_meta[c as usize].subtree_size as u64
                    }
                };
                if rem < left_sz {
                    break;
                }
                if rem == left_sz {
                    found = true;
                    break;
                }
                rem -= left_sz + 1;
                i += 1;
            }
            if found {
                let kb = (cur as usize) * KEY_STRIDE;
                let vslot = self.node_vals[kb + i];
                if vslot == NONE_NODE {
                    return None;
                }
                return self.values[vslot as usize].map(|v| (self.node_keys[kb + i], v));
            }
            if meta.is_leaf {
                return None;
            }
            cur = self.node_children[cb + i];
        }
    }

    fn rank_of(&self, key: i64) -> u64 {
        if self.root == NONE_NODE {
            return 0;
        }
        let mut cur = self.root;
        let mut acc = 0u64;
        loop {
            let meta = self.node_meta[cur as usize];
            let pos = b_find_pos(&self.node_keys, cur, meta.len, key);
            let kb = (cur as usize) * KEY_STRIDE;
            let cb = (cur as usize) * CHILD_STRIDE;
            for i in 0..pos {
                let csz = if meta.is_leaf {
                    0u64
                } else {
                    let c = self.node_children[cb + i];
                    if c == NONE_NODE {
                        0u64
                    } else {
                        self.node_meta[c as usize].subtree_size as u64
                    }
                };
                acc += 1 + csz;
            }
            if pos < meta.len && self.node_keys[kb + pos] == key {
                if !meta.is_leaf {
                    let c = self.node_children[cb + pos];
                    if c != NONE_NODE {
                        acc += self.node_meta[c as usize].subtree_size as u64;
                    }
                }
                return acc;
            }
            if meta.is_leaf {
                return acc;
            }
            cur = self.node_children[cb + pos];
        }
    }

    fn fold_range(&self, lo: i64, hi: i64, acc0: u64) -> u64 {
        if self.root == NONE_NODE || lo > hi {
            return acc0;
        }
        let mut sn = [0u32; 32];
        let mut si = [0usize; 32];
        let mut sp = 0usize;
        let mut cur = self.root;
        while cur != NONE_NODE {
            let meta = self.node_meta[cur as usize];
            let pos = b_find_pos(&self.node_keys, cur, meta.len, lo);
            if pos < meta.len {
                sn[sp] = cur;
                si[sp] = pos;
                sp += 1;
            }
            let hit = pos < meta.len && self.node_keys[(cur as usize) * KEY_STRIDE + pos] == lo;
            if hit || meta.is_leaf {
                break;
            }
            cur = self.node_children[(cur as usize) * CHILD_STRIDE + pos];
        }
        let mut acc = acc0;
        while sp > 0 {
            sp -= 1;
            let node = sn[sp];
            let idx = si[sp];
            let kb = (node as usize) * KEY_STRIDE;
            let k = self.node_keys[kb + idx];
            if k > hi {
                break;
            }
            let vslot = self.node_vals[kb + idx];
            if vslot != NONE_NODE {
                if let Some(val) = self.values[vslot as usize] {
                    acc = fold(acc, key_shift_u64(k) ^ val);
                }
            }
            let meta = self.node_meta[node as usize];
            let next_idx = idx + 1;
            if next_idx < meta.len {
                sn[sp] = node;
                si[sp] = next_idx;
                sp += 1;
            }
            if !meta.is_leaf {
                let mut ch = self.node_children[(node as usize) * CHILD_STRIDE + next_idx];
                while ch != NONE_NODE {
                    sn[sp] = ch;
                    si[sp] = 0;
                    sp += 1;
                    if self.node_meta[ch as usize].is_leaf {
                        break;
                    }
                    ch = self.node_children[(ch as usize) * CHILD_STRIDE];
                }
            }
        }
        acc
    }
}

pub fn row_ordered_map_btree() -> u64 {
    let mut m = OrderedMapU64::new();
    let mut acc = FNV_INIT;
    for i in 0..40_000u64 {
        let r = mix(i.wrapping_add(0x9e3779b97f4a7c15));
        let key = ((r & 32767) as i64) - 16384;
        let op = r & 3;
        if op < 2 {
            let upd = m.put(key, r);
            acc = fold(acc, if upd { 1 } else { 0 });
        } else if op == 2 {
            acc = fold(acc, m.get(key).unwrap_or(0));
        } else {
            acc = fold(acc, m.delete_key(key).unwrap_or(0));
        }
        if (i & 31) == 0 && m.size > 0 {
            if let Some((lk, lv)) = m.lower_bound(key) {
                acc = fold(acc, key_shift_u64(lk) ^ lv);
            }
            if let Some((sk, sv)) = m.select_by_rank((r >> 20) % m.size) {
                acc = fold(acc, key_shift_u64(sk) ^ sv);
            }
            acc = fold(acc, m.rank_of(key));
        }
    }
    acc = m.fold_range(-4096, 4096, acc);
    fold(acc, m.size)
}

struct OrderedSetI64 {
    node_meta: Vec<BNodeMeta>,
    node_keys: Vec<i64>,
    node_children: Vec<u32>,
    free_nodes: Vec<u32>,
    root: u32,
    size: u64,
}

impl OrderedSetI64 {
    fn new() -> Self {
        Self {
            node_meta: Vec::new(),
            node_keys: Vec::new(),
            node_children: Vec::new(),
            free_nodes: Vec::new(),
            root: NONE_NODE,
            size: 0,
        }
    }

    fn alloc_node(&mut self, is_leaf: bool) -> u32 {
        if let Some(reused) = self.free_nodes.pop() {
            let idx = reused as usize;
            self.node_meta[idx] = BNodeMeta {
                len: 0,
                subtree_size: 0,
                is_leaf,
            };
            let kb = idx * KEY_STRIDE;
            let cb = idx * CHILD_STRIDE;
            self.node_keys[kb..kb + KEY_STRIDE].fill(0);
            self.node_children[cb..cb + CHILD_STRIDE].fill(NONE_NODE);
            return reused;
        }
        let idx = self.node_meta.len() as u32;
        self.node_meta.push(BNodeMeta {
            len: 0,
            subtree_size: 0,
            is_leaf,
        });
        self.node_keys.resize(self.node_keys.len() + KEY_STRIDE, 0);
        self.node_children
            .resize(self.node_children.len() + CHILD_STRIDE, NONE_NODE);
        idx
    }

    fn recompute_size(&mut self, node: u32) {
        let ni = node as usize;
        let len = self.node_meta[ni].len;
        let is_leaf = self.node_meta[ni].is_leaf;
        let mut total = len as u32;
        if !is_leaf {
            let cb = ni * CHILD_STRIDE;
            for i in 0..=len {
                let c = self.node_children[cb + i];
                if c != NONE_NODE {
                    total += self.node_meta[c as usize].subtree_size;
                }
            }
        }
        self.node_meta[ni].subtree_size = total;
    }

    fn split_child(&mut self, parent: u32, idx: usize) {
        let pb = (parent as usize) * KEY_STRIDE;
        let pc = (parent as usize) * CHILD_STRIDE;
        let left = self.node_children[pc + idx];
        let left_leaf = self.node_meta[left as usize].is_leaf;
        let right = self.alloc_node(left_leaf);
        let lb = (left as usize) * KEY_STRIDE;
        let lc = (left as usize) * CHILD_STRIDE;
        let rb = (right as usize) * KEY_STRIDE;
        let rc = (right as usize) * CHILD_STRIDE;

        for j in 0..MIN_KEYS {
            self.node_keys[rb + j] = self.node_keys[lb + MIN_KEYS + 1 + j];
            self.node_keys[lb + MIN_KEYS + 1 + j] = 0;
        }
        if !left_leaf {
            for j in 0..=MIN_KEYS {
                self.node_children[rc + j] = self.node_children[lc + MIN_KEYS + 1 + j];
                self.node_children[lc + MIN_KEYS + 1 + j] = NONE_NODE;
            }
        }

        let promoted = self.node_keys[lb + MIN_KEYS];
        self.node_keys[lb + MIN_KEYS] = 0;
        self.node_meta[left as usize].len = MIN_KEYS;
        self.node_meta[right as usize].len = MIN_KEYS;

        let plen = self.node_meta[parent as usize].len;
        let mut s = plen;
        while s > idx {
            self.node_keys[pb + s] = self.node_keys[pb + s - 1];
            self.node_children[pc + s + 1] = self.node_children[pc + s];
            s -= 1;
        }
        self.node_keys[pb + idx] = promoted;
        self.node_children[pc + idx + 1] = right;
        self.node_meta[parent as usize].len = plen + 1;
        self.recompute_size(left);
        self.recompute_size(right);
        self.recompute_size(parent);
    }

    fn has(&self, key: i64) -> bool {
        let mut cur = self.root;
        while cur != NONE_NODE {
            let meta = self.node_meta[cur as usize];
            let pos = b_find_pos(&self.node_keys, cur, meta.len, key);
            if pos < meta.len && self.node_keys[(cur as usize) * KEY_STRIDE + pos] == key {
                return true;
            }
            if meta.is_leaf {
                return false;
            }
            cur = self.node_children[(cur as usize) * CHILD_STRIDE + pos];
        }
        false
    }

    fn add(&mut self, key: i64) -> bool {
        if self.root == NONE_NODE {
            let root = self.alloc_node(true);
            self.node_keys[(root as usize) * KEY_STRIDE] = key;
            self.node_meta[root as usize] = BNodeMeta {
                len: 1,
                subtree_size: 1,
                is_leaf: true,
            };
            self.root = root;
            self.size = 1;
            return true;
        }
        if self.node_meta[self.root as usize].len == MAX_KEYS {
            let old_root = self.root;
            let new_root = self.alloc_node(false);
            self.node_children[(new_root as usize) * CHILD_STRIDE] = old_root;
            self.root = new_root;
            self.split_child(new_root, 0);
        }
        let mut path = [0u32; 32];
        let mut path_len = 0usize;
        let mut cur = self.root;
        loop {
            let meta = self.node_meta[cur as usize];
            let mut pos = b_find_pos(&self.node_keys, cur, meta.len, key);
            let kb = (cur as usize) * KEY_STRIDE;
            if pos < meta.len && self.node_keys[kb + pos] == key {
                return false;
            }
            if meta.is_leaf {
                let mut i = meta.len;
                while i > pos {
                    self.node_keys[kb + i] = self.node_keys[kb + i - 1];
                    i -= 1;
                }
                self.node_keys[kb + pos] = key;
                self.node_meta[cur as usize].len = meta.len + 1;
                self.node_meta[cur as usize].subtree_size += 1;
                for &p in &path[..path_len] {
                    self.node_meta[p as usize].subtree_size += 1;
                }
                self.size += 1;
                return true;
            }
            let cb = (cur as usize) * CHILD_STRIDE;
            let child = self.node_children[cb + pos];
            if self.node_meta[child as usize].len == MAX_KEYS {
                self.split_child(cur, pos);
                let promoted = self.node_keys[kb + pos];
                if key == promoted {
                    return false;
                }
                if key > promoted {
                    pos += 1;
                }
            }
            path[path_len] = cur;
            path_len += 1;
            cur = self.node_children[cb + pos];
        }
    }

    fn borrow_prev(&mut self, parent: u32, pos: usize) {
        let pb = (parent as usize) * KEY_STRIDE;
        let pc = (parent as usize) * CHILD_STRIDE;
        let child = self.node_children[pc + pos];
        let sib = self.node_children[pc + pos - 1];
        let clen = self.node_meta[child as usize].len;
        let slen = self.node_meta[sib as usize].len;
        let cb = (child as usize) * KEY_STRIDE;
        let cc = (child as usize) * CHILD_STRIDE;
        let sb = (sib as usize) * KEY_STRIDE;
        let sc = (sib as usize) * CHILD_STRIDE;
        let mut i = clen;
        while i > 0 {
            self.node_keys[cb + i] = self.node_keys[cb + i - 1];
            i -= 1;
        }
        if !self.node_meta[child as usize].is_leaf {
            let mut j = clen + 1;
            while j > 0 {
                self.node_children[cc + j] = self.node_children[cc + j - 1];
                j -= 1;
            }
            self.node_children[cc] = self.node_children[sc + slen];
            self.node_children[sc + slen] = NONE_NODE;
        }
        self.node_keys[cb] = self.node_keys[pb + pos - 1];
        self.node_keys[pb + pos - 1] = self.node_keys[sb + slen - 1];
        self.node_keys[sb + slen - 1] = 0;
        self.node_meta[child as usize].len = clen + 1;
        self.node_meta[sib as usize].len = slen - 1;
        self.recompute_size(sib);
        self.recompute_size(child);
        self.recompute_size(parent);
    }

    fn borrow_next(&mut self, parent: u32, pos: usize) {
        let pb = (parent as usize) * KEY_STRIDE;
        let pc = (parent as usize) * CHILD_STRIDE;
        let child = self.node_children[pc + pos];
        let sib = self.node_children[pc + pos + 1];
        let clen = self.node_meta[child as usize].len;
        let slen = self.node_meta[sib as usize].len;
        let cb = (child as usize) * KEY_STRIDE;
        let cc = (child as usize) * CHILD_STRIDE;
        let sb = (sib as usize) * KEY_STRIDE;
        let sc = (sib as usize) * CHILD_STRIDE;
        self.node_keys[cb + clen] = self.node_keys[pb + pos];
        self.node_keys[pb + pos] = self.node_keys[sb];
        for i in 0..(slen - 1) {
            self.node_keys[sb + i] = self.node_keys[sb + i + 1];
        }
        self.node_keys[sb + slen - 1] = 0;
        if !self.node_meta[child as usize].is_leaf {
            self.node_children[cc + clen + 1] = self.node_children[sc];
            for i in 0..slen {
                self.node_children[sc + i] = self.node_children[sc + i + 1];
            }
            self.node_children[sc + slen] = NONE_NODE;
        }
        self.node_meta[child as usize].len = clen + 1;
        self.node_meta[sib as usize].len = slen - 1;
        self.recompute_size(sib);
        self.recompute_size(child);
        self.recompute_size(parent);
    }

    fn merge_children(&mut self, parent: u32, idx: usize) {
        let pb = (parent as usize) * KEY_STRIDE;
        let pc = (parent as usize) * CHILD_STRIDE;
        let left = self.node_children[pc + idx];
        let right = self.node_children[pc + idx + 1];
        let llen = self.node_meta[left as usize].len;
        let rlen = self.node_meta[right as usize].len;
        let lb = (left as usize) * KEY_STRIDE;
        let lc = (left as usize) * CHILD_STRIDE;
        let rb = (right as usize) * KEY_STRIDE;
        let rc = (right as usize) * CHILD_STRIDE;
        self.node_keys[lb + llen] = self.node_keys[pb + idx];
        for i in 0..rlen {
            self.node_keys[lb + llen + 1 + i] = self.node_keys[rb + i];
            self.node_keys[rb + i] = 0;
        }
        if !self.node_meta[left as usize].is_leaf {
            for i in 0..=rlen {
                self.node_children[lc + llen + 1 + i] = self.node_children[rc + i];
                self.node_children[rc + i] = NONE_NODE;
            }
        }
        self.node_meta[left as usize].len = llen + 1 + rlen;
        self.node_meta[right as usize].len = 0;
        self.node_meta[right as usize].subtree_size = 0;
        self.free_nodes.push(right);
        let plen = self.node_meta[parent as usize].len;
        for s in idx..(plen - 1) {
            self.node_keys[pb + s] = self.node_keys[pb + s + 1];
            self.node_children[pc + s + 1] = self.node_children[pc + s + 2];
        }
        self.node_keys[pb + plen - 1] = 0;
        self.node_children[pc + plen] = NONE_NODE;
        self.node_meta[parent as usize].len = plen - 1;
        self.recompute_size(left);
        self.recompute_size(parent);
    }

    fn peek_extreme(&self, start: u32, go_right: bool) -> i64 {
        let mut cur = start;
        while !self.node_meta[cur as usize].is_leaf {
            let idx = if go_right {
                self.node_meta[cur as usize].len
            } else {
                0
            };
            cur = self.node_children[(cur as usize) * CHILD_STRIDE + idx];
        }
        let idx = if go_right {
            self.node_meta[cur as usize].len - 1
        } else {
            0
        };
        self.node_keys[(cur as usize) * KEY_STRIDE + idx]
    }

    fn delete_key(&mut self, key: i64) -> bool {
        if self.root == NONE_NODE {
            return false;
        }
        let mut path = [0u32; 32];
        let mut path_len = 0usize;
        let mut cur = self.root;
        let mut target = key;
        let mut removed = false;
        loop {
            let meta = self.node_meta[cur as usize];
            let pos = b_find_pos(&self.node_keys, cur, meta.len, target);
            let kb = (cur as usize) * KEY_STRIDE;
            let cb = (cur as usize) * CHILD_STRIDE;
            let hit = pos < meta.len && self.node_keys[kb + pos] == target;
            if meta.is_leaf {
                if hit {
                    for i in pos..(meta.len - 1) {
                        self.node_keys[kb + i] = self.node_keys[kb + i + 1];
                    }
                    self.node_keys[kb + meta.len - 1] = 0;
                    self.node_meta[cur as usize].len = meta.len - 1;
                    self.node_meta[cur as usize].subtree_size -= 1;
                    for &p in &path[..path_len] {
                        self.node_meta[p as usize].subtree_size -= 1;
                    }
                    self.size -= 1;
                    removed = true;
                    if cur == self.root && self.node_meta[cur as usize].len == 0 {
                        self.free_nodes.push(cur);
                        self.root = NONE_NODE;
                    }
                }
                return removed;
            }
            if hit {
                let left = self.node_children[cb + pos];
                let right = self.node_children[cb + pos + 1];
                if self.node_meta[left as usize].len > MIN_KEYS {
                    let pred = self.peek_extreme(left, true);
                    self.node_keys[kb + pos] = pred;
                    path[path_len] = cur;
                    path_len += 1;
                    target = pred;
                    cur = left;
                } else if self.node_meta[right as usize].len > MIN_KEYS {
                    let succ = self.peek_extreme(right, false);
                    self.node_keys[kb + pos] = succ;
                    path[path_len] = cur;
                    path_len += 1;
                    target = succ;
                    cur = right;
                } else {
                    self.merge_children(cur, pos);
                    if cur == self.root && self.node_meta[cur as usize].len == 0 {
                        self.root = left;
                        self.free_nodes.push(cur);
                        path_len = 0;
                    } else {
                        path[path_len] = cur;
                        path_len += 1;
                    }
                    cur = left;
                }
            } else {
                let child = self.node_children[cb + pos];
                if self.node_meta[child as usize].len > MIN_KEYS {
                    path[path_len] = cur;
                    path_len += 1;
                    cur = child;
                } else if pos > 0
                    && self.node_meta[self.node_children[cb + pos - 1] as usize].len > MIN_KEYS
                {
                    self.borrow_prev(cur, pos);
                    path[path_len] = cur;
                    path_len += 1;
                    cur = self.node_children[cb + pos];
                } else if pos < meta.len
                    && self.node_meta[self.node_children[cb + pos + 1] as usize].len > MIN_KEYS
                {
                    self.borrow_next(cur, pos);
                    path[path_len] = cur;
                    path_len += 1;
                    cur = self.node_children[cb + pos];
                } else {
                    let merge_idx = if pos < meta.len { pos } else { pos - 1 };
                    self.merge_children(cur, merge_idx);
                    let merged = self.node_children[cb + merge_idx];
                    if cur == self.root && self.node_meta[cur as usize].len == 0 {
                        self.root = merged;
                        self.free_nodes.push(cur);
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

    fn upper_bound(&self, key: i64) -> Option<i64> {
        if self.root == NONE_NODE {
            return None;
        }
        let mut cur = self.root;
        let mut best: Option<i64> = None;
        loop {
            let meta = self.node_meta[cur as usize];
            let pos = b_find_upper(&self.node_keys, cur, meta.len, key);
            if pos < meta.len {
                best = Some(self.node_keys[(cur as usize) * KEY_STRIDE + pos]);
            }
            if meta.is_leaf {
                return best;
            }
            cur = self.node_children[(cur as usize) * CHILD_STRIDE + pos];
        }
    }

    fn rank_of(&self, key: i64) -> u64 {
        if self.root == NONE_NODE {
            return 0;
        }
        let mut cur = self.root;
        let mut acc = 0u64;
        loop {
            let meta = self.node_meta[cur as usize];
            let pos = b_find_pos(&self.node_keys, cur, meta.len, key);
            let kb = (cur as usize) * KEY_STRIDE;
            let cb = (cur as usize) * CHILD_STRIDE;
            for i in 0..pos {
                let csz = if meta.is_leaf {
                    0u64
                } else {
                    let c = self.node_children[cb + i];
                    if c == NONE_NODE {
                        0u64
                    } else {
                        self.node_meta[c as usize].subtree_size as u64
                    }
                };
                acc += 1 + csz;
            }
            if pos < meta.len && self.node_keys[kb + pos] == key {
                if !meta.is_leaf {
                    let c = self.node_children[cb + pos];
                    if c != NONE_NODE {
                        acc += self.node_meta[c as usize].subtree_size as u64;
                    }
                }
                return acc;
            }
            if meta.is_leaf {
                return acc;
            }
            cur = self.node_children[cb + pos];
        }
    }

    fn collect_all(&self) -> Vec<i64> {
        let mut out = Vec::with_capacity(self.size as usize);
        if self.root == NONE_NODE {
            return out;
        }
        let mut sn = [0u32; 32];
        let mut si = [0usize; 32];
        let mut sp = 0usize;
        let mut cur = self.root;
        while cur != NONE_NODE {
            sn[sp] = cur;
            si[sp] = 0;
            sp += 1;
            if self.node_meta[cur as usize].is_leaf {
                break;
            }
            cur = self.node_children[(cur as usize) * CHILD_STRIDE];
        }
        while sp > 0 {
            sp -= 1;
            let node = sn[sp];
            let idx = si[sp];
            let meta = self.node_meta[node as usize];
            out.push(self.node_keys[(node as usize) * KEY_STRIDE + idx]);
            let next_idx = idx + 1;
            if next_idx < meta.len {
                sn[sp] = node;
                si[sp] = next_idx;
                sp += 1;
            }
            if !meta.is_leaf {
                let mut ch = self.node_children[(node as usize) * CHILD_STRIDE + next_idx];
                while ch != NONE_NODE {
                    sn[sp] = ch;
                    si[sp] = 0;
                    sp += 1;
                    if self.node_meta[ch as usize].is_leaf {
                        break;
                    }
                    ch = self.node_children[(ch as usize) * CHILD_STRIDE];
                }
            }
        }
        out
    }

    fn fold_range(&self, lo: i64, hi: i64, acc0: u64) -> u64 {
        if self.root == NONE_NODE || lo > hi {
            return acc0;
        }
        let mut sn = [0u32; 32];
        let mut si = [0usize; 32];
        let mut sp = 0usize;
        let mut cur = self.root;
        while cur != NONE_NODE {
            let meta = self.node_meta[cur as usize];
            let pos = b_find_pos(&self.node_keys, cur, meta.len, lo);
            if pos < meta.len {
                sn[sp] = cur;
                si[sp] = pos;
                sp += 1;
            }
            let hit = pos < meta.len && self.node_keys[(cur as usize) * KEY_STRIDE + pos] == lo;
            if hit || meta.is_leaf {
                break;
            }
            cur = self.node_children[(cur as usize) * CHILD_STRIDE + pos];
        }
        let mut acc = acc0;
        while sp > 0 {
            sp -= 1;
            let node = sn[sp];
            let idx = si[sp];
            let k = self.node_keys[(node as usize) * KEY_STRIDE + idx];
            if k > hi {
                break;
            }
            acc = fold(acc, key_shift_u64(k));
            let meta = self.node_meta[node as usize];
            let next_idx = idx + 1;
            if next_idx < meta.len {
                sn[sp] = node;
                si[sp] = next_idx;
                sp += 1;
            }
            if !meta.is_leaf {
                let mut ch = self.node_children[(node as usize) * CHILD_STRIDE + next_idx];
                while ch != NONE_NODE {
                    sn[sp] = ch;
                    si[sp] = 0;
                    sp += 1;
                    if self.node_meta[ch as usize].is_leaf {
                        break;
                    }
                    ch = self.node_children[(ch as usize) * CHILD_STRIDE];
                }
            }
        }
        acc
    }
}

pub fn row_ordered_set_rank() -> u64 {
    let mut s = OrderedSetI64::new();
    let mut acc = FNV_INIT;
    for i in 0..40_000u64 {
        let r = mix(i.wrapping_add(0x517cc1b727220a95));
        let key = ((r & 16383) as i64) - 8192;
        let op = r & 3;
        if op < 2 {
            let added = s.add(key);
            acc = fold(acc, if added { 1 } else { 0 });
        } else if op == 2 {
            let del = s.delete_key(key);
            acc = fold(acc, if del { 1 } else { 0 });
        } else {
            acc = fold(acc, if s.has(key) { 1 } else { 0 });
            if let Some(ub) = s.upper_bound(key) {
                acc = fold(acc, key_shift_u64(ub));
            }
            acc = fold(acc, s.rank_of(key));
        }
    }

    let mut s2 = OrderedSetI64::new();
    for j in 0..2_000u64 {
        let rk = mix(j.wrapping_add(0x123456789abcdef0));
        let k2 = ((rk & 16383) as i64) - 8192;
        let _ = s2.add(k2);
    }

    let ak = s.collect_all();
    let bk = s2.collect_all();
    let mut u_set = OrderedSetI64::new();
    let mut i_set = OrderedSetI64::new();
    let mut d_set = OrderedSetI64::new();
    let mut pa = 0usize;
    let mut pb = 0usize;
    while pa < ak.len() && pb < bk.len() {
        let ka = ak[pa];
        let kb = bk[pb];
        if ka < kb {
            u_set.add(ka);
            d_set.add(ka);
            pa += 1;
        } else if kb < ka {
            u_set.add(kb);
            pb += 1;
        } else {
            u_set.add(ka);
            i_set.add(ka);
            pa += 1;
            pb += 1;
        }
    }
    while pa < ak.len() {
        u_set.add(ak[pa]);
        d_set.add(ak[pa]);
        pa += 1;
    }
    while pb < bk.len() {
        u_set.add(bk[pb]);
        pb += 1;
    }

    acc = fold(acc, u_set.size);
    acc = fold(acc, i_set.size);
    acc = fold(acc, d_set.size);
    acc = s.fold_range(-2048, 2048, acc);
    fold(acc, s.size)
}

struct SkipListU64 {
    keys: Vec<i64>,
    vals: Vec<u32>,
    heights: Vec<u32>,
    next: Vec<u32>,
    span: Vec<u32>,
    free_nodes: Vec<u32>,
    values: Vec<Option<u64>>,
    free_vals: Vec<u32>,
    level: usize,
    size: u64,
    rng_state: u64,
}

impl SkipListU64 {
    fn new() -> Self {
        Self {
            keys: vec![0],
            vals: vec![NONE_NODE],
            heights: vec![SKIP_MAX_LEVEL as u32],
            next: vec![NONE_NODE; SKIP_MAX_LEVEL],
            span: vec![0; SKIP_MAX_LEVEL],
            free_nodes: Vec::new(),
            values: Vec::new(),
            free_vals: Vec::new(),
            level: 1,
            size: 0,
            rng_state: 0x9e3779b97f4a7c15,
        }
    }

    fn random_level(&mut self) -> usize {
        let s = self.rng_state.wrapping_add(0x9e3779b97f4a7c15);
        self.rng_state = s;
        let mut r = mix(s);
        let mut lvl = 1usize;
        while lvl < SKIP_MAX_LEVEL && (r & 3) == 0 {
            lvl += 1;
            r >>= 2;
        }
        lvl
    }

    fn alloc_node(&mut self, key: i64, vslot: u32, height: usize) -> u32 {
        if let Some(reused) = self.free_nodes.pop() {
            let ri = reused as usize;
            self.keys[ri] = key;
            self.vals[ri] = vslot;
            self.heights[ri] = height as u32;
            let base = ri * SKIP_MAX_LEVEL;
            self.next[base..base + SKIP_MAX_LEVEL].fill(NONE_NODE);
            self.span[base..base + SKIP_MAX_LEVEL].fill(0);
            return reused;
        }
        let idx = self.keys.len() as u32;
        self.keys.push(key);
        self.vals.push(vslot);
        self.heights.push(height as u32);
        self.next
            .resize(self.next.len() + SKIP_MAX_LEVEL, NONE_NODE);
        self.span.resize(self.span.len() + SKIP_MAX_LEVEL, 0);
        idx
    }

    fn alloc_val(&mut self, value: u64) -> u32 {
        if let Some(reused) = self.free_vals.pop() {
            self.values[reused as usize] = Some(value);
            return reused;
        }
        let idx = self.values.len() as u32;
        self.values.push(Some(value));
        idx
    }

    fn free_val(&mut self, vslot: u32) -> Option<u64> {
        if vslot == NONE_NODE {
            return None;
        }
        let out = self.values[vslot as usize].take();
        self.free_vals.push(vslot);
        out
    }

    fn get(&self, key: i64) -> Option<u64> {
        let mut cur = 0u32;
        for l in (0..self.level).rev() {
            loop {
                let nxt = self.next[(cur as usize) * SKIP_MAX_LEVEL + l];
                if nxt == NONE_NODE || self.keys[nxt as usize] >= key {
                    break;
                }
                cur = nxt;
            }
        }
        let cand = self.next[(cur as usize) * SKIP_MAX_LEVEL];
        if cand != NONE_NODE && self.keys[cand as usize] == key {
            let vslot = self.vals[cand as usize];
            return if vslot == NONE_NODE {
                None
            } else {
                self.values[vslot as usize]
            };
        }
        None
    }

    fn put(&mut self, key: i64, value: u64) -> bool {
        let mut update = [0u32; SKIP_MAX_LEVEL];
        let mut rank = [0u64; SKIP_MAX_LEVEL];
        let mut cur = 0u32;
        for l in (0..self.level).rev() {
            rank[l] = if l + 1 == self.level { 0 } else { rank[l + 1] };
            loop {
                let idx = (cur as usize) * SKIP_MAX_LEVEL + l;
                let nxt = self.next[idx];
                if nxt == NONE_NODE || self.keys[nxt as usize] >= key {
                    break;
                }
                rank[l] += self.span[idx] as u64;
                cur = nxt;
            }
            update[l] = cur;
        }
        let cand = self.next[(update[0] as usize) * SKIP_MAX_LEVEL];
        if cand != NONE_NODE && self.keys[cand as usize] == key {
            let vslot = self.vals[cand as usize];
            self.values[vslot as usize] = Some(value);
            return true;
        }
        let new_lvl = self.random_level();
        if new_lvl > self.level {
            for k in self.level..new_lvl {
                rank[k] = 0;
                update[k] = 0;
                self.span[k] = self.size as u32;
            }
            self.level = new_lvl;
        }
        let vslot = self.alloc_val(value);
        let node = self.alloc_node(key, vslot, new_lvl);
        let nb = (node as usize) * SKIP_MAX_LEVEL;
        for k in 0..new_lvl {
            let ui = (update[k] as usize) * SKIP_MAX_LEVEL + k;
            let dist = (rank[0] - rank[k]) as u32;
            self.next[nb + k] = self.next[ui];
            self.next[ui] = node;
            self.span[nb + k] = self.span[ui] - dist;
            self.span[ui] = dist + 1;
        }
        for k in new_lvl..self.level {
            self.span[(update[k] as usize) * SKIP_MAX_LEVEL + k] += 1;
        }
        self.size += 1;
        false
    }

    fn delete_key(&mut self, key: i64) -> Option<u64> {
        let mut update = [0u32; SKIP_MAX_LEVEL];
        let mut cur = 0u32;
        for l in (0..self.level).rev() {
            loop {
                let nxt = self.next[(cur as usize) * SKIP_MAX_LEVEL + l];
                if nxt == NONE_NODE || self.keys[nxt as usize] >= key {
                    break;
                }
                cur = nxt;
            }
            update[l] = cur;
        }
        let target = self.next[(update[0] as usize) * SKIP_MAX_LEVEL];
        if target == NONE_NODE || self.keys[target as usize] != key {
            return None;
        }
        let tb = (target as usize) * SKIP_MAX_LEVEL;
        for k in 0..self.level {
            let ui = (update[k] as usize) * SKIP_MAX_LEVEL + k;
            if self.next[ui] == target {
                self.span[ui] = self.span[ui] + self.span[tb + k] - 1;
                self.next[ui] = self.next[tb + k];
            } else {
                self.span[ui] -= 1;
            }
        }
        while self.level > 1 && self.next[self.level - 1] == NONE_NODE {
            self.span[self.level - 1] = 0;
            self.level -= 1;
        }
        let vslot = self.vals[target as usize];
        let out = self.free_val(vslot);
        self.vals[target as usize] = NONE_NODE;
        self.free_nodes.push(target);
        self.size -= 1;
        out
    }

    fn lower_bound(&self, key: i64) -> Option<(i64, u64)> {
        let mut cur = 0u32;
        for l in (0..self.level).rev() {
            loop {
                let nxt = self.next[(cur as usize) * SKIP_MAX_LEVEL + l];
                if nxt == NONE_NODE || self.keys[nxt as usize] >= key {
                    break;
                }
                cur = nxt;
            }
        }
        let cand = self.next[(cur as usize) * SKIP_MAX_LEVEL];
        if cand == NONE_NODE {
            return None;
        }
        let vslot = self.vals[cand as usize];
        if vslot == NONE_NODE {
            return None;
        }
        self.values[vslot as usize].map(|v| (self.keys[cand as usize], v))
    }

    fn select_by_rank(&self, rank: u64) -> Option<(i64, u64)> {
        if rank >= self.size {
            return None;
        }
        let target = rank + 1;
        let mut cur = 0u32;
        let mut travelled = 0u64;
        for l in (0..self.level).rev() {
            loop {
                let idx = (cur as usize) * SKIP_MAX_LEVEL + l;
                let nxt = self.next[idx];
                let step = self.span[idx] as u64;
                if nxt == NONE_NODE || travelled + step > target {
                    break;
                }
                travelled += step;
                cur = nxt;
            }
        }
        if cur == 0 {
            return None;
        }
        let vslot = self.vals[cur as usize];
        if vslot == NONE_NODE {
            return None;
        }
        self.values[vslot as usize].map(|v| (self.keys[cur as usize], v))
    }

    fn fold_range(&self, lo: i64, hi: i64, acc0: u64) -> u64 {
        if lo > hi {
            return acc0;
        }
        let mut cur = 0u32;
        for l in (0..self.level).rev() {
            loop {
                let nxt = self.next[(cur as usize) * SKIP_MAX_LEVEL + l];
                if nxt == NONE_NODE || self.keys[nxt as usize] >= lo {
                    break;
                }
                cur = nxt;
            }
        }
        let mut acc = acc0;
        let mut node = self.next[(cur as usize) * SKIP_MAX_LEVEL];
        while node != NONE_NODE {
            let k = self.keys[node as usize];
            if k > hi {
                break;
            }
            let vslot = self.vals[node as usize];
            if vslot != NONE_NODE {
                if let Some(val) = self.values[vslot as usize] {
                    acc = fold(acc, key_shift_u64(k) ^ val);
                }
            }
            node = self.next[(node as usize) * SKIP_MAX_LEVEL];
        }
        acc
    }
}

pub fn row_skip_list_ordered() -> u64 {
    let mut sl = SkipListU64::new();
    let mut acc = FNV_INIT;
    for i in 0..40_000u64 {
        let r = mix(i.wrapping_add(0x2545f4914f6cdd1d));
        let key = ((r & 16383) as i64) - 8192;
        let op = r & 3;
        if op < 2 {
            let upd = sl.put(key, r);
            acc = fold(acc, if upd { 1 } else { 0 });
        } else if op == 2 {
            acc = fold(acc, sl.get(key).unwrap_or(0));
        } else {
            acc = fold(acc, sl.delete_key(key).unwrap_or(0));
        }
        if (i & 31) == 0 && sl.size > 0 {
            if let Some((lk, lv)) = sl.lower_bound(key) {
                acc = fold(acc, key_shift_u64(lk) ^ lv);
            }
            if let Some((sk, sv)) = sl.select_by_rank((r >> 20) % sl.size) {
                acc = fold(acc, key_shift_u64(sk) ^ sv);
            }
        }
    }
    acc = sl.fold_range(-2048, 2048, acc);
    fold(acc, sl.size)
}

fn fw_add(tree: &mut [i64], len: usize, idx: usize, delta: i64) {
    let mut p = idx + 1;
    while p <= len {
        tree[p] += delta;
        p += p & p.wrapping_neg();
    }
}

fn fw_prefix_sum(tree: &[i64], len: usize, count: usize) -> i64 {
    let mut idx = count.min(len);
    let mut acc = 0i64;
    while idx > 0 {
        acc += tree[idx];
        idx -= idx & idx.wrapping_neg();
    }
    acc
}

fn fw_range_sum(tree: &[i64], len: usize, left: usize, right: usize) -> i64 {
    if len == 0 || left > right || left >= len {
        return 0;
    }
    let hi = right.min(len - 1);
    fw_prefix_sum(tree, len, hi + 1) - fw_prefix_sum(tree, len, left)
}

fn fw_lower_bound(tree: &[i64], len: usize, target: i64) -> u64 {
    if target <= 0 || len == 0 {
        return 0;
    }
    let shift = 63 - (len as u64).leading_zeros();
    let mut bit = 1usize << shift;
    let mut pos = 0usize;
    let mut acc = 0i64;
    while bit > 0 {
        let nxt = pos + bit;
        if nxt <= len && acc + tree[nxt] < target {
            pos = nxt;
            acc += tree[nxt];
        }
        bit >>= 1;
    }
    pos as u64
}

pub fn row_fenwick_prefix() -> u64 {
    const N: usize = 65536;
    let mut tree = vec![0i64; N + 1];
    for init_i in 0..N {
        let raw = (1 + (mix((init_i as u64).wrapping_add(0x94d049bb133111eb)) & 15)) as i64;
        let p = init_i + 1;
        tree[p] += raw;
        let parent = p + (p & p.wrapping_neg());
        if parent <= N {
            tree[parent] += tree[p];
        }
    }

    let mut acc = FNV_INIT;
    for i in 0..150_000u64 {
        let r = mix(i.wrapping_add(0x3c6ef372fe94f82b));
        let idx = (r & 65535) as usize;
        let op = r & 3;
        if op == 0 {
            let delta = (((r >> 16) & 15) + 1) as i64;
            fw_add(&mut tree, N, idx, delta);
        } else if op == 1 {
            let b = ((r >> 16) & 65535) as usize;
            let lo = idx.min(b);
            let hi = idx.max(b);
            acc = fold(acc, fw_range_sum(&tree, N, lo, hi) as u64);
        } else if op == 2 {
            acc = fold(acc, fw_prefix_sum(&tree, N, idx + 1) as u64);
        } else {
            let total_u = fw_prefix_sum(&tree, N, N) as u64;
            let target_u = if total_u != 0 {
                ((r >> 16) % total_u) + 1
            } else {
                1
            };
            acc = fold(acc, fw_lower_bound(&tree, N, target_u as i64));
        }
    }
    fold(acc, fw_prefix_sum(&tree, N, N) as u64)
}

struct SegTree {
    len: usize,
    size: usize,
    height: u32,
    active_len: Vec<u32>,
    sum: Vec<i64>,
    min_val: Vec<i64>,
    max_val: Vec<i64>,
    lazy_add: Vec<i64>,
    lazy_set: Vec<i64>,
    has_set: Vec<bool>,
}

impl SegTree {
    fn from_values(values: &[i64]) -> Self {
        let len = values.len();
        let mut size = 1usize;
        let mut height = 0u32;
        while size < len {
            size <<= 1;
            height += 1;
        }
        let total = size << 1;
        let mut active_len = vec![0u32; total];
        let mut sum = vec![0i64; total];
        let mut min_val = vec![i64::MAX; total];
        let mut max_val = vec![i64::MIN; total];
        for (i, &v) in values.iter().enumerate() {
            let node = size + i;
            active_len[node] = 1;
            sum[node] = v;
            min_val[node] = v;
            max_val[node] = v;
        }
        for p in (1..size).rev() {
            let lc = p << 1;
            let rc = lc | 1;
            active_len[p] = active_len[lc] + active_len[rc];
            sum[p] = sum[lc] + sum[rc];
            min_val[p] = min_val[lc].min(min_val[rc]);
            max_val[p] = max_val[lc].max(max_val[rc]);
        }
        Self {
            len,
            size,
            height,
            active_len,
            sum,
            min_val,
            max_val,
            lazy_add: vec![0i64; total],
            lazy_set: vec![0i64; total],
            has_set: vec![false; total],
        }
    }

    fn apply_add(&mut self, node: usize, delta: i64) {
        if self.active_len[node] == 0 {
            return;
        }
        let span = self.active_len[node] as i64;
        self.sum[node] += delta * span;
        self.min_val[node] += delta;
        self.max_val[node] += delta;
        if self.has_set[node] {
            self.lazy_set[node] += delta;
        } else {
            self.lazy_add[node] += delta;
        }
    }

    fn apply_set(&mut self, node: usize, value: i64) {
        if self.active_len[node] == 0 {
            return;
        }
        let span = self.active_len[node] as i64;
        self.sum[node] = value * span;
        self.min_val[node] = value;
        self.max_val[node] = value;
        self.has_set[node] = true;
        self.lazy_set[node] = value;
        self.lazy_add[node] = 0;
    }

    fn push_node(&mut self, node: usize) {
        let lc = node << 1;
        let rc = lc | 1;
        if self.has_set[node] {
            let v = self.lazy_set[node];
            self.apply_set(lc, v);
            self.apply_set(rc, v);
            self.has_set[node] = false;
            self.lazy_set[node] = 0;
            self.lazy_add[node] = 0;
        } else if self.lazy_add[node] != 0 {
            let d = self.lazy_add[node];
            self.apply_add(lc, d);
            self.apply_add(rc, d);
            self.lazy_add[node] = 0;
        }
    }

    fn pull_node(&mut self, node: usize) {
        let lc = node << 1;
        let rc = lc | 1;
        self.sum[node] = self.sum[lc] + self.sum[rc];
        self.min_val[node] = self.min_val[lc].min(self.min_val[rc]);
        self.max_val[node] = self.max_val[lc].max(self.max_val[rc]);
    }

    fn push_range(&mut self, l0: usize, r0: usize) {
        for i in (1..=self.height).rev() {
            if ((l0 >> i) << i) != l0 {
                self.push_node(l0 >> i);
            }
            if ((r0 >> i) << i) != r0 {
                self.push_node((r0 - 1) >> i);
            }
        }
    }

    fn pull_range(&mut self, l0: usize, r0: usize) {
        for i in 1..=self.height {
            if ((l0 >> i) << i) != l0 {
                self.pull_node(l0 >> i);
            }
            if ((r0 >> i) << i) != r0 {
                self.pull_node((r0 - 1) >> i);
            }
        }
    }

    fn range_add(&mut self, left: usize, right: usize, delta: i64) {
        if self.len == 0 || left > right || left >= self.len {
            return;
        }
        let hi = right.min(self.len - 1);
        let l0 = left + self.size;
        let r0 = hi + 1 + self.size;
        self.push_range(l0, r0);
        let mut l = l0;
        let mut r = r0;
        while l < r {
            if (l & 1) != 0 {
                self.apply_add(l, delta);
                l += 1;
            }
            if (r & 1) != 0 {
                r -= 1;
                self.apply_add(r, delta);
            }
            l >>= 1;
            r >>= 1;
        }
        self.pull_range(l0, r0);
    }

    fn range_set(&mut self, left: usize, right: usize, value: i64) {
        if self.len == 0 || left > right || left >= self.len {
            return;
        }
        let hi = right.min(self.len - 1);
        let l0 = left + self.size;
        let r0 = hi + 1 + self.size;
        self.push_range(l0, r0);
        let mut l = l0;
        let mut r = r0;
        while l < r {
            if (l & 1) != 0 {
                self.apply_set(l, value);
                l += 1;
            }
            if (r & 1) != 0 {
                r -= 1;
                self.apply_set(r, value);
            }
            l >>= 1;
            r >>= 1;
        }
        self.pull_range(l0, r0);
    }

    fn range_query(&mut self, left: usize, right: usize) -> (i64, i64, i64) {
        if self.len == 0 || left > right || left >= self.len {
            return (0, i64::MAX, i64::MIN);
        }
        let hi = right.min(self.len - 1);
        let l0 = left + self.size;
        let r0 = hi + 1 + self.size;
        self.push_range(l0, r0);
        let mut l = l0;
        let mut r = r0;
        let mut sum = 0i64;
        let mut mn = i64::MAX;
        let mut mx = i64::MIN;
        while l < r {
            if (l & 1) != 0 {
                sum += self.sum[l];
                mn = mn.min(self.min_val[l]);
                mx = mx.max(self.max_val[l]);
                l += 1;
            }
            if (r & 1) != 0 {
                r -= 1;
                sum += self.sum[r];
                mn = mn.min(self.min_val[r]);
                mx = mx.max(self.max_val[r]);
            }
            l >>= 1;
            r >>= 1;
        }
        (sum, mn, mx)
    }
}

pub fn row_segment_tree_lazy() -> u64 {
    const N: usize = 32768;
    let mut vals = Vec::with_capacity(N);
    for idx in 0..N {
        let v = ((mix((idx as u64).wrapping_add(0xbf58476d1ce4e5b9)) & 1023) as i64) - 512;
        vals.push(v);
    }
    let mut st = SegTree::from_values(&vals);
    let mut acc = FNV_INIT;
    for i in 0..80_000u64 {
        let r = mix(i.wrapping_add(0x6a09e667f3bcc908));
        let a = (r & 32767) as usize;
        let b = ((r >> 15) & 32767) as usize;
        let lo = a.min(b);
        let hi = a.max(b);
        let v = (((r >> 30) & 255) as i64) - 128;
        let op = (r >> 38) & 3;
        if op == 0 {
            st.range_add(lo, hi, v);
        } else if op == 1 {
            st.range_set(lo, hi, v);
        } else if op == 2 {
            let (sum, mn, mx) = st.range_query(lo, hi);
            acc = fold(acc, (sum as u64) ^ (mn as u64) ^ (mx as u64));
        } else {
            let (sum, _, _) = st.range_query(lo, hi);
            acc = fold(acc, sum as u64);
        }
    }
    let (fsum, fmin, fmax) = st.range_query(0, 32767);
    acc = fold(acc, fsum as u64);
    acc = fold(acc, fmin as u64);
    fold(acc, fmax as u64)
}

pub fn row_matrix_ikj_mul() -> u64 {
    const N: usize = 160;
    const TOTAL: usize = 25600;
    let mut a = vec![0.0f64; TOTAL];
    let mut b = vec![0.0f64; TOTAL];
    let mut bt = vec![0.0f64; TOTAL];
    let mut c = vec![0.0f64; TOTAL];
    let mut d = vec![0.0f64; TOTAL];

    for idx in 0..TOTAL {
        let ra = ((mix((idx as u64).wrapping_add(0x9e3779b97f4a7c15)) & 15) as i64) - 8;
        let rb = ((mix((idx as u64).wrapping_add(0x517cc1b727220a95)) & 15) as i64) - 8;
        a[idx] = (ra as f64) * 0.25;
        b[idx] = (rb as f64) * 0.25;
    }

    let block = 32usize;
    let mut ii = 0usize;
    while ii < N {
        let r_end = (ii + block).min(N);
        let mut jj = 0usize;
        while jj < N {
            let c_end = (jj + block).min(N);
            for r_i in ii..r_end {
                let src_row = r_i * N;
                for c_j in jj..c_end {
                    bt[c_j * N + r_i] = b[src_row + c_j];
                }
            }
            jj += block;
        }
        ii += block;
    }

    for i in 0..N {
        let a_row = i * N;
        let out_row = i * N;
        for k in 0..N {
            let aik = a[a_row + k];
            let b_row = k * N;
            for j in 0..N {
                c[out_row + j] += aik * bt[b_row + j];
            }
        }
    }

    for idx in 0..TOTAL {
        d[idx] = c[idx] + a[idx] * 0.5;
    }

    let mut tr = 0.0f64;
    for i in 0..N {
        tr += d[i * N + i];
    }

    let mut acc = FNV_INIT;
    for &val in &d {
        let scaled = (val * 16.0).round() as i64;
        acc = fold(acc, scaled as u64);
    }
    let tr_scaled = (tr * 16.0).round() as i64;
    fold(acc, tr_scaled as u64)
}
