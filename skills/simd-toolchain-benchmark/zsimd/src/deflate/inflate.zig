const std = @import("std");
const tables = @import("tables.zig");
const checksum = @import("checksum.zig");
const Vec16 = @Vector(16, u8);
const precode_table_bits: u4 = 7;
const precode_table_size: usize = 1 << precode_table_bits;
const litlen_table_bits: u4 = 10;
const litlen_table_size: usize = 1334;
const litlen_root_mask: usize = (1 << litlen_table_bits) - 1;
const offset_table_bits: u4 = 8;
const offset_table_size: usize = 402;
const offset_root_mask: usize = (1 << offset_table_bits) - 1;
// Litlen / Precode table entry bit flags.
// Bit 31: literal byte (litlen only, payload byte in bits 16..23, codeword_len in bits 0..7)
// Bit 30: exceptional entry (subtable pointer, EOB, or invalid code)
// Bit 29: subtable pointer (subtable_bits in bits 8..15, subtable_offset in bits 16..27)
// Bit 28: end-of-block (codeword_len in bits 0..7)
const huffdec_literal: u32 = 0x8000_0000;
const huffdec_exceptional: u32 = 0x4000_0000;
const huffdec_subtable_pointer: u32 = 0x2000_0000;
const huffdec_end_of_block: u32 = 0x1000_0000;
// Offset (distance) table entry bit flags.
// Bit 31: exceptional entry (subtable pointer or invalid code)
// Bit 29: subtable pointer (subtable_bits in bits 8..11, subtable_offset in bits 16..27)
// Valid entry (bit 31 == 0):
//   bits 0..7: codeword_len (1..15)
//   bits 8..11: extra_bits (0..13)
//   bits 12..26: dist_base (1..24577)
const offset_exceptional: u32 = 0x8000_0000;

const TreeKind = enum {
    precode,
    litlen,
    dist,
};

const fixed_litlen_table: [litlen_table_size]u32 = blk: {
    @setEvalBranchQuota(100_000);

    var tbl: [litlen_table_size]u32 = @splat(0);

    buildHuffmanTable(.litlen, &tables.fixed_litlen_lens, 15, litlen_table_bits, &tbl) catch unreachable;

    break :blk tbl;
};

const fixed_dist_table: [offset_table_size]u32 = blk: {
    @setEvalBranchQuota(100_000);

    var tbl: [offset_table_size]u32 = @splat(0);

    buildHuffmanTable(.dist, &tables.fixed_dist_lens, 15, offset_table_bits, &tbl) catch unreachable;

    break :blk tbl;
};

const BitReader = struct {
    src: []const u8,
    in_pos: usize,
    bitbuf: u64,
    bitsleft: u32,
    fn init(src: []const u8) BitReader {
        return .{
            .src = src,
            .in_pos = 0,
            .bitbuf = 0,
            .bitsleft = 0,
        };
    }

    inline fn refillFast(self: *BitReader) void {
        if (self.bitsleft <= 55) {
            self.bitbuf |= std.mem.readInt(u64, self.src[self.in_pos..][0..8], .little) << @as(u6, @intCast(self.bitsleft));
            self.in_pos += (63 - self.bitsleft) >> 3;
            self.bitsleft |= 56;
        }
    }

    fn refillSlow(self: *BitReader) void {
        if (self.bitsleft <= 55) {
            if (self.in_pos + 8 <= self.src.len) {
                self.bitbuf |= std.mem.readInt(u64, self.src[self.in_pos..][0..8], .little) << @as(u6, @intCast(self.bitsleft));
                self.in_pos += (63 - self.bitsleft) >> 3;
                self.bitsleft |= 56;
            } else {
                const rem = self.src.len - self.in_pos;
                const cap = (63 - self.bitsleft) >> 3;
                const take = @min(rem, cap);
                var i: usize = 0;

                while (i < take) : (i += 1) {
                    self.bitbuf |= @as(u64, self.src[self.in_pos + i]) << @as(u6, @intCast(self.bitsleft + i * 8));
                }

                self.in_pos += take;
                self.bitsleft += @intCast(take * 8);
            }
        }
    }

    inline fn alignToByte(self: *BitReader) void {
        self.in_pos -= self.bitsleft >> 3;
        self.bitbuf = 0;
        self.bitsleft = 0;
    }
};

