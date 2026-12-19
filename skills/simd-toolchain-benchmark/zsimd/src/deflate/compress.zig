const std = @import("std");
const tables = @import("tables.zig");
const checksum = @import("checksum.zig");
const HASH_BITS = 14;
const HASH_SHIFT: u5 = 32 - HASH_BITS;
const HASH_SIZE: usize = 1 << HASH_BITS; // 16384
const HASH3_BITS = 12;
const HASH3_SHIFT: u5 = 32 - HASH3_BITS;
const HASH3_SIZE: usize = 1 << HASH3_BITS; // 4096
const WINDOW_SIZE: usize = 32768;
const WINDOW_MASK: usize = WINDOW_SIZE - 1;
const MAX_MATCH_LEN: usize = 258;
const MIN_MATCH_LEN: usize = 3;
const SEQ_BUF_CAP: usize = 8192;
const SEQ_FLUSH_THRESH: usize = 8188;
const SEQ_HARD_THRESH: usize = 8191;
const BLOCK_FLUSH_BYTES: usize = 65000;
const BLOCK_HARD_BYTES: usize = 65200;
const NONE: u32 = std.math.maxInt(u32);
const REBASE_LIMIT: usize = 1 << 30;
const REBASE_SHIFT: usize = 1 << 29;
const HASH_MULT: u32 = 0x1E35A7BD;

const Sequence = struct {
    litlen: u16,
    dist: u16,
};

const LevelConfig = struct {
    max_chain: usize,
    nice_len: usize,
    max_lazy: usize,
    max_insert: usize,
};

const HuffmanNode = struct {
    freq: u64,
    parent: u16,
    depth: u8,
};

const RleItem = struct {
    sym: u8,
    extra: u8,
};

const static_litlen_cw: [288]u16 = buildCanonicalCodewords(288, &tables.fixed_litlen_lens, 15);
const static_dist_cw: [32]u16 = buildCanonicalCodewords(32, &tables.fixed_dist_lens, 15);

fn buildCanonicalCodewords(comptime N: usize, lens: *const [N]u8, comptime max_bits: usize) [N]u16 {
    var bl_count: [16]u16 = @splat(0);

    for (lens) |l| {
        if (l != 0) bl_count[l] += 1;
    }

    var next_code: [16]u16 = @splat(0);
    var code: u16 = 0;

    for (1..max_bits + 1) |bits| {
        code = (code + bl_count[bits - 1]) << 1;
        next_code[bits] = code;
    }

    var cw: [N]u16 = @splat(0);

    for (lens, 0..) |l, sym| {
        if (l != 0) {
            const c = next_code[l];

            next_code[l] = c + 1;
            cw[sym] = @bitReverse(c) >> @intCast(16 - l);
        }
    }

    return cw;
}

fn fillCanonicalCodewords(comptime N: usize, lens: *const [N]u8, cw: *[N]u16, comptime max_bits: usize) void {
    var bl_count: [16]u16 = @splat(0);

    for (lens) |l| {
        if (l != 0) bl_count[l] += 1;
    }

    var next_code: [16]u16 = @splat(0);
    var code: u16 = 0;

    for (1..max_bits + 1) |bits| {
        code = (code + bl_count[bits - 1]) << 1;
        next_code[bits] = code;
    }

    for (lens, 0..) |l, sym| {
        if (l != 0) {
            const c = next_code[l];

            next_code[l] = c + 1;
            cw[sym] = @bitReverse(c) >> @intCast(16 - l);
        } else {
            cw[sym] = 0;
        }
    }
}

fn sortPackedAsc(items: []u64) void {
    const gaps = [_]usize{ 132, 57, 23, 10, 4, 1 };

    for (gaps) |gap| {
        if (gap >= items.len) continue;

        var i: usize = gap;

        while (i < items.len) : (i += 1) {
            const key = items[i];
            var j = i;

            while (j >= gap and items[j - gap] > key) : (j -= gap) {
                items[j] = items[j - gap];
            }

            items[j] = key;
        }
    }
}

