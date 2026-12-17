const std = @import("std");
const simd = @import("simd_ops.zig");
const Vec16 = simd.Vec16;
const Vec16u16 = simd.Vec16u16;
const Block64 = simd.Block64;

pub const ByteSet = struct {
    hi_lut: Vec16,
    lo_lut: Vec16,
    mask: [4]u64,
    pub fn init(chars: []const u8) ByteSet {
        var mask: [4]u64 = .{ 0, 0, 0, 0 };
        var hi: [16]u8 = @splat(0);
        var lo: [16]u8 = @splat(0);

        for (chars) |c| {
            mask[c >> 6] |= @as(u64, 1) << @intCast(c & 63);
        }

        // Transposed 32B table uses 16B top + 16B bottom where `tbl(v >> 3)` tests bit `v & 7` across all 256 bytes cleanly.
        for (0..256) |b| {
            if ((mask[b >> 6] & (@as(u64, 1) << @intCast(b & 63))) != 0) {
                const row = b >> 3;
                const bit: u8 = @as(u8, 1) << @intCast(b & 7);

                if (row < 16) {
                    lo[row] |= bit;
                } else {
                    hi[row - 16] |= bit;
                }
            }
        }

        return .{
            .hi_lut = hi,
            .lo_lut = lo,
            .mask = mask,
        };
    }

    pub inline fn contains(self: *const ByteSet, b: u8) bool {
        return (self.mask[b >> 6] & (@as(u64, 1) << @intCast(b & 63))) != 0;
    }
};

const OuterByteSet = ByteSet;

