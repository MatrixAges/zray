const std = @import("std");
const simd = @import("../simd_ops.zig");
const bytes_mod = @import("../bytes.zig");
const types = @import("types.zig");
const Vec16 = simd.Vec16;
const Block64 = simd.Block64;

inline fn isAsciiAlpha(b: u8) bool {
    return (b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z');
}

pub inline fn eqlIgnoreAsciiCase(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;

    for (a, b) |ca, cb| {
        if (ca == cb) continue;
        if (!isAsciiAlpha(cb) or (ca | 0x20) != (cb | 0x20)) return false;
    }

    return true;
}

pub const Teddy8 = struct {
    lo_lut: [3]Vec16,
    hi_lut: [3]Vec16,
    fp_len: u8,
    pieces: []types.LiteralPiece,
    bucket_patterns: [8][8]u8,
    bucket_counts: [8]u8,
    min_piece_len: usize,
    max_piece_len: usize,
    allocator: std.mem.Allocator,
    pub fn compile(allocator: std.mem.Allocator, raw_pieces: []const types.LiteralPiece) types.Error!?Teddy8 {
        if (raw_pieces.len == 0 or raw_pieces.len > 64) return null;

        var min_len: usize = std.math.maxInt(usize);
        var max_len: usize = 0;

        for (raw_pieces) |p| {
            if (p.bytes.len == 0) return null;
            if (p.bytes.len < min_len) min_len = p.bytes.len;
            if (p.bytes.len > max_len) max_len = p.bytes.len;
        }

        const fp_len: u8 = @intCast(@min(min_len, 3));
        const pieces = try allocator.alloc(types.LiteralPiece, raw_pieces.len);
        var cloned: usize = 0;

        errdefer {
            for (pieces[0..cloned]) |p| allocator.free(p.bytes);

            allocator.free(pieces);
        }

        for (raw_pieces, 0..) |p, idx| {
            const copy = try allocator.dupe(u8, p.bytes);

            pieces[idx] = .{
                .bytes = copy,
                .case_insensitive = p.case_insensitive,
            };

            cloned += 1;
        }

        var lo_arr: [3][16]u8 = .{
            @splat(0),
            @splat(0),
            @splat(0),
        };

        var hi_arr: [3][16]u8 = .{
            @splat(0),
            @splat(0),
            @splat(0),
        };

        var bucket_patterns: [8][8]u8 = .{
            .{ 0, 0, 0, 0, 0, 0, 0, 0 },
            .{ 0, 0, 0, 0, 0, 0, 0, 0 },
            .{ 0, 0, 0, 0, 0, 0, 0, 0 },
            .{ 0, 0, 0, 0, 0, 0, 0, 0 },
            .{ 0, 0, 0, 0, 0, 0, 0, 0 },
            .{ 0, 0, 0, 0, 0, 0, 0, 0 },
            .{ 0, 0, 0, 0, 0, 0, 0, 0 },
            .{ 0, 0, 0, 0, 0, 0, 0, 0 },
        };

        var bucket_counts: [8]u8 = .{ 0, 0, 0, 0, 0, 0, 0, 0 };

        for (pieces, 0..) |p, idx| {
            const bucket: u3 = @intCast(idx & 7);
            const bit: u8 = @as(u8, 1) << bucket;
            const slot = bucket_counts[bucket];
            bucket_patterns[bucket][slot] = @intCast(idx);
            bucket_counts[bucket] = slot + 1;

            for (0..fp_len) |f| {
                const b = p.bytes[f];
                lo_arr[f][b & 0x0F] |= bit;
                hi_arr[f][b >> 4] |= bit;

                if (p.case_insensitive and isAsciiAlpha(b)) {
                    const fb = b ^ 0x20;
                    lo_arr[f][fb & 0x0F] |= bit;
                    hi_arr[f][fb >> 4] |= bit;
                }
            }
        }

        return .{
            .lo_lut = .{ lo_arr[0], lo_arr[1], lo_arr[2] },
            .hi_lut = .{ hi_arr[0], hi_arr[1], hi_arr[2] },
            .fp_len = fp_len,
            .pieces = pieces,
            .bucket_patterns = bucket_patterns,
            .bucket_counts = bucket_counts,
            .min_piece_len = min_len,
            .max_piece_len = max_len,
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *Teddy8) void {
        for (self.pieces) |p| self.allocator.free(p.bytes);

        self.allocator.free(self.pieces);
    }

    pub inline fn pieceMatchesAt(piece: types.LiteralPiece, haystack: []const u8, start: usize) bool {
        const len = piece.bytes.len;

        if (start + len > haystack.len) return false;

        const slice = haystack[start..][0..len];

        if (!piece.case_insensitive) {
            return bytes_mod.Bytes(false).eql(slice, piece.bytes);
        }

        return eqlIgnoreAsciiCase(slice, piece.bytes);
    }
    fn anyBucketMatchesAt(self: *const Teddy8, haystack: []const u8, cand_start: usize, bucket_mask: u8) bool {
        var bm = bucket_mask;

        while (bm != 0) : (bm &= bm - 1) {
            const b: u3 = @intCast(@ctz(bm));
            const cnt = self.bucket_counts[b];

            for (0..cnt) |k| {
                const pat_id = self.bucket_patterns[b][k];

                if (pieceMatchesAt(self.pieces[pat_id], haystack, cand_start)) {
                    return true;
                }
            }
        }

        return false;
    }
    fn emitBucketMatchesAt(
        self: *const Teddy8,
        haystack: []const u8,
        cand_start: usize,
        bucket_mask: u8,
        out: []types.SetMatch,
        written: *usize,
    ) void {
        var bm = bucket_mask;

        while (bm != 0 and written.* < out.len) : (bm &= bm - 1) {
            const b: u3 = @intCast(@ctz(bm));
            const cnt = self.bucket_counts[b];

            for (0..cnt) |k| {
                if (written.* >= out.len) return;

                const pat_id = self.bucket_patterns[b][k];
                const piece = self.pieces[pat_id];

                if (pieceMatchesAt(piece, haystack, cand_start)) {
                    out[written.*] = .{
                        .pattern_id = pat_id,
                        .end = cand_start + piece.bytes.len,
                    };

                    written.* += 1;
                }
            }
        }
    }

    const ScanMode = enum { find_first, scan_all };

    fn scanDispatch(
        self: *const Teddy8,
        haystack: []const u8,
        start: usize,
        comptime mode: ScanMode,
        out: []types.SetMatch,
        written: *usize,
    ) ?usize {
        if (start >= haystack.len or haystack.len - start < self.min_piece_len) return null;

        return switch (self.fp_len) {
            1 => self.scanFp(1, haystack, start, mode, out, written),
            2 => self.scanFp(2, haystack, start, mode, out, written),
            else => self.scanFp(3, haystack, start, mode, out, written),
        };
    }
    fn scanFp(
        self: *const Teddy8,
        comptime fp: u8,
        haystack: []const u8,
        start: usize,
        comptime mode: ScanMode,
        out: []types.SetMatch,
        written: *usize,
    ) ?usize {
        var pos = start;
        const use_simd = comptime simd.llvmSimdEnabled(false);

        if (comptime use_simd) {
            const mask0f: Vec16 = @splat(0x0F);
            const shift4: @Vector(16, u3) = @splat(4);
            const zero: Vec16 = @splat(0);
            var prev_m0: Vec16 = zero;
            var prev_m1: Vec16 = zero;

            while (pos + 64 <= haystack.len) : (pos += 64) {
                const blk = Block64.load(haystack.ptr + pos);
                var cands: [4]Vec16 = undefined;

                inline for (.{ blk.c0, blk.c1, blk.c2, blk.c3 }, 0..) |v, lane| {
                    const lo = v & mask0f;
                    const hi = v >> shift4;
                    const m0 = simd.tbl16(self.lo_lut[0], lo, false) & simd.tbl16(self.hi_lut[0], hi, false);

                    if (comptime fp == 1) {
                        cands[lane] = m0;
                    } else if (comptime fp == 2) {
                        const m1 = simd.tbl16(self.lo_lut[1], lo, false) & simd.tbl16(self.hi_lut[1], hi, false);

                        cands[lane] = simd.prevBytes16(1, m0, prev_m0) & m1;
                        prev_m0 = m0;
                    } else {
                        const m1 = simd.tbl16(self.lo_lut[1], lo, false) & simd.tbl16(self.hi_lut[1], hi, false);
                        const m2 = simd.tbl16(self.lo_lut[2], lo, false) & simd.tbl16(self.hi_lut[2], hi, false);

                        cands[lane] = simd.prevBytes16(2, m0, prev_m0) & simd.prevBytes16(1, m1, prev_m1) & m2;
                        prev_m0 = m0;
                        prev_m1 = m1;
                    }
                }

                const combined = (cands[0] | cands[1]) | (cands[2] | cands[3]);

                if (@reduce(.Or, combined) != 0) {
                    inline for (0..4) |lane| {
                        const cand_v = cands[lane];
                        const nonzero = cand_v != zero;

                        if (@reduce(.Or, nonzero)) {
                            const cand_bytes: [16]u8 = cand_v;
                            var mask = simd.boolMask16(nonzero);
                            const base = pos + lane * 16;

                            while (mask != 0) : (mask &= mask - 1) {
                                const bi = @ctz(mask);
                                const cand_start = base + bi - (fp - 1);
                                const bmask = cand_bytes[bi];

                                if (comptime mode == .find_first) {
                                    if (self.anyBucketMatchesAt(haystack, cand_start, bmask)) {
                                        return cand_start;
                                    }
                                } else {
                                    self.emitBucketMatchesAt(haystack, cand_start, bmask, out, written);

                                    if (written.* >= out.len) return null;
                                }
                            }
                        }
                    }
                }
            }

            while (pos + 16 <= haystack.len) : (pos += 16) {
                const v: Vec16 = haystack[pos..][0..16].*;
                const lo = v & mask0f;
                const hi = v >> shift4;
                const m0 = simd.tbl16(self.lo_lut[0], lo, false) & simd.tbl16(self.hi_lut[0], hi, false);
                var cand_v: Vec16 = undefined;

                if (comptime fp == 1) {
                    cand_v = m0;
                } else if (comptime fp == 2) {
                    const m1 = simd.tbl16(self.lo_lut[1], lo, false) & simd.tbl16(self.hi_lut[1], hi, false);

                    cand_v = simd.prevBytes16(1, m0, prev_m0) & m1;
                    prev_m0 = m0;
                } else {
                    const m1 = simd.tbl16(self.lo_lut[1], lo, false) & simd.tbl16(self.hi_lut[1], hi, false);
                    const m2 = simd.tbl16(self.lo_lut[2], lo, false) & simd.tbl16(self.hi_lut[2], hi, false);

                    cand_v = simd.prevBytes16(2, m0, prev_m0) & simd.prevBytes16(1, m1, prev_m1) & m2;
                    prev_m0 = m0;
                    prev_m1 = m1;
                }

                const nonzero = cand_v != zero;

                if (@reduce(.Or, nonzero)) {
                    const cand_bytes: [16]u8 = cand_v;
                    var mask = simd.boolMask16(nonzero);

                    while (mask != 0) : (mask &= mask - 1) {
                        const bi = @ctz(mask);
                        const cand_start = pos + bi - (fp - 1);
                        const bmask = cand_bytes[bi];

                        if (comptime mode == .find_first) {
                            if (self.anyBucketMatchesAt(haystack, cand_start, bmask)) {
                                return cand_start;
                            }
                        } else {
                            self.emitBucketMatchesAt(haystack, cand_start, bmask, out, written);

                            if (written.* >= out.len) return null;
                        }
                    }
                }
            }
        }

        const lo_tbls: [3][16]u8 = .{ self.lo_lut[0], self.lo_lut[1], self.lo_lut[2] };
        const hi_tbls: [3][16]u8 = .{ self.hi_lut[0], self.hi_lut[1], self.hi_lut[2] };
        var tail_pos = if (pos > start + (fp - 1)) pos - (fp - 1) else start;

        while (tail_pos + self.min_piece_len <= haystack.len) : (tail_pos += 1) {
            var bmask: u8 = 0xFF;

            inline for (0..fp) |f| {
                const b = haystack[tail_pos + f];
                bmask &= lo_tbls[f][b & 0x0F] & hi_tbls[f][b >> 4];
            }

            if (bmask != 0) {
                if (comptime mode == .find_first) {
                    if (self.anyBucketMatchesAt(haystack, tail_pos, bmask)) {
                        return tail_pos;
                    }
                } else {
                    self.emitBucketMatchesAt(haystack, tail_pos, bmask, out, written);

                    if (written.* >= out.len) return null;
                }
            }
        }

        return null;
    }
    pub fn findNextCandidate(self: *const Teddy8, haystack: []const u8, start: usize) ?usize {
        var dummy: usize = 0;

        return self.scanDispatch(haystack, start, .find_first, &.{}, &dummy);
    }
    pub fn scanExactBlock(self: *const Teddy8, haystack: []const u8, out: []types.SetMatch) usize {
        if (out.len == 0) return 0;

        var written: usize = 0;
        _ = self.scanDispatch(haystack, 0, .scan_all, out, &written);

        return written;
    }
    pub fn isMatchExact(self: *const Teddy8, haystack: []const u8) bool {
        return self.findNextCandidate(haystack, 0) != null;
    }
};

pub const SingleLiteral = struct {
    bytes: []u8,
    case_insensitive: bool,
    allocator: std.mem.Allocator,
    pub fn init(allocator: std.mem.Allocator, piece: types.LiteralPiece) types.Error!SingleLiteral {
        const copy = try allocator.dupe(u8, piece.bytes);

        return .{
            .bytes = copy,
            .case_insensitive = piece.case_insensitive,
            .allocator = allocator,
        };
    }
    pub fn deinit(self: *SingleLiteral) void {
        self.allocator.free(self.bytes);
    }
    pub fn findNext(self: *const SingleLiteral, haystack: []const u8, start: usize) ?usize {
        if (start > haystack.len) return null;
        if (self.bytes.len == 0) return start;
        if (haystack.len - start < self.bytes.len) return null;

        if (!self.case_insensitive) {
            if (self.bytes.len == 1) {
                return bytes_mod.Bytes(false).indexOfScalar(haystack, start, self.bytes[0]);
            }

            return bytes_mod.Bytes(false).indexOf(haystack, start, self.bytes);
        }

        return findNextIgnoreCase(haystack, start, self.bytes);
    }
    fn findNextIgnoreCase(haystack: []const u8, start: usize, needle: []const u8) ?usize {
        var pos = start;
        const limit = haystack.len - needle.len + 1;
        const use_simd = comptime simd.llvmSimdEnabled(false);

        if (needle.len == 1) {
            const b0 = needle[0];

            if (!isAsciiAlpha(b0)) {
                return bytes_mod.Bytes(false).indexOfScalar(haystack, start, b0);
            }

            if (comptime use_simd) {
                const bit5: Vec16 = @splat(0x20);
                const targ: Vec16 = @splat(b0 | 0x20);
                const ff: Vec16 = @splat(0xFF);
                const zz: Vec16 = @splat(0);

                while (pos + 64 <= haystack.len) : (pos += 64) {
                    const blk = Block64.load(haystack.ptr + pos);
                    const m0 = (blk.c0 | bit5) == targ;
                    const m1 = (blk.c1 | bit5) == targ;
                    const m2 = (blk.c2 | bit5) == targ;
                    const m3 = (blk.c3 | bit5) == targ;
                    const any = m0 | m1 | m2 | m3;

                    if (@reduce(.Or, any)) {
                        const bits = simd.movemaskBulk64(
                            @select(u8, m0, ff, zz),
                            @select(u8, m1, ff, zz),
                            @select(u8, m2, ff, zz),
                            @select(u8, m3, ff, zz),
                            false,
                        );

                        return pos + @ctz(bits);
                    }
                }

                while (pos + 16 <= haystack.len) : (pos += 16) {
                    const v: Vec16 = haystack[pos..][0..16].*;
                    const hits = (v | bit5) == targ;

                    if (@reduce(.Or, hits)) return pos + @ctz(simd.boolMask16(hits));
                }
            }

            const lc = b0 | 0x20;

            while (pos < haystack.len) : (pos += 1) {
                if ((haystack[pos] | 0x20) == lc) return pos;
            }

            return null;
        }

        if (comptime use_simd) {
            const off0: usize = 0;
            const off1: usize = needle.len / 2;
            const off2: usize = needle.len - 1;
            const m0_scalar: u8 = if (isAsciiAlpha(needle[off0])) 0x20 else 0;
            const m1_scalar: u8 = if (isAsciiAlpha(needle[off1])) 0x20 else 0;
            const m2_scalar: u8 = if (isAsciiAlpha(needle[off2])) 0x20 else 0;
            const mask0: Vec16 = @splat(m0_scalar);
            const mask1: Vec16 = @splat(m1_scalar);
            const mask2: Vec16 = @splat(m2_scalar);
            const n0: Vec16 = @splat(needle[off0] | m0_scalar);
            const n1: Vec16 = @splat(needle[off1] | m1_scalar);
            const n2: Vec16 = @splat(needle[off2] | m2_scalar);
            const ff: Vec16 = @splat(0xFF);
            const zz: Vec16 = @splat(0);

            while (pos + 64 <= limit) : (pos += 64) {
                const b0 = Block64.load(haystack.ptr + pos + off0);
                const b1 = Block64.load(haystack.ptr + pos + off1);
                const b2 = Block64.load(haystack.ptr + pos + off2);
                const m0 = ((b0.c0 | mask0) == n0) & ((b1.c0 | mask1) == n1) & ((b2.c0 | mask2) == n2);
                const m1 = ((b0.c1 | mask0) == n0) & ((b1.c1 | mask1) == n1) & ((b2.c1 | mask2) == n2);
                const m2 = ((b0.c2 | mask0) == n0) & ((b1.c2 | mask1) == n1) & ((b2.c2 | mask2) == n2);
                const m3 = ((b0.c3 | mask0) == n0) & ((b1.c3 | mask1) == n1) & ((b2.c3 | mask2) == n2);
                const any = m0 | m1 | m2 | m3;

                if (@reduce(.Or, any)) {
                    var bits = simd.movemaskBulk64(
                        @select(u8, m0, ff, zz),
                        @select(u8, m1, ff, zz),
                        @select(u8, m2, ff, zz),
                        @select(u8, m3, ff, zz),
                        false,
                    );

                    while (bits != 0) : (bits &= bits - 1) {
                        const at = pos + @ctz(bits);

                        if (eqlIgnoreAsciiCase(haystack[at..][0..needle.len], needle)) return at;
                    }
                }
            }

            while (pos + 16 <= limit) : (pos += 16) {
                const v0: Vec16 = haystack[pos + off0 ..][0..16].*;
                const v1: Vec16 = haystack[pos + off1 ..][0..16].*;
                const v2: Vec16 = haystack[pos + off2 ..][0..16].*;
                const hits = ((v0 | mask0) == n0) & ((v1 | mask1) == n1) & ((v2 | mask2) == n2);

                if (@reduce(.Or, hits)) {
                    var bits = simd.boolMask16(hits);

                    while (bits != 0) : (bits &= bits - 1) {
                        const at = pos + @ctz(bits);

                        if (eqlIgnoreAsciiCase(haystack[at..][0..needle.len], needle)) return at;
                    }
                }
            }
        }

        while (pos < limit) : (pos += 1) {
            if (eqlIgnoreAsciiCase(haystack[pos..][0..needle.len], needle)) return pos;
        }

        return null;
    }
};

pub const Truffle = struct {
    set: bytes_mod.ByteSet,
    pub fn initFromClass(cc: types.CharClass) Truffle {
        return .{ .set = cc.toByteSet() };
    }
    pub inline fn findNext(self: *const Truffle, haystack: []const u8, start: usize) ?usize {
        return bytes_mod.Bytes(false).findAnyBitset(haystack, start, &self.set);
    }
};

pub const Prefilter = union(enum) {
    none,
    single_byte: u8,
    single_literal: SingleLiteral,
    truffle: Truffle,
    teddy: Teddy8,
    inner_literal: struct {
        lit: SingleLiteral,
        min_prefix: usize,
        max_prefix: usize,
    },
    pub fn fromHint(allocator: std.mem.Allocator, hint: *const types.PrefilterHint) types.Error!Prefilter {
        switch (hint.*) {
            .none => return .none,
            .exact_literal, .prefix_literal => |p| {
                if (p.bytes.len == 0) return .none;

                if (p.bytes.len == 1 and !p.case_insensitive) {
                    return .{ .single_byte = p.bytes[0] };
                }

                return .{ .single_literal = try SingleLiteral.init(allocator, p) };
            },
            .inner_literal => |il| {
                if (il.bytes.len == 0) return .none;

                return .{
                    .inner_literal = .{
                        .lit = try SingleLiteral.init(allocator, .{
                            .bytes = il.bytes,
                            .case_insensitive = il.case_insensitive,
                        }),
                        .min_prefix = il.min_prefix,
                        .max_prefix = il.max_prefix,
                    },
                };
            },
            .start_class => |cc| {
                if (cc.isEmpty() or cc.isFull()) return .none;

                if (cc.singleByte()) |b| {
                    return .{ .single_byte = b };
                }

                return .{ .truffle = Truffle.initFromClass(cc) };
            },
            .multi_prefix => |mp| {
                if (mp.items.len == 0) return .none;

                if (mp.items.len == 1) {
                    const p = mp.items[0];

                    if (p.bytes.len == 0) return .none;

                    if (p.bytes.len == 1 and !p.case_insensitive) {
                        return .{ .single_byte = p.bytes[0] };
                    }

                    return .{ .single_literal = try SingleLiteral.init(allocator, p) };
                }

                if (mp.items.len <= 64) {
                    if (try Teddy8.compile(allocator, mp.items)) |t| {
                        return .{ .teddy = t };
                    }
                }

                var cc = types.CharClass.empty();

                for (mp.items) |it| {
                    if (it.bytes.len == 0) return .none;

                    const c0 = types.CharClass.fromByte(it.bytes[0], it.case_insensitive);

                    cc.orWith(c0);
                }

                if (cc.isEmpty() or cc.isFull()) return .none;

                if (cc.singleByte()) |b| {
                    return .{ .single_byte = b };
                }

                return .{ .truffle = Truffle.initFromClass(cc) };
            },
        }
    }

    pub fn deinit(self: *Prefilter) void {
        switch (self.*) {
            .single_literal => |*sl| sl.deinit(),
            .teddy => |*td| td.deinit(),
            .inner_literal => |*il| il.lit.deinit(),
            .none, .single_byte, .truffle => {},
        }
    }

    pub inline fn isStartOnly(self: *const Prefilter) bool {
        return switch (self.*) {
            .single_byte, .single_literal, .truffle, .teddy => true,
            .none, .inner_literal => false,
        };
    }

    pub inline fn findInnerLiteral(self: *const Prefilter, haystack: []const u8, min_lit_pos: usize) ?usize {
        switch (self.*) {
            .inner_literal => |*il| return il.lit.findNext(haystack, min_lit_pos),
            else => return null,
        }
    }

    pub fn findNext(self: *const Prefilter, haystack: []const u8, start: usize) ?usize {
        switch (self.*) {
            .none => return if (start <= haystack.len) start else null,
            .single_byte => |b| return bytes_mod.Bytes(false).indexOfScalar(haystack, start, b),
            .single_literal => |*sl| return sl.findNext(haystack, start),
            .truffle => |*tr| return tr.findNext(haystack, start),
            .teddy => |*td| return td.findNextCandidate(haystack, start),
            .inner_literal => |*il| {
                const search_from = start +| il.min_prefix;
                const lit_pos = il.lit.findNext(haystack, search_from) orelse return null;

                if (il.max_prefix == types.UNBOUNDED) return start;

                const back = lit_pos -| il.max_prefix;

                return @max(start, back);
            },
        }
    }
};