/// Builds a canonical length-limited Huffman code (`<= max_bits`) satisfying exact Kraft equality.
fn buildHuffmanCode(
    comptime N: usize,
    freqs: []const u32,
    comptime max_bits: usize,
    lens: *[N]u8,
    cw: *[N]u16,
) void {
    @memset(lens, 0);

    var packed_syms: [N]u64 = undefined;
    var n: usize = 0;

    for (freqs, 0..) |f, sym| {
        if (f != 0) {
            packed_syms[n] = (@as(u64, f) << 16) | @as(u64, sym);
            n += 1;
        }
    }

    if (n == 0) {
        @memset(cw, 0);

        return;
    }

    if (n == 1) {
        const sym0: usize = @intCast(packed_syms[0] & 0xFFFF);
        const sym1: usize = if (sym0 == 0) 1 else 0;
        lens[sym0] = 1;
        lens[sym1] = 1;

        fillCanonicalCodewords(N, lens, cw, max_bits);

        return;
    }

    sortPackedAsc(packed_syms[0..n]);

    // Two-queue Huffman tree construction over sorted leaves (max 2*N - 1 nodes).
    var nodes: [N * 2]HuffmanNode = undefined;

    for (0..n) |i| {
        nodes[i] = .{
            .freq = packed_syms[i] >> 16,
            .parent = 0,
            .depth = 0,
        };
    }

    var leaf_idx: usize = 0;
    var int_read: usize = n;
    var int_write: usize = n;
    const total_nodes = 2 * n - 1;

    while (int_write < total_nodes) : (int_write += 1) {
        var left: usize = undefined;

        if (leaf_idx < n and (int_read >= int_write or nodes[leaf_idx].freq <= nodes[int_read].freq)) {
            left = leaf_idx;
            leaf_idx += 1;
        } else {
            left = int_read;
            int_read += 1;
        }

        var right: usize = undefined;

        if (leaf_idx < n and (int_read >= int_write or nodes[leaf_idx].freq <= nodes[int_read].freq)) {
            right = leaf_idx;
            leaf_idx += 1;
        } else {
            right = int_read;
            int_read += 1;
        }

        nodes[left].parent = @intCast(int_write);
        nodes[right].parent = @intCast(int_write);

        nodes[int_write] = .{
            .freq = nodes[left].freq + nodes[right].freq,
            .parent = 0,
            .depth = 0,
        };
    }

    // Compute depths top-down (reverse node order from root `total_nodes - 1`).
    nodes[total_nodes - 1].depth = 0;

    var i: usize = total_nodes - 1;

    while (i > 0) {
        i -= 1;
        nodes[i].depth = nodes[nodes[i].parent].depth + 1;
    }

    // Count code lengths clamped to `max_bits`, then enforce exact Kraft equality.
    var bl_count: [max_bits + 1]u16 = @splat(0);
    var overflow: bool = false;

    for (0..n) |k| {
        var d: usize = nodes[k].depth;

        if (d > max_bits) {
            d = max_bits;
            overflow = true;
        }

        bl_count[d] += 1;
    }

    if (overflow) {
        const target: u32 = @as(u32, 1) << max_bits;
        var kraft: u32 = 0;

        for (1..max_bits + 1) |b| {
            kraft += @as(u32, bl_count[b]) << @intCast(max_bits - b);
        }

        // Each iteration preserves leaf count and decrements `kraft` by exactly 1.
        while (kraft > target) {
            var bits: usize = max_bits - 1;

            while (bl_count[bits] == 0) {
                bits -= 1;
            }

            bl_count[bits] -= 1;
            bl_count[bits + 1] += 2;
            bl_count[max_bits] -= 1;
            kraft -= 1;
        }
    }

    // Assign longest lengths to lowest-frequency symbols.
    var sym_idx: usize = 0;
    var bits: usize = max_bits;

    while (bits >= 1) : (bits -= 1) {
        var cnt = bl_count[bits];

        while (cnt > 0) : (cnt -= 1) {
            const sym: usize = @intCast(packed_syms[sym_idx] & 0xFFFF);
            lens[sym] = @intCast(bits);
            sym_idx += 1;
        }
    }

    fillCanonicalCodewords(N, lens, cw, max_bits);
}

const BitWriter = struct {
    dst: []u8,
    pos: usize,
    bitbuf: u64,
    bitcount: u6,
    fn init(dst: []u8, start_pos: usize) BitWriter {
        return .{
            .dst = dst,
            .pos = start_pos,
            .bitbuf = 0,
            .bitcount = 0,
        };
    }
    inline fn flush32(self: *BitWriter) tables.CompressError!void {
        if (self.pos + 4 > self.dst.len) return error.OutputTooSmall;

        std.mem.writeInt(u32, self.dst[self.pos..][0..4], @truncate(self.bitbuf), .little);

        self.pos += 4;
        self.bitbuf >>= 32;
        self.bitcount -= 32;
    }

    inline fn putBits(self: *BitWriter, val: u64, nbits: u6) tables.CompressError!void {
        std.debug.assert(nbits <= 32);

        if (self.bitcount >= 32) {
            try self.flush32();
        }

        self.bitbuf |= val << self.bitcount;
        self.bitcount += nbits;
    }
    fn alignToByte(self: *BitWriter) tables.CompressError!void {
        while (self.bitcount >= 8) {
            if (self.pos >= self.dst.len) return error.OutputTooSmall;

            self.dst[self.pos] = @truncate(self.bitbuf);
            self.pos += 1;
            self.bitbuf >>= 8;
            self.bitcount -= 8;
        }

        if (self.bitcount > 0) {
            if (self.pos >= self.dst.len) return error.OutputTooSmall;

            self.dst[self.pos] = @truncate(self.bitbuf);
            self.pos += 1;
            self.bitbuf = 0;
            self.bitcount = 0;
        }
    }
};