inline fn bitReverseN(code: u32, len: u4) usize {
    const rev15: u15 = @bitReverse(@as(u15, @intCast(code)));

    return rev15 >> @as(u4, @intCast(15 - @as(u5, len)));
}

fn makeSymbolEntry(comptime kind: TreeKind, sym: u16, len: u8) u32 {
    return switch (kind) {
        .precode => (@as(u32, sym) << 8) | len,
        .litlen => if (sym < 256)
            huffdec_literal | (@as(u32, sym) << 16) | len
        else if (sym == 256)
            huffdec_exceptional | huffdec_end_of_block | len
        else if (sym <= 285)
            (@as(u32, tables.len_base[sym - 257]) << 16) | (@as(u32, tables.len_extra[sym - 257]) << 8) | len
        else
            huffdec_exceptional | len,
        .dist => if (sym < 30)
            (@as(u32, tables.dist_base[sym]) << 12) | (@as(u32, tables.dist_extra[sym]) << 8) | len
        else
            offset_exceptional | len,
    };
}

fn makeInvalidEntry(comptime kind: TreeKind, min_bits: u8) u32 {
    return switch (kind) {
        .precode, .litlen => huffdec_exceptional | min_bits,
        .dist => offset_exceptional | min_bits,
    };
}

fn makeSubtablePointer(comptime kind: TreeKind, sub_bits: u8, sub_offset: usize) u32 {
    return switch (kind) {
        .precode => unreachable,
        .litlen => huffdec_exceptional | huffdec_subtable_pointer | (@as(u32, @intCast(sub_offset)) << 16) | (@as(u32, sub_bits) << 8),
        .dist => offset_exceptional | huffdec_subtable_pointer | (@as(u32, @intCast(sub_offset)) << 16) | (@as(u32, sub_bits) << 8),
    };
}