pub fn Bytes(comptime force_scalar: bool) type {
    return struct {
        const use_simd = simd.llvmSimdEnabled(force_scalar);
        pub const ByteSet = OuterByteSet;
        const bit_pos_lut: Vec16 = .{ 1, 2, 4, 8, 16, 32, 64, 128, 1, 2, 4, 8, 16, 32, 64, 128 };

        pub fn findAnyBitset(haystack: []const u8, start: usize, set: *const OuterByteSet) ?usize {
            var pos = @min(start, haystack.len);

            if (comptime use_simd) {
                const shift3: @Vector(16, u3) = @splat(3);
                const sixteen: Vec16 = @splat(16);
                const mask7: Vec16 = @splat(7);
                const zero: Vec16 = @splat(0);

                while (pos + 64 <= haystack.len) : (pos += 64) {
                    const b = Block64.load(haystack.ptr + pos);

                    inline for (.{ b.c0, b.c1, b.c2, b.c3 }, 0..) |v, lane| {
                        const row = v >> shift3;

                        const group = simd.tbl16(set.lo_lut, row, force_scalar) |
                            simd.tbl16(set.hi_lut, row -% sixteen, force_scalar);

                        const bits = simd.tbl16(bit_pos_lut, v & mask7, force_scalar);
                        const hits = (group & bits) != zero;

                        if (@reduce(.Or, hits)) {
                            return pos + lane * 16 + @ctz(simd.boolMask16(hits));
                        }
                    }
                }

                while (pos + 16 <= haystack.len) : (pos += 16) {
                    const v: Vec16 = haystack[pos..][0..16].*;
                    const row = v >> shift3;

                    const group = simd.tbl16(set.lo_lut, row, force_scalar) |
                        simd.tbl16(set.hi_lut, row -% sixteen, force_scalar);

                    const bits = simd.tbl16(bit_pos_lut, v & mask7, force_scalar);
                    const hits = (group & bits) != zero;

                    if (@reduce(.Or, hits)) {
                        return pos + @ctz(simd.boolMask16(hits));
                    }
                }
            }

            while (pos < haystack.len) : (pos += 1) {
                if (set.contains(haystack[pos])) return pos;
            }

            return null;
        }
        pub fn countScalar(haystack: []const u8, needle: u8) usize {
            var pos: usize = 0;
            var total: usize = 0;

            if (comptime use_simd) {
                const target: Vec16 = @splat(needle);
                const one: Vec16 = @splat(1);
                const zero: Vec16 = @splat(0);

                while (pos + 64 * 60 <= haystack.len) {
                    var a0: Vec16 = @splat(0);
                    var a1: Vec16 = @splat(0);
                    var a2: Vec16 = @splat(0);
                    var a3: Vec16 = @splat(0);

                    for (0..60) |_| {
                        const b = Block64.load(haystack.ptr + pos);

                        a0 +%= @select(u8, b.c0 == target, one, zero);
                        a1 +%= @select(u8, b.c1 == target, one, zero);
                        a2 +%= @select(u8, b.c2 == target, one, zero);
                        a3 +%= @select(u8, b.c3 == target, one, zero);
                        pos += 64;
                    }

                    total += @reduce(.Add, @as(Vec16u16, a0) + @as(Vec16u16, a1) + @as(Vec16u16, a2) + @as(Vec16u16, a3));
                }

                var acc: Vec16u16 = @splat(0);

                while (pos + 16 <= haystack.len) : (pos += 16) {
                    const v: Vec16 = haystack[pos..][0..16].*;
                    acc += @as(Vec16u16, @select(u8, v == target, one, zero));
                }

                total += @reduce(.Add, acc);
            }

            while (pos < haystack.len) : (pos += 1) {
                if (haystack[pos] == needle) total += 1;
            }

            return total;
        }

        /// Builds compiler LineMap byte offsets for every `delimiter` (typically `\n`) in 64-byte SIMD chunks.
        /// Caller provides `out_offsets` with capacity >= countScalar or `haystack.len`. Returns written count.
        pub fn buildLineOffsets(haystack: []const u8, delimiter: u8, out_offsets: []u32) usize {
            var pos: usize = 0;
            var count: usize = 0;

            if (comptime use_simd) {
                while (pos + 64 <= haystack.len and count + 64 <= out_offsets.len) : (pos += 64) {
                    const b = Block64.load(haystack.ptr + pos);
                    var bits = simd.eqMask64(b, delimiter, force_scalar);

                    if (bits == 0) continue;

                    const base: u32 = @intCast(pos);

                    // On ARM64 rbit + clz avoids ctz emulation if needed, @ctz compiles to rbit+clz directly on LLVM!
                    while (bits != 0) {
                        out_offsets[count] = base + @as(u32, @intCast(@ctz(bits)));
                        count += 1;
                        bits &= bits - 1;
                    }
                }
            }

            while (pos < haystack.len and count < out_offsets.len) : (pos += 1) {
                if (haystack[pos] == delimiter) {
                    out_offsets[count] = @intCast(pos);
                    count += 1;
                }
            }

            return count;
        }
        pub fn indexOfScalar(haystack: []const u8, start: usize, needle: u8) ?usize {
            var pos = @min(start, haystack.len);

            if (comptime use_simd) {
                const target: Vec16 = @splat(needle);

                while (pos + 64 <= haystack.len) : (pos += 64) {
                    const b = Block64.load(haystack.ptr + pos);
                    const hit_mask = simd.eqMask64(b, needle, force_scalar);

                    if (hit_mask != 0) return pos + @ctz(hit_mask);
                }

                while (pos + 16 <= haystack.len) : (pos += 16) {
                    const v: Vec16 = haystack[pos..][0..16].*;
                    const hits = v == target;

                    if (@reduce(.Or, hits)) return pos + @ctz(simd.boolMask16(hits));
                }
            }

            while (pos < haystack.len) : (pos += 1) {
                if (haystack[pos] == needle) return pos;
            }

            return null;
        }
        pub fn indexOf(haystack: []const u8, start: usize, needle: []const u8) ?usize {
            const s = @min(start, haystack.len);

            if (needle.len == 0) return s;
            if (haystack.len - s < needle.len) return null;
            if (needle.len == 1) return indexOfScalar(haystack, s, needle[0]);

            var pos = s;
            const limit = haystack.len - needle.len + 1;

            if (comptime use_simd) {
                if (needle.len == 2) {
                    const f: Vec16 = @splat(needle[0]);
                    const l: Vec16 = @splat(needle[1]);

                    while (pos + 16 <= limit) : (pos += 16) {
                        const v0: Vec16 = haystack[pos..][0..16].*;
                        const v1: Vec16 = haystack[pos + 1 ..][0..16].*;
                        const hits = (v0 == f) & (v1 == l);

                        if (@reduce(.Or, hits)) return pos + @ctz(simd.boolMask16(hits));
                    }
                } else {
                    const off0: usize = 0;
                    const off1: usize = needle.len / 2;
                    const off2: usize = needle.len - 1;
                    const n0: Vec16 = @splat(needle[off0]);
                    const n1: Vec16 = @splat(needle[off1]);
                    const n2: Vec16 = @splat(needle[off2]);
                    const ff: Vec16 = @splat(0xFF);
                    const zz: Vec16 = @splat(0);

                    while (pos + 64 <= limit) : (pos += 64) {
                        const b0 = Block64.load(haystack.ptr + pos + off0);
                        const b1 = Block64.load(haystack.ptr + pos + off1);
                        const b2 = Block64.load(haystack.ptr + pos + off2);
                        const m0 = (b0.c0 == n0) & (b1.c0 == n1) & (b2.c0 == n2);
                        const m1 = (b0.c1 == n0) & (b1.c1 == n1) & (b2.c1 == n2);
                        const m2 = (b0.c2 == n0) & (b1.c2 == n1) & (b2.c2 == n2);
                        const m3 = (b0.c3 == n0) & (b1.c3 == n1) & (b2.c3 == n2);
                        const any = m0 | m1 | m2 | m3;

                        if (@reduce(.Or, any)) {
                            var bits = simd.movemaskBulk64(
                                @select(u8, m0, ff, zz),
                                @select(u8, m1, ff, zz),
                                @select(u8, m2, ff, zz),
                                @select(u8, m3, ff, zz),
                                force_scalar,
                            );

                            while (bits != 0) : (bits &= bits - 1) {
                                const at = pos + @ctz(bits);

                                if (eql(haystack[at..][0..needle.len], needle)) return at;
                            }
                        }
                    }

                    while (pos + 16 <= limit) : (pos += 16) {
                        const v0: Vec16 = haystack[pos + off0 ..][0..16].*;
                        const v1: Vec16 = haystack[pos + off1 ..][0..16].*;
                        const v2: Vec16 = haystack[pos + off2 ..][0..16].*;
                        const hits = (v0 == n0) & (v1 == n1) & (v2 == n2);

                        if (@reduce(.Or, hits)) {
                            var bits = simd.boolMask16(hits);

                            while (bits != 0) : (bits &= bits - 1) {
                                const at = pos + @ctz(bits);

                                if (eql(haystack[at..][0..needle.len], needle)) return at;
                            }
                        }
                    }
                }
            }

            while (pos < limit) : (pos += 1) {
                if (haystack[pos] == needle[0] and std.mem.eql(u8, haystack[pos..][0..needle.len], needle)) {
                    return pos;
                }
            }

            return null;
        }
        pub fn toLowerAscii(src: []const u8, dst: []u8) []u8 {
            const n = @min(src.len, dst.len);
            var pos: usize = 0;

            if (comptime use_simd) {
                const a_ch: Vec16 = @splat('A');
                const z_delta: Vec16 = @splat(25);
                const bit5: Vec16 = @splat(0x20);

                while (pos + 64 <= n) : (pos += 64) {
                    const b = Block64.load(src.ptr + pos);
                    dst[pos..][0..16].* = b.c0 | @select(u8, (b.c0 -% a_ch) <= z_delta, bit5, @as(Vec16, @splat(0)));
                    dst[pos + 16 ..][0..16].* = b.c1 | @select(u8, (b.c1 -% a_ch) <= z_delta, bit5, @as(Vec16, @splat(0)));
                    dst[pos + 32 ..][0..16].* = b.c2 | @select(u8, (b.c2 -% a_ch) <= z_delta, bit5, @as(Vec16, @splat(0)));
                    dst[pos + 48 ..][0..16].* = b.c3 | @select(u8, (b.c3 -% a_ch) <= z_delta, bit5, @as(Vec16, @splat(0)));
                }

                while (pos + 16 <= n) : (pos += 16) {
                    const v: Vec16 = src[pos..][0..16].*;
                    dst[pos..][0..16].* = v | @select(u8, (v -% a_ch) <= z_delta, bit5, @as(Vec16, @splat(0)));
                }
            }

            while (pos < n) : (pos += 1) {
                const c = src[pos];

                dst[pos] = if (c >= 'A' and c <= 'Z') c | 0x20 else c;
            }

            return dst[0..n];
        }
        pub fn toUpperAscii(src: []const u8, dst: []u8) []u8 {
            const n = @min(src.len, dst.len);
            var pos: usize = 0;

            if (comptime use_simd) {
                const a_ch: Vec16 = @splat('a');
                const z_delta: Vec16 = @splat(25);
                const bit5_mask: Vec16 = @splat(0xDF);
                const all_ff: Vec16 = @splat(0xFF);

                while (pos + 64 <= n) : (pos += 64) {
                    const b = Block64.load(src.ptr + pos);
                    dst[pos..][0..16].* = b.c0 & @select(u8, (b.c0 -% a_ch) <= z_delta, bit5_mask, all_ff);
                    dst[pos + 16 ..][0..16].* = b.c1 & @select(u8, (b.c1 -% a_ch) <= z_delta, bit5_mask, all_ff);
                    dst[pos + 32 ..][0..16].* = b.c2 & @select(u8, (b.c2 -% a_ch) <= z_delta, bit5_mask, all_ff);
                    dst[pos + 48 ..][0..16].* = b.c3 & @select(u8, (b.c3 -% a_ch) <= z_delta, bit5_mask, all_ff);
                }

                while (pos + 16 <= n) : (pos += 16) {
                    const v: Vec16 = src[pos..][0..16].*;
                    dst[pos..][0..16].* = v & @select(u8, (v -% a_ch) <= z_delta, bit5_mask, all_ff);
                }
            }

            while (pos < n) : (pos += 1) {
                const c = src[pos];

                dst[pos] = if (c >= 'a' and c <= 'z') c & 0xDF else c;
            }

            return dst[0..n];
        }
        pub inline fn eql(a: []const u8, b: []const u8) bool {
            if (a.len != b.len) return false;
            if (a.ptr == b.ptr) return true;

            var pos: usize = 0;

            if (comptime use_simd) {
                while (pos + 64 <= a.len) : (pos += 64) {
                    const ba = Block64.load(a.ptr + pos);
                    const bb = Block64.load(b.ptr + pos);
                    const diff = (ba.c0 ^ bb.c0) | (ba.c1 ^ bb.c1) | (ba.c2 ^ bb.c2) | (ba.c3 ^ bb.c3);

                    if (@reduce(.Or, diff) != 0) return false;
                }

                while (pos + 16 <= a.len) : (pos += 16) {
                    const va: Vec16 = a[pos..][0..16].*;
                    const vb: Vec16 = b[pos..][0..16].*;

                    if (@reduce(.Or, va ^ vb) != 0) return false;
                }
            }

            while (pos < a.len) : (pos += 1) {
                if (a[pos] != b[pos]) return false;
            }

            return true;
        }
    };
}