fn emitStoredBlock(bw: *BitWriter, data: []const u8, is_final: bool) tables.CompressError!void {
    try bw.putBits(@as(u64, @intFromBool(is_final)), 1);
    try bw.putBits(0, 2);
    try bw.alignToByte();
    if (bw.pos + 4 + data.len > bw.dst.len) return error.OutputTooSmall;

    const len16: u16 = @intCast(data.len);

    std.mem.writeInt(u16, bw.dst[bw.pos..][0..2], len16, .little);
    std.mem.writeInt(u16, bw.dst[bw.pos + 2 ..][0..2], ~len16, .little);

    bw.pos += 4;

    if (data.len > 0) {
        @memcpy(bw.dst[bw.pos .. bw.pos + data.len], data);

        bw.pos += data.len;
    }
}

fn emitCompressedSequences(
    bw: *BitWriter,
    seqs: []const Sequence,
    litlen_cw: *const [288]u16,
    litlen_lens: *const [288]u8,
    dist_cw: *const [32]u16,
    dist_lens: *const [32]u8,
) tables.CompressError!void {
    for (seqs) |seq| {
        if (seq.dist == 0) {
            const sym: usize = seq.litlen;

            try bw.putBits(litlen_cw[sym], @intCast(litlen_lens[sym]));
        } else {
            const lslot: usize = tables.len_to_slot[seq.litlen];
            const lsym: usize = 257 + lslot;
            const ll: u6 = @intCast(litlen_lens[lsym]);
            const le: u6 = @intCast(tables.len_extra[lslot]);
            const lval: u64 = @as(u64, litlen_cw[lsym]) | ((@as(u64, seq.litlen - tables.len_base[lslot])) << ll);

            try bw.putBits(lval, ll + le);

            const dslot: usize = tables.distToSlot(@intCast(seq.dist));
            const dl: u6 = @intCast(dist_lens[dslot]);
            const de: u6 = @intCast(tables.dist_extra[dslot]);
            const dval: u64 = @as(u64, dist_cw[dslot]) | ((@as(u64, seq.dist - tables.dist_base[dslot])) << dl);

            try bw.putBits(dval, dl + de);
        }
    }

    try bw.putBits(litlen_cw[256], @intCast(litlen_lens[256]));
}

fn rleEncodeCodeLens(
    combined: []const u8,
    rle_out: *[320]RleItem,
    precode_freqs: *[19]u32,
    rle_extra_bits: *usize,
) usize {
    @memset(precode_freqs, 0);

    rle_extra_bits.* = 0;
    var count: usize = 0;
    var i: usize = 0;

    while (i < combined.len) {
        const val = combined[i];

        if (val == 0) {
            var run: usize = 1;

            while (i + run < combined.len and combined[i + run] == 0 and run < 138) : (run += 1) {}

            if (run >= 11) {
                rle_out[count] = .{ .sym = 18, .extra = @intCast(run - 11) };
                count += 1;
                precode_freqs[18] += 1;
                rle_extra_bits.* += 7;
                i += run;
            } else if (run >= 3) {
                rle_out[count] = .{ .sym = 17, .extra = @intCast(run - 3) };
                count += 1;
                precode_freqs[17] += 1;
                rle_extra_bits.* += 3;
                i += run;
            } else {
                var k: usize = 0;

                while (k < run) : (k += 1) {
                    rle_out[count] = .{ .sym = 0, .extra = 0 };
                    count += 1;
                    precode_freqs[0] += 1;
                }

                i += run;
            }
        } else {
            rle_out[count] = .{ .sym = val, .extra = 0 };
            count += 1;
            precode_freqs[val] += 1;
            i += 1;
            var rep: usize = 0;

            while (i + rep < combined.len and combined[i + rep] == val) : (rep += 1) {}

            while (rep >= 3) {
                const take = @min(rep, 6);
                rle_out[count] = .{ .sym = 16, .extra = @intCast(take - 3) };
                count += 1;
                precode_freqs[16] += 1;
                rle_extra_bits.* += 2;
                rep -= take;
                i += take;
            }

            while (rep > 0) : (rep -= 1) {
                rle_out[count] = .{ .sym = val, .extra = 0 };
                count += 1;
                precode_freqs[val] += 1;
                i += 1;
            }
        }
    }

    return count;
}