fn buildHuffmanTable(
    comptime kind: TreeKind,
    lens: []const u8,
    comptime max_code_bits: u4,
    comptime table_bits: u4,
    table: []u32,
) tables.DecompressError!void {
    if (kind == .litlen) {
        if (lens.len <= 256 or lens[256] == 0) return error.MissingEndOfBlockCode;
    }

    var counts: [16]u16 = @splat(0);
    var max_len: usize = 0;

    for (lens) |l| {
        if (l != 0) {
            if (l > max_code_bits) return error.InvalidDynamicBlockHeader;

            counts[l] += 1;

            if (l > max_len) max_len = l;
        }
    }

    const root_size: usize = @as(usize, 1) << table_bits;
    const root_mask: usize = root_size - 1;

    if (max_len == 0) {
        if (kind == .dist) {
            @memset(table[0..root_size], makeInvalidEntry(kind, 1));

            return;
        }

        return error.IncompleteHuffmanTree;
    }

    var left: i32 = 1;

    for (1..@as(usize, max_code_bits) + 1) |l| {
        left <<= 1;
        left -= @as(i32, counts[l]);

        if (left < 0) return error.OversubscribedHuffmanTree;
    }

    if (left > 0) {
        if (kind == .precode or max_len != 1) {
            return error.IncompleteHuffmanTree;
        }

        // Single length-1 code (valid for litlen with EOB=1 or dist).
        var single_sym: u16 = 0;

        for (lens, 0..) |l, idx| {
            if (l == 1) {
                single_sym = @intCast(idx);

                break;
            }
        }

        const even_entry = makeSymbolEntry(kind, single_sym, 1);
        const odd_entry = makeInvalidEntry(kind, 1);
        var i: usize = 0;

        while (i < root_size) : (i += 2) {
            table[i] = even_entry;
            table[i + 1] = odd_entry;
        }

        return;
    }

    var offsets: [16]u16 = undefined;
    offsets[0] = 0;
    offsets[1] = 0;

    for (1..@as(usize, max_code_bits)) |l| {
        offsets[l + 1] = offsets[l] + counts[l];
    }

    var sorted_syms: [288]u16 = undefined;

    for (lens, 0..) |l, sym| {
        if (l != 0) {
            sorted_syms[offsets[l]] = @intCast(sym);
            offsets[l] += 1;
        }
    }

    var counts_left: [16]u16 = counts;
    var sym_idx: usize = 0;
    var code: u32 = 0;
    var table_used: usize = root_size;

    if (kind != .precode) {
        @memset(table[0..root_size], 0);
    }

    var len: usize = 1;

    while (len <= max_len) : ({
        len += 1;
        code <<= 1;
    }) {
        const n = counts[len];

        for (0..n) |_| {
            const sym = sorted_syms[sym_idx];
            sym_idx += 1;

            const rev_code = bitReverseN(code, @intCast(len));
            const entry = makeSymbolEntry(kind, sym, @intCast(len));

            if (len <= table_bits) {
                const stride: usize = @as(usize, 1) << @intCast(len);
                var idx: usize = rev_code;

                while (idx < root_size) : (idx += stride) {
                    table[idx] = entry;
                }
            } else {
                const prefix = rev_code & root_mask;

                if ((table[prefix] & huffdec_subtable_pointer) == 0) {
                    var rem: i32 = @as(i32, 1) << @intCast(len - table_bits);
                    var sub_len: usize = len;

                    while (sub_len < max_len) {
                        const avail: i32 = @intCast(counts_left[sub_len]);

                        if (avail >= rem) break;

                        rem = (rem - avail) << 1;
                        sub_len += 1;
                    }

                    const sub_bits: u8 = @intCast(sub_len - table_bits);
                    const sub_size: usize = @as(usize, 1) << @intCast(sub_bits);
                    const sub_off = table_used;

                    std.debug.assert(sub_off + sub_size <= table.len);

                    table_used += sub_size;
                    table[prefix] = makeSubtablePointer(kind, sub_bits, sub_off);
                }

                const ptr = table[prefix];
                const sub_bits: u4 = @truncate((ptr >> 8) & 0xf);
                const sub_off: usize = (ptr >> 16) & 0xfff;
                const sub_size: usize = @as(usize, 1) << sub_bits;
                const sub_stride: usize = @as(usize, 1) << @intCast(len - table_bits);
                var sub_idx: usize = rev_code >> table_bits;

                while (sub_idx < sub_size) : (sub_idx += sub_stride) {
                    table[sub_off + sub_idx] = entry;
                }
            }

            counts_left[len] -= 1;
            code += 1;
        }
    }
}

inline fn copyMatchFast(dst: []u8, out_pos: usize, dist: usize, len: usize) void {
    const end = out_pos + len;

    if (dist >= 16) {
        var cur: usize = out_pos;

        while (cur < end) : (cur += 16) {
            dst[cur..][0..16].* = dst[cur - dist ..][0..16].*;
        }
    } else if (dist == 1) {
        const fill: Vec16 = @splat(dst[out_pos - 1]);
        var cur: usize = out_pos;

        while (cur < end) : (cur += 16) {
            dst[cur..][0..16].* = fill;
        }
    } else {
        @memcpy(dst[out_pos..][0..dist], dst[out_pos - dist ..][0..dist]);

        var d: usize = dist;

        while (d < 16) {
            dst[out_pos + d ..][0..16].* = dst[out_pos..][0..16].*;
            d *= 2;
        }

        var cur: usize = out_pos + d;

        while (cur < end) : (cur += 16) {
            dst[cur..][0..16].* = dst[cur - d ..][0..16].*;
        }
    }
}