fn flushBlock(bw: *BitWriter, block_slice: []const u8, seqs: []const Sequence, is_final: bool) tables.CompressError!void {
    var litlen_freqs: [286]u32 = @splat(0);
    var dist_freqs: [30]u32 = @splat(0);
    var extra_bits_total: usize = 0;

    for (seqs) |seq| {
        if (seq.dist == 0) {
            litlen_freqs[seq.litlen] += 1;
        } else {
            const lslot: usize = tables.len_to_slot[seq.litlen];
            const dslot: usize = tables.distToSlot(@intCast(seq.dist));
            litlen_freqs[257 + lslot] += 1;
            dist_freqs[dslot] += 1;
            extra_bits_total += tables.len_extra[lslot] + tables.dist_extra[dslot];
        }
    }

    litlen_freqs[256] += 1;

    var static_bits: usize = 3 + extra_bits_total;

    for (litlen_freqs, 0..) |f, sym| {
        if (f != 0) static_bits += @as(usize, f) * tables.fixed_litlen_lens[sym];
    }

    for (dist_freqs, 0..) |f, sym| {
        if (f != 0) static_bits += @as(usize, f) * tables.fixed_dist_lens[sym];
    }

    const pad_bits: usize = (@as(usize, 8) - ((@as(usize, bw.bitcount) + 3) & 7)) & 7;

    const stored_bits: usize = if (block_slice.len <= 65535)
        3 + pad_bits + 32 + block_slice.len * 8

    else
        std.math.maxInt(usize);

    var litlen_lens: [288]u8 = @splat(0);
    var litlen_cw: [288]u16 = @splat(0);
    var dist_lens: [32]u8 = @splat(0);
    var dist_cw: [32]u16 = @splat(0);
    var precode_lens: [19]u8 = @splat(0);
    var precode_cw: [19]u16 = @splat(0);
    var rle_items: [320]RleItem = undefined;
    var num_rle: usize = 0;
    var hlit_count: usize = 257;
    var hdist_count: usize = 1;
    var hclen_count: usize = 4;
    var dynamic_bits: usize = std.math.maxInt(usize);

    if (block_slice.len >= 16) {
        buildHuffmanCode(288, &litlen_freqs, 15, &litlen_lens, &litlen_cw);
        buildHuffmanCode(32, &dist_freqs, 15, &dist_lens, &dist_cw);

        hlit_count = 286;

        while (hlit_count > 257 and litlen_lens[hlit_count - 1] == 0) {
            hlit_count -= 1;
        }

        hdist_count = 30;

        while (hdist_count > 1 and dist_lens[hdist_count - 1] == 0) {
            hdist_count -= 1;
        }

        var combined: [316]u8 = undefined;

        @memcpy(combined[0..hlit_count], litlen_lens[0..hlit_count]);
        @memcpy(combined[hlit_count .. hlit_count + hdist_count], dist_lens[0..hdist_count]);

        var precode_freqs: [19]u32 = undefined;
        var rle_extra_bits: usize = 0;

        num_rle = rleEncodeCodeLens(combined[0 .. hlit_count + hdist_count], &rle_items, &precode_freqs, &rle_extra_bits);

        buildHuffmanCode(19, &precode_freqs, 7, &precode_lens, &precode_cw);

        hclen_count = 19;

        while (hclen_count > 4 and precode_lens[tables.precode_order[hclen_count - 1]] == 0) {
            hclen_count -= 1;
        }

        dynamic_bits = 3 + 5 + 5 + 4 + 3 * hclen_count + extra_bits_total + rle_extra_bits;

        for (precode_freqs, 0..) |f, p| {
            if (f != 0) dynamic_bits += @as(usize, f) * precode_lens[p];
        }

        for (litlen_freqs, 0..) |f, sym| {
            if (f != 0) dynamic_bits += @as(usize, f) * litlen_lens[sym];
        }

        for (dist_freqs, 0..) |f, sym| {
            if (f != 0) dynamic_bits += @as(usize, f) * dist_lens[sym];
        }
    }

    if (stored_bits <= static_bits and stored_bits <= dynamic_bits) {
        try emitStoredBlock(bw, block_slice, is_final);
    } else if (static_bits <= dynamic_bits) {
        try bw.putBits(@as(u64, @intFromBool(is_final)) | (1 << 1), 3);
        try emitCompressedSequences(bw, seqs, &static_litlen_cw, &tables.fixed_litlen_lens, &static_dist_cw, &tables.fixed_dist_lens);
    } else {
        try bw.putBits(@as(u64, @intFromBool(is_final)) | (2 << 1), 3);
        try bw.putBits(@intCast(hlit_count - 257), 5);
        try bw.putBits(@intCast(hdist_count - 1), 5);
        try bw.putBits(@intCast(hclen_count - 4), 4);

        for (0..hclen_count) |idx| {
            try bw.putBits(precode_lens[tables.precode_order[idx]], 3);
        }

        for (rle_items[0..num_rle]) |item| {
            const p = item.sym;
            const plen: u6 = @intCast(precode_lens[p]);
            const pcw: u64 = precode_cw[p];

            if (p == 16) {
                try bw.putBits(pcw | (@as(u64, item.extra) << plen), plen + 2);
            } else if (p == 17) {
                try bw.putBits(pcw | (@as(u64, item.extra) << plen), plen + 3);
            } else if (p == 18) {
                try bw.putBits(pcw | (@as(u64, item.extra) << plen), plen + 7);
            } else {
                try bw.putBits(pcw, plen);
            }
        }

        try emitCompressedSequences(bw, seqs, &litlen_cw, &litlen_lens, &dist_cw, &dist_lens);
    }
}

inline fn hash3(src: []const u8, pos: usize) usize {
    const v: u32 = @as(u32, src[pos]) | (@as(u32, src[pos + 1]) << 8) | (@as(u32, src[pos + 2]) << 16);

    return @intCast((v *% HASH_MULT) >> HASH3_SHIFT);
}

inline fn hash4(src: []const u8, pos: usize) usize {
    const v = std.mem.readInt(u32, src[pos..][0..4], .little);

    return @intCast((v *% HASH_MULT) >> HASH_SHIFT);
}

fn rebaseTable(table: []u32) void {
    for (table) |*entry| {
        if (entry.* != NONE) {
            if (entry.* >= REBASE_SHIFT) {
                entry.* -= @intCast(REBASE_SHIFT);
            } else {
                entry.* = NONE;
            }
        }
    }
}

fn maybeRebase(pos: usize, base_pos: *usize, head: *[HASH_SIZE]u32, head3: ?*[HASH3_SIZE]u32) void {
    if (pos - base_pos.* >= REBASE_LIMIT) {
        base_pos.* += REBASE_SHIFT;

        rebaseTable(head);

        if (head3) |h3| rebaseTable(h3);
    }
}

inline fn insertHashOnly(
    src: []const u8,
    pos: usize,
    base_pos: usize,
    head: *[HASH_SIZE]u32,
    head3: *[HASH3_SIZE]u32,
    prev: *[WINDOW_SIZE]u16,
) void {
    const rel_pos: u32 = @intCast(pos - base_pos);

    head3[hash3(src, pos)] = rel_pos;

    const h = hash4(src, pos);
    const old_head = head[h];

    if (old_head != NONE and rel_pos - old_head <= WINDOW_SIZE) {
        prev[pos & WINDOW_MASK] = @intCast(rel_pos - old_head);
    } else {
        prev[pos & WINDOW_MASK] = 0;
    }

    head[h] = rel_pos;
}

const MatchResult = struct {
    len: usize,
    dist: usize,
};

fn insertAndFindMatch(
    src: []const u8,
    pos: usize,
    base_pos: usize,
    head: *[HASH_SIZE]u32,
    head3: *[HASH3_SIZE]u32,
    prev: *[WINDOW_SIZE]u16,
    max_chain: usize,
    nice_len: usize,
) MatchResult {
    const rel_pos: u32 = @intCast(pos - base_pos);
    const h3 = hash3(src, pos);
    const old_h3 = head3[h3];
    head3[h3] = rel_pos;

    const h = hash4(src, pos);
    const old_head = head[h];
    var best_len: usize = 0;
    var best_dist: usize = 0;
    const max_len: usize = @min(MAX_MATCH_LEN, src.len - pos);
    const limit_len: usize = @min(nice_len, max_len);

    if (old_head != NONE and rel_pos - old_head <= WINDOW_SIZE) {
        var cur_dist: usize = rel_pos - old_head;
        var chain: usize = max_chain;
        const cur_u32 = std.mem.readInt(u32, src[pos..][0..4], .little);

        while (chain > 0) {
            chain -= 1;
            const cur = pos - cur_dist;

            if (best_len >= 4) {
                if (src[cur + best_len] == src[pos + best_len] and
                    std.mem.readInt(u32, src[cur..][0..4], .little) == cur_u32)
                {
                    const m = 4 + tables.matchLength(src, cur + 4, pos + 4, max_len - 4);

                    if (m > best_len) {
                        best_len = m;
                        best_dist = cur_dist;

                        if (best_len >= limit_len) break;
                    }
                }
            } else if (std.mem.readInt(u32, src[cur..][0..4], .little) == cur_u32) {
                const m = 4 + tables.matchLength(src, cur + 4, pos + 4, max_len - 4);

                best_len = m;
                best_dist = cur_dist;

                if (best_len >= limit_len) break;
            }

            if (cur_dist == WINDOW_SIZE) break;

            const delta = prev[cur & WINDOW_MASK];

            if (delta == 0) break;

            cur_dist += delta;

            if (cur_dist > WINDOW_SIZE) break;
        }
    }

    if (best_len < 4 and old_h3 != NONE and rel_pos - old_h3 <= 4096) {
        const dist3: usize = rel_pos - old_h3;
        const cur3 = pos - dist3;

        if (src[cur3] == src[pos] and src[cur3 + 1] == src[pos + 1] and src[cur3 + 2] == src[pos + 2]) {
            best_len = 3;
            best_dist = dist3;
        }
    }

    if (old_head != NONE and rel_pos - old_head <= WINDOW_SIZE) {
        prev[pos & WINDOW_MASK] = @intCast(rel_pos - old_head);
    } else {
        prev[pos & WINDOW_MASK] = 0;
    }

    head[h] = rel_pos;

    return .{ .len = best_len, .dist = best_dist };
}