fn copyMatchExact(dst: []u8, out_pos: usize, dist: usize, len: usize) void {
    if (dist >= len) {
        @memcpy(dst[out_pos..][0..len], dst[out_pos - dist ..][0..len]);
    } else if (dist == 1) {
        @memset(dst[out_pos..][0..len], dst[out_pos - 1]);
    } else {
        for (0..len) |i| {
            dst[out_pos + i] = dst[out_pos - dist + i];
        }
    }
}

fn inflateBlock(
    br: *BitReader,
    dst: []u8,
    out_pos_ptr: *usize,
    litlen_table: *const [litlen_table_size]u32,
    dist_table: *const [offset_table_size]u32,
) tables.DecompressError!void {
    var out_pos = out_pos_ptr.*;
    errdefer out_pos_ptr.* = out_pos;

    // Fastloop: requires >= 16 unread input bytes and >= 274 output bytes
    // (1 optional literal + 258 max match + 15 max 16B SIMD overshoot).
    while (br.in_pos + 16 <= br.src.len and out_pos + 274 <= dst.len) {
        br.refillFast();

        var entry = litlen_table[br.bitbuf & litlen_root_mask];

        if ((entry & huffdec_literal) != 0) {
            dst[out_pos] = @truncate(entry >> 16);
            out_pos += 1;
            const clen1: u6 = @truncate(entry);

            br.bitbuf >>= clen1;
            br.bitsleft -= clen1;
            entry = litlen_table[br.bitbuf & litlen_root_mask];

            if ((entry & huffdec_literal) != 0) {
                dst[out_pos] = @truncate(entry >> 16);
                out_pos += 1;
                const clen2: u6 = @truncate(entry);
                br.bitbuf >>= clen2;
                br.bitsleft -= clen2;

                continue;
            }

            br.refillFast();
        }

        if ((entry & huffdec_exceptional) != 0) {
            if ((entry & huffdec_subtable_pointer) != 0) {
                const sub_bits: u4 = @truncate((entry >> 8) & 0xf);
                const sub_off: usize = (entry >> 16) & 0xfff;
                const sub_mask: u64 = (@as(u64, 1) << sub_bits) - 1;
                entry = litlen_table[sub_off + @as(usize, @truncate((br.bitbuf >> litlen_table_bits) & sub_mask))];

                if ((entry & huffdec_literal) != 0) {
                    dst[out_pos] = @truncate(entry >> 16);
                    out_pos += 1;
                    const clen: u6 = @truncate(entry);
                    br.bitbuf >>= clen;
                    br.bitsleft -= clen;

                    continue;
                }
            }

            if ((entry & huffdec_exceptional) != 0) {
                if ((entry & huffdec_end_of_block) != 0) {
                    const clen: u6 = @truncate(entry);
                    br.bitbuf >>= clen;
                    br.bitsleft -= clen;
                    out_pos_ptr.* = out_pos;

                    return;
                }

                return error.InvalidCode;
            }
        }

        // Valid length entry (bitsleft >= 56, max bits needed = 15 + 5 + 15 + 13 = 48).
        const l_clen: u6 = @truncate(entry);
        const l_extra: u5 = @truncate((entry >> 8) & 0xff);
        br.bitbuf >>= l_clen;
        br.bitsleft -= l_clen;
        const len: usize = ((entry >> 16) & 0x1ff) + @as(usize, @truncate(br.bitbuf & ((@as(u64, 1) << l_extra) - 1)));
        br.bitbuf >>= l_extra;
        br.bitsleft -= l_extra;

        var d_entry = dist_table[br.bitbuf & offset_root_mask];

        if ((d_entry & offset_exceptional) != 0) {
            if ((d_entry & huffdec_subtable_pointer) != 0) {
                const sub_bits: u4 = @truncate((d_entry >> 8) & 0xf);
                const sub_off: usize = (d_entry >> 16) & 0xfff;
                const sub_mask: u64 = (@as(u64, 1) << sub_bits) - 1;
                d_entry = dist_table[sub_off + @as(usize, @truncate((br.bitbuf >> offset_table_bits) & sub_mask))];
            }

            if ((d_entry & offset_exceptional) != 0) {
                return error.InvalidCode;
            }
        }

        const d_clen: u6 = @truncate(d_entry);
        const d_extra: u5 = @truncate((d_entry >> 8) & 0xf);
        br.bitbuf >>= d_clen;
        br.bitsleft -= d_clen;
        const dist: usize = ((d_entry >> 12) & 0x7fff) + @as(usize, @truncate(br.bitbuf & ((@as(u64, 1) << d_extra) - 1)));
        br.bitbuf >>= d_extra;
        br.bitsleft -= d_extra;

        if (dist > out_pos) return error.InvalidMatch;

        copyMatchFast(dst, out_pos, dist, len);

        out_pos += len;
    }

    // Slow safe loop for input/output tail.
    while (true) {
        br.refillSlow();

        if (br.bitsleft == 0) return error.TruncatedInput;

        var entry = litlen_table[br.bitbuf & litlen_root_mask];

        if ((entry & huffdec_exceptional) != 0) {
            if ((entry & huffdec_subtable_pointer) != 0) {
                const sub_bits: u4 = @truncate((entry >> 8) & 0xf);
                const sub_off: usize = (entry >> 16) & 0xfff;
                const sub_mask: u64 = (@as(u64, 1) << sub_bits) - 1;
                entry = litlen_table[sub_off + @as(usize, @truncate((br.bitbuf >> litlen_table_bits) & sub_mask))];
            }

            if ((entry & huffdec_exceptional) != 0) {
                const clen: u6 = @truncate(entry);

                if (br.bitsleft < clen) return error.TruncatedInput;

                if ((entry & huffdec_end_of_block) != 0) {
                    br.bitbuf >>= clen;
                    br.bitsleft -= clen;
                    out_pos_ptr.* = out_pos;

                    return;
                }

                return error.InvalidCode;
            }
        }

        const clen: u6 = @truncate(entry);

        if ((entry & huffdec_literal) != 0) {
            if (br.bitsleft < clen) return error.TruncatedInput;
            if (out_pos >= dst.len) return error.OutputTooLarge;

            br.bitbuf >>= clen;
            br.bitsleft -= clen;
            dst[out_pos] = @truncate(entry >> 16);
            out_pos += 1;

            continue;
        }

        const l_extra: u5 = @truncate((entry >> 8) & 0xff);

        if (br.bitsleft < @as(u32, clen) + l_extra) return error.TruncatedInput;

        br.bitbuf >>= clen;
        br.bitsleft -= clen;
        const len: usize = ((entry >> 16) & 0x1ff) + @as(usize, @truncate(br.bitbuf & ((@as(u64, 1) << l_extra) - 1)));
        br.bitbuf >>= l_extra;
        br.bitsleft -= l_extra;

        br.refillSlow();

        if (br.bitsleft == 0) return error.TruncatedInput;

        var d_entry = dist_table[br.bitbuf & offset_root_mask];

        if ((d_entry & offset_exceptional) != 0) {
            if ((d_entry & huffdec_subtable_pointer) != 0) {
                const sub_bits: u4 = @truncate((d_entry >> 8) & 0xf);
                const sub_off: usize = (d_entry >> 16) & 0xfff;
                const sub_mask: u64 = (@as(u64, 1) << sub_bits) - 1;
                d_entry = dist_table[sub_off + @as(usize, @truncate((br.bitbuf >> offset_table_bits) & sub_mask))];
            }

            if ((d_entry & offset_exceptional) != 0) {
                const d_clen: u6 = @truncate(d_entry);

                if (br.bitsleft < d_clen) return error.TruncatedInput;

                return error.InvalidCode;
            }
        }

        const d_clen: u6 = @truncate(d_entry);
        const d_extra: u5 = @truncate((d_entry >> 8) & 0xf);

        if (br.bitsleft < @as(u32, d_clen) + d_extra) return error.TruncatedInput;

        br.bitbuf >>= d_clen;
        br.bitsleft -= d_clen;
        const dist: usize = ((d_entry >> 12) & 0x7fff) + @as(usize, @truncate(br.bitbuf & ((@as(u64, 1) << d_extra) - 1)));
        br.bitbuf >>= d_extra;
        br.bitsleft -= d_extra;

        if (dist > out_pos) return error.InvalidMatch;
        if (out_pos + len > dst.len) return error.OutputTooLarge;

        copyMatchExact(dst, out_pos, dist, len);

        out_pos += len;
    }
}

const RawResult = struct {
    consumed: usize,
    written: usize,
};

fn inflateDeflateRaw(src: []const u8, dst: []u8) tables.DecompressError!RawResult {
    var br = BitReader.init(src);
    var out_pos: usize = 0;
    var litlen_table: [litlen_table_size]u32 = undefined;
    var dist_table: [offset_table_size]u32 = undefined;
    var precode_table: [precode_table_size]u32 = undefined;

    while (true) {
        br.refillSlow();

        if (br.bitsleft < 3) return error.TruncatedInput;

        const bfinal = (br.bitbuf & 1) != 0;
        const btype: u2 = @truncate((br.bitbuf >> 1) & 3);
        br.bitbuf >>= 3;
        br.bitsleft -= 3;

        switch (btype) {
            0 => {
                br.alignToByte();

                if (br.src.len - br.in_pos < 4) return error.TruncatedInput;

                const len = std.mem.readInt(u16, br.src[br.in_pos..][0..2], .little);
                const nlen = std.mem.readInt(u16, br.src[br.in_pos + 2 ..][0..2], .little);
                br.in_pos += 4;

                if (len != ~nlen) return error.WrongStoredBlockNlen;
                if (br.src.len - br.in_pos < len) return error.TruncatedInput;
                if (out_pos + len > dst.len) return error.OutputTooLarge;

                @memcpy(dst[out_pos..][0..len], br.src[br.in_pos..][0..len]);

                br.in_pos += len;
                out_pos += len;
            },
            1 => {
                try inflateBlock(&br, dst, &out_pos, &fixed_litlen_table, &fixed_dist_table);
            },
            2 => {
                br.refillSlow();

                if (br.bitsleft < 14) return error.TruncatedInput;

                const num_litlen_syms: usize = @as(usize, @truncate(br.bitbuf & 0x1f)) + 257;
                const num_dist_syms: usize = @as(usize, @truncate((br.bitbuf >> 5) & 0x1f)) + 1;
                const num_precode_syms: usize = @as(usize, @truncate((br.bitbuf >> 10) & 0xf)) + 4;
                br.bitbuf >>= 14;
                br.bitsleft -= 14;

                if (num_litlen_syms > 286 or num_dist_syms > 30) {
                    return error.InvalidDynamicBlockHeader;
                }

                var precode_lens: [19]u8 = @splat(0);

                for (tables.precode_order[0..num_precode_syms]) |sym_idx| {
                    br.refillSlow();

                    if (br.bitsleft < 3) return error.TruncatedInput;

                    precode_lens[sym_idx] = @truncate(br.bitbuf & 7);
                    br.bitbuf >>= 3;
                    br.bitsleft -= 3;
                }

                try buildHuffmanTable(.precode, &precode_lens, 7, precode_table_bits, &precode_table);

                var lens: [286 + 30]u8 = @splat(0);
                const total_syms = num_litlen_syms + num_dist_syms;
                var i: usize = 0;

                while (i < total_syms) {
                    br.refillSlow();

                    if (br.bitsleft == 0) return error.TruncatedInput;

                    const entry = precode_table[br.bitbuf & (precode_table_size - 1)];
                    const clen: u6 = @truncate(entry);

                    if (br.bitsleft < clen) return error.TruncatedInput;
                    if ((entry & huffdec_exceptional) != 0) return error.InvalidCode;

                    br.bitbuf >>= clen;
                    br.bitsleft -= clen;
                    const sym: u8 = @truncate(entry >> 8);

                    if (sym < 16) {
                        lens[i] = sym;
                        i += 1;
                    } else if (sym == 16) {
                        if (i == 0) return error.InvalidDynamicBlockHeader;
                        if (br.bitsleft < 2) return error.TruncatedInput;

                        const rep: usize = @as(usize, @truncate(br.bitbuf & 3)) + 3;
                        br.bitbuf >>= 2;
                        br.bitsleft -= 2;

                        if (i + rep > total_syms) return error.InvalidDynamicBlockHeader;

                        @memset(lens[i..][0..rep], lens[i - 1]);

                        i += rep;
                    } else if (sym == 17) {
                        if (br.bitsleft < 3) return error.TruncatedInput;

                        const rep: usize = @as(usize, @truncate(br.bitbuf & 7)) + 3;
                        br.bitbuf >>= 3;
                        br.bitsleft -= 3;

                        if (i + rep > total_syms) return error.InvalidDynamicBlockHeader;

                        @memset(lens[i..][0..rep], 0);

                        i += rep;
                    } else {
                        if (br.bitsleft < 7) return error.TruncatedInput;

                        const rep: usize = @as(usize, @truncate(br.bitbuf & 0x7f)) + 11;
                        br.bitbuf >>= 7;
                        br.bitsleft -= 7;

                        if (i + rep > total_syms) return error.InvalidDynamicBlockHeader;

                        @memset(lens[i..][0..rep], 0);

                        i += rep;
                    }
                }

                try buildHuffmanTable(.litlen, lens[0..num_litlen_syms], 15, litlen_table_bits, &litlen_table);
                try buildHuffmanTable(.dist, lens[num_litlen_syms..total_syms], 15, offset_table_bits, &dist_table);
                try inflateBlock(&br, dst, &out_pos, &litlen_table, &dist_table);
            },
            3 => return error.InvalidBlockType,
        }

        if (bfinal) break;
    }

    br.alignToByte();

    return .{
        .consumed = br.in_pos,
        .written = out_pos,
    };
}