fn levelConfig(level: usize) LevelConfig {
    return switch (level) {
        2 => .{ .max_chain = 2, .nice_len = 16, .max_lazy = 0, .max_insert = 16 },
        3 => .{ .max_chain = 4, .nice_len = 24, .max_lazy = 0, .max_insert = 24 },
        4 => .{ .max_chain = 8, .nice_len = 32, .max_lazy = 0, .max_insert = 32 },
        5 => .{ .max_chain = 10, .nice_len = 32, .max_lazy = 8, .max_insert = 32 },
        6 => .{ .max_chain = 16, .nice_len = 48, .max_lazy = 12, .max_insert = 48 },
        7 => .{ .max_chain = 32, .nice_len = 64, .max_lazy = 24, .max_insert = 64 },
        8 => .{ .max_chain = 64, .nice_len = 128, .max_lazy = 48, .max_insert = 96 },
        9 => .{ .max_chain = 128, .nice_len = 258, .max_lazy = 128, .max_insert = 128 },
        10 => .{ .max_chain = 256, .nice_len = 258, .max_lazy = 258, .max_insert = 258 },
        11 => .{ .max_chain = 512, .nice_len = 258, .max_lazy = 258, .max_insert = 258 },
        12 => .{ .max_chain = 1024, .nice_len = 258, .max_lazy = 258, .max_insert = 258 },
        else => unreachable,
    };
}

fn compressRawLevel0(bw: *BitWriter, src: []const u8) tables.CompressError!void {
    if (src.len == 0) {
        try emitStoredBlock(bw, src, true);

        return;
    }

    var pos: usize = 0;

    while (pos < src.len) {
        const end = @min(pos + 65535, src.len);

        try emitStoredBlock(bw, src[pos..end], end == src.len);

        pos = end;
    }
}

fn compressRawLevel1(bw: *BitWriter, src: []const u8) tables.CompressError!void {
    var head: [HASH_SIZE]u32 = undefined;

    @memset(&head, NONE);

    var seqs: [SEQ_BUF_CAP]Sequence = undefined;
    var num_seqs: usize = 0;
    var block_start: usize = 0;
    var block_bytes: usize = 0;
    var base_pos: usize = 0;
    var pos: usize = 0;
    var miss: usize = 0;
    const can_rebase = src.len >= REBASE_LIMIT;

    while (pos + 4 <= src.len) {
        if (can_rebase) maybeRebase(pos, &base_pos, &head, null);

        const rel_pos: u32 = @intCast(pos - base_pos);
        const h = hash4(src, pos);
        const cur_rel = head[h];

        head[h] = rel_pos;

        if (cur_rel != NONE and rel_pos - cur_rel <= WINDOW_SIZE) {
            const cur = base_pos + cur_rel;

            if (std.mem.readInt(u32, src[cur..][0..4], .little) == std.mem.readInt(u32, src[pos..][0..4], .little)) {
                const max_len = @min(MAX_MATCH_LEN, src.len - pos);
                const mlen = 4 + tables.matchLength(src, cur + 4, pos + 4, max_len - 4);
                seqs[num_seqs] = .{ .litlen = @intCast(mlen), .dist = @intCast(pos - cur) };
                num_seqs += 1;
                block_bytes += mlen;
                pos += mlen;
                miss = 0;

                if (pos + 3 <= src.len) {
                    const tail_pos = pos - 1;

                    if (can_rebase) maybeRebase(tail_pos, &base_pos, &head, null);

                    head[hash4(src, tail_pos)] = @intCast(tail_pos - base_pos);
                }

                if (num_seqs >= SEQ_FLUSH_THRESH or block_bytes >= BLOCK_FLUSH_BYTES) {
                    const is_final = (pos == src.len);

                    try flushBlock(bw, src[block_start..pos], seqs[0..num_seqs], is_final);

                    block_start = pos;
                    num_seqs = 0;
                    block_bytes = 0;
                }

                continue;
            }
        }

        seqs[num_seqs] = .{ .litlen = src[pos], .dist = 0 };
        num_seqs += 1;
        block_bytes += 1;
        pos += 1;
        miss += 1;

        if (miss >= 32) {
            const avail_src = src.len - pos;
            const avail_seq = SEQ_FLUSH_THRESH -| num_seqs;
            const avail_blk = BLOCK_FLUSH_BYTES -| block_bytes;
            const skip = @min((miss - 32) >> 5, @min(@as(usize, 15), @min(avail_src, @min(avail_seq, avail_blk))));

            for (0..skip) |_| {
                seqs[num_seqs] = .{ .litlen = src[pos], .dist = 0 };
                num_seqs += 1;
                block_bytes += 1;
                pos += 1;
            }
        }

        if (num_seqs >= SEQ_FLUSH_THRESH or block_bytes >= BLOCK_FLUSH_BYTES) {
            const is_final = (pos == src.len);

            try flushBlock(bw, src[block_start..pos], seqs[0..num_seqs], is_final);

            block_start = pos;
            num_seqs = 0;
            block_bytes = 0;
        }
    }

    while (pos < src.len) : (pos += 1) {
        seqs[num_seqs] = .{ .litlen = src[pos], .dist = 0 };
        num_seqs += 1;
        block_bytes += 1;
    }

    if (num_seqs > 0 or block_start < src.len) {
        try flushBlock(bw, src[block_start..src.len], seqs[0..num_seqs], true);
    }

    try bw.alignToByte();
}