pub fn decompressRawInto(src: []const u8, dst: []u8) tables.DecompressError!usize {
    const res = try inflateDeflateRaw(src, dst);

    if (res.consumed != src.len) return error.TrailingData;

    return res.written;
}

pub fn decompressZlibInto(src: []const u8, dst: []u8) tables.DecompressError!usize {
    if (src.len < 2) return error.TruncatedInput;

    const cmf = src[0];
    const flg = src[1];

    if ((cmf & 0x0f) != 8 or (cmf >> 4) > 7) return error.InvalidHeader;
    if (std.mem.readInt(u16, src[0..2], .big) % 31 != 0) return error.InvalidHeader;
    if ((flg & 0x20) != 0) return error.UnsupportedDictionary;

    const res = try inflateDeflateRaw(src[2..], dst);
    const trailer_pos = 2 + res.consumed;

    if (src.len - trailer_pos < 4) return error.TruncatedInput;

    const expected_adler = std.mem.readInt(u32, src[trailer_pos..][0..4], .big);

    if (trailer_pos + 4 != src.len) return error.TrailingData;
    if (checksum.adler32(dst[0..res.written]) != expected_adler) return error.InvalidChecksum;

    return res.written;
}

pub fn decompressGzipInto(src: []const u8, dst: []u8) tables.DecompressError!usize {
    if (src.len == 0) return error.TruncatedInput;

    var in_pos: usize = 0;
    var total_out: usize = 0;

    while (in_pos < src.len) {
        if (src.len - in_pos < 10) return error.TruncatedInput;

        const hdr_start = in_pos;

        if (src[in_pos] != 0x1f or src[in_pos + 1] != 0x8b or src[in_pos + 2] != 0x08) {
            return error.InvalidHeader;
        }

        const flags = src[in_pos + 3];

        if ((flags & 0xe0) != 0) return error.InvalidHeader;

        in_pos += 10;

        if ((flags & 0x04) != 0) {
            if (src.len - in_pos < 2) return error.TruncatedInput;

            const xlen = std.mem.readInt(u16, src[in_pos..][0..2], .little);

            in_pos += 2;

            if (src.len - in_pos < xlen) return error.TruncatedInput;

            in_pos += xlen;
        }

        if ((flags & 0x08) != 0) {
            const name_len = std.mem.indexOfScalar(u8, src[in_pos..], 0) orelse return error.TruncatedInput;

            in_pos += name_len + 1;
        }

        if ((flags & 0x10) != 0) {
            const comment_len = std.mem.indexOfScalar(u8, src[in_pos..], 0) orelse return error.TruncatedInput;

            in_pos += comment_len + 1;
        }

        if ((flags & 0x02) != 0) {
            if (src.len - in_pos < 2) return error.TruncatedInput;

            const expected_hcrc = std.mem.readInt(u16, src[in_pos..][0..2], .little);
            const actual_hcrc: u16 = @truncate(checksum.crc32(src[hdr_start..in_pos]));

            if (actual_hcrc != expected_hcrc) return error.InvalidHeaderChecksum;

            in_pos += 2;
        }

        const res = try inflateDeflateRaw(src[in_pos..], dst[total_out..]);

        in_pos += res.consumed;

        const member_out = dst[total_out .. total_out + res.written];
        total_out += res.written;

        if (src.len - in_pos < 8) return error.TruncatedInput;

        const expected_crc = std.mem.readInt(u32, src[in_pos..][0..4], .little);
        const expected_isize = std.mem.readInt(u32, src[in_pos + 4 ..][0..4], .little);

        in_pos += 8;

        if (checksum.crc32(member_out) != expected_crc) return error.InvalidChecksum;
        if (@as(u32, @truncate(member_out.len)) != expected_isize) return error.InvalidLength;
    }

    return total_out;
}

pub fn decompressInto(src: []const u8, dst: []u8, container: tables.Container) tables.DecompressError!usize {
    return switch (container) {
        .raw => decompressRawInto(src, dst),
        .zlib => decompressZlibInto(src, dst),
        .gzip => decompressGzipInto(src, dst),
    };
}

pub fn decompress(
    allocator: std.mem.Allocator,
    src: []const u8,
    container: tables.Container,
    max_output_len: usize,
) tables.DecompressError![]u8 {
    var cap: usize = @min(@max(src.len *| 4, 4096), max_output_len);

    while (true) {
        const buf = allocator.alloc(u8, cap) catch return error.OutOfMemory;

        if (decompressInto(src, buf, container)) |written| {
            if (written == buf.len) return buf;
            if (allocator.resize(buf, written)) return buf[0..written];

            const exact = allocator.alloc(u8, written) catch {
                allocator.free(buf);

                return error.OutOfMemory;
            };

            @memcpy(exact, buf[0..written]);
            allocator.free(buf);

            return exact;
        } else |err| {
            allocator.free(buf);

            if (err == error.OutputTooLarge and cap < max_output_len) {
                cap = @min(cap *| 2, max_output_len);

                continue;
            }

            return err;
        }
    }
}

pub fn decompressRaw(allocator: std.mem.Allocator, src: []const u8, max_output_len: usize) tables.DecompressError![]u8 {
    return decompress(allocator, src, .raw, max_output_len);
}

pub fn decompressZlib(allocator: std.mem.Allocator, src: []const u8, max_output_len: usize) tables.DecompressError![]u8 {
    return decompress(allocator, src, .zlib, max_output_len);
}

pub fn decompressGzip(allocator: std.mem.Allocator, src: []const u8, max_output_len: usize) tables.DecompressError![]u8 {
    return decompress(allocator, src, .gzip, max_output_len);
}