fn compressRawChain(bw: *BitWriter, src: []const u8, cfg: LevelConfig) tables.CompressError!void {
    var head: [HASH_SIZE]u32 = undefined;
    var head3: [HASH3_SIZE]u32 = undefined;

    @memset(&head, NONE);
    @memset(&head3, NONE);

    var prev: [WINDOW_SIZE]u16 = undefined;
    var seqs: [SEQ_BUF_CAP]Sequence = undefined;
    var num_seqs: usize = 0;
    var block_start: usize = 0;
    var block_bytes: usize = 0;
    var base_pos: usize = 0;
    var pos: usize = 0;
    var prev_len: usize = 0;
    var prev_dist: usize = 0;
    const can_rebase = src.len >= REBASE_LIMIT;

    while (pos < src.len) {
        if (can_rebase) maybeRebase(pos, &base_pos, &head, &head3);

        var cur_match = MatchResult{ .len = 0, .dist = 0 };

        if (pos + 4 <= src.len) {
            const chain_budget = if (prev_len >= 12 and cfg.max_chain >= 4)
                cfg.max_chain >> 2

            else if (prev_len >= 6 and cfg.max_chain >= 2)
                cfg.max_chain >> 1
            else
                cfg.max_chain;

            cur_match = insertAndFindMatch(src, pos, base_pos, &head, &head3, &prev, chain_budget, cfg.nice_len);
        }

        if (prev_len >= MIN_MATCH_LEN) {
            if (cur_match.len > prev_len) {
                seqs[num_seqs] = .{ .litlen = src[pos - 1], .dist = 0 };
                num_seqs += 1;
                block_bytes += 1;
                prev_len = cur_match.len;
                prev_dist = cur_match.dist;
                pos += 1;
            } else {
                const match_start = pos - 1;
                const match_end = match_start + prev_len;
                seqs[num_seqs] = .{ .litlen = @intCast(prev_len), .dist = @intCast(prev_dist) };
                num_seqs += 1;
                block_bytes += prev_len;

                if (prev_len <= cfg.max_insert) {
                    var ins = pos + 1;

                    while (ins < match_end and ins + 4 <= src.len) : (ins += 1) {
                        if (can_rebase) maybeRebase(ins, &base_pos, &head, &head3);

                        insertHashOnly(src, ins, base_pos, &head, &head3, &prev);
                    }
                }

                prev_len = 0;
                pos = match_end;
            }
        } else if (cur_match.len >= MIN_MATCH_LEN) {
            if (cur_match.len >= cfg.max_lazy or pos + 4 >= src.len) {
                const match_end = pos + cur_match.len;
                seqs[num_seqs] = .{ .litlen = @intCast(cur_match.len), .dist = @intCast(cur_match.dist) };
                num_seqs += 1;
                block_bytes += cur_match.len;

                if (cur_match.len <= cfg.max_insert) {
                    var ins = pos + 1;

                    while (ins < match_end and ins + 4 <= src.len) : (ins += 1) {
                        if (can_rebase) maybeRebase(ins, &base_pos, &head, &head3);

                        insertHashOnly(src, ins, base_pos, &head, &head3, &prev);
                    }
                }

                pos = match_end;
            } else {
                prev_len = cur_match.len;
                prev_dist = cur_match.dist;
                pos += 1;
            }
        } else {
            seqs[num_seqs] = .{ .litlen = src[pos], .dist = 0 };
            num_seqs += 1;
            block_bytes += 1;
            pos += 1;
        }

        const should_flush = (prev_len == 0 and (num_seqs >= SEQ_FLUSH_THRESH or block_bytes >= BLOCK_FLUSH_BYTES)) or
            (num_seqs >= SEQ_HARD_THRESH or block_bytes >= BLOCK_HARD_BYTES);

        if (should_flush) {
            if (prev_len >= MIN_MATCH_LEN) {
                const match_start = pos - 1;
                const match_end = match_start + prev_len;
                seqs[num_seqs] = .{ .litlen = @intCast(prev_len), .dist = @intCast(prev_dist) };
                num_seqs += 1;
                block_bytes += prev_len;

                if (prev_len <= cfg.max_insert) {
                    var ins = pos;

                    while (ins < match_end and ins + 4 <= src.len) : (ins += 1) {
                        if (can_rebase) maybeRebase(ins, &base_pos, &head, &head3);

                        insertHashOnly(src, ins, base_pos, &head, &head3, &prev);
                    }
                }

                prev_len = 0;
                pos = match_end;
            }

            const is_final = (pos == src.len);

            try flushBlock(bw, src[block_start..pos], seqs[0..num_seqs], is_final);

            block_start = pos;
            num_seqs = 0;
            block_bytes = 0;
        }
    }

    if (prev_len >= MIN_MATCH_LEN) {
        const match_end = (pos - 1) + prev_len;

        seqs[num_seqs] = .{ .litlen = @intCast(prev_len), .dist = @intCast(prev_dist) };
        num_seqs += 1;
        pos = match_end;
    }

    if (num_seqs > 0 or block_start < src.len) {
        try flushBlock(bw, src[block_start..src.len], seqs[0..num_seqs], true);
    }

    try bw.alignToByte();
}

fn compressRawSmall(bw: *BitWriter, src: []const u8) tables.CompressError!void {
    var seqs: [8]Sequence = undefined;

    for (src, 0..) |b, i| {
        seqs[i] = .{ .litlen = b, .dist = 0 };
    }

    try flushBlock(bw, src, seqs[0..src.len], true);
    try bw.alignToByte();
}

fn normalizeLevel(level: i32) tables.CompressError!usize {
    if (level == -1) return 6;
    if (level < 0 or level > 12) return error.InvalidCompressionLevel;

    return @intCast(level);
}

pub fn compressBound(src_len: usize, container: tables.Container) usize {
    const max_blocks: usize = src_len / 8000 + 1;
    const deflate_bound: usize = src_len + max_blocks * 5 + 16;

    const container_overhead: usize = switch (container) {
        .raw => 0,
        .zlib => 6,
        .gzip => 18,
    };

    return deflate_bound + container_overhead;
}

pub fn compressInto(src: []const u8, dst: []u8, container: tables.Container, level: i32) tables.CompressError!usize {
    const lvl = try normalizeLevel(level);
    var pos: usize = 0;

    switch (container) {
        .raw => {},
        .zlib => {
            if (dst.len < 2) return error.OutputTooSmall;

            const cmf: u8 = 0x78;
            const flevel: u16 = if (lvl <= 1) 0 else if (lvl <= 5) 1 else if (lvl == 6) 2 else 3;
            const flg_base: u16 = flevel << 6;
            const fcheck: u16 = (31 - ((@as(u16, cmf) * 256 + flg_base) % 31)) % 31;
            dst[0] = cmf;
            dst[1] = @intCast(flg_base | fcheck);
            pos = 2;
        },
        .gzip => {
            if (dst.len < 10) return error.OutputTooSmall;

            const xfl: u8 = if (lvl >= 9) 2 else if (lvl == 1) 4 else 0;
            dst[0] = 0x1f;
            dst[1] = 0x8b;
            dst[2] = 0x08;
            dst[3] = 0x00;
            dst[4] = 0x00;
            dst[5] = 0x00;
            dst[6] = 0x00;
            dst[7] = 0x00;
            dst[8] = xfl;
            dst[9] = 0xff;
            pos = 10;
        },
    }

    var bw = BitWriter.init(dst, pos);

    if (lvl == 0) {
        try compressRawLevel0(&bw, src);
    } else if (src.len < 4) {
        try compressRawSmall(&bw, src);
    } else if (lvl == 1) {
        try compressRawLevel1(&bw, src);
    } else {
        try compressRawChain(&bw, src, levelConfig(lvl));
    }

    switch (container) {
        .raw => return bw.pos,
        .zlib => {
            if (bw.pos + 4 > dst.len) return error.OutputTooSmall;

            const adler = checksum.adler32(src);

            std.mem.writeInt(u32, dst[bw.pos..][0..4], adler, .big);

            return bw.pos + 4;
        },
        .gzip => {
            if (bw.pos + 8 > dst.len) return error.OutputTooSmall;

            const crc = checksum.crc32(src);

            std.mem.writeInt(u32, dst[bw.pos..][0..4], crc, .little);
            std.mem.writeInt(u32, dst[bw.pos + 4 ..][0..4], @truncate(src.len), .little);

            return bw.pos + 8;
        },
    }
}

pub fn compress(allocator: std.mem.Allocator, src: []const u8, container: tables.Container, level: i32) tables.CompressError![]u8 {
    _ = try normalizeLevel(level);

    const bound = compressBound(src.len, container);
    const buf = allocator.alloc(u8, bound) catch return error.OutOfMemory;

    errdefer allocator.free(buf);

    const written = try compressInto(src, buf, container, level);

    if (allocator.resize(buf, written)) {
        return buf[0..written];
    }

    const exact = allocator.alloc(u8, written) catch return error.OutOfMemory;

    @memcpy(exact, buf[0..written]);
    allocator.free(buf);

    return exact;
}

pub fn compressRawInto(src: []const u8, dst: []u8, level: i32) tables.CompressError!usize {
    return compressInto(src, dst, .raw, level);
}

pub fn compressZlibInto(src: []const u8, dst: []u8, level: i32) tables.CompressError!usize {
    return compressInto(src, dst, .zlib, level);
}

pub fn compressGzipInto(src: []const u8, dst: []u8, level: i32) tables.CompressError!usize {
    return compressInto(src, dst, .gzip, level);
}

pub fn compressRaw(allocator: std.mem.Allocator, src: []const u8, level: i32) tables.CompressError![]u8 {
    return compress(allocator, src, .raw, level);
}

pub fn compressZlib(allocator: std.mem.Allocator, src: []const u8, level: i32) tables.CompressError![]u8 {
    return compress(allocator, src, .zlib, level);
}

pub fn compressGzip(allocator: std.mem.Allocator, src: []const u8, level: i32) tables.CompressError![]u8 {
    return compress(allocator, src, .gzip, level);
}
