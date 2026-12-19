const std = @import("std");
const builtin = @import("builtin");
const simd = @import("simd_ops.zig");
const Vec16 = simd.Vec16;
const Block64 = simd.Block64;
pub const NT_STREAM_THRESHOLD: usize = 256 * 1024;

pub fn Mem(comptime force_scalar: bool) type {
    return struct {
        const use_simd = simd.llvmSimdEnabled(force_scalar);

        inline fn readWord(comptime Word: type, ptr: [*]const u8) Word {
            return @bitCast(ptr[0..@sizeOf(Word)].*);
        }

        inline fn readBe(comptime Word: type, ptr: [*]const u8) Word {
            return std.mem.readInt(Word, ptr[0..@sizeOf(Word)], .big);
        }
        inline fn copyScalarWords(dst: []u8, src: []const u8) void {
            const n = @min(dst.len, src.len);
            var off: usize = 0;

            while (off + 8 <= n) : (off += 8) {
                const w: u64 = @bitCast(src[off..][0..8].*);
                dst[off..][0..8].* = @bitCast(w);
            }

            while (off < n) : (off += 1) {
                dst[off] = src[off];
            }
        }

        inline fn copyScalarFixed(comptime N: usize, dst: *[N]u8, src: *const [N]u8) void {
            copyScalarWords(dst[0..N], src[0..N]);
        }

        inline fn eqlScalarWords(a: [*]const u8, b: [*]const u8, n: usize) bool {
            var off: usize = 0;

            while (off + 8 <= n) : (off += 8) {
                if (readWord(u64, a + off) != readWord(u64, b + off)) return false;
            }

            if (off < n) {
                return readWord(u64, a + n - 8) == readWord(u64, b + n - 8);
            }

            return true;
        }
        inline fn eqlScalarFixed(comptime N: usize, ap: [*]const u8, bp: [*]const u8) bool {
            return eqlScalarWords(ap, bp, N);
        }
        inline fn cmpBlock16(a: [*]const u8, b: [*]const u8, off: usize) ?std.math.Order {
            const va0 = readBe(u64, a + off);
            const vb0 = readBe(u64, b + off);

            if (va0 != vb0) return std.math.order(va0, vb0);

            const va1 = readBe(u64, a + off + 8);
            const vb1 = readBe(u64, b + off + 8);

            if (va1 != vb1) return std.math.order(va1, vb1);

            return null;
        }
        pub inline fn copyBytes(dst: []u8, src: []const u8) void {
            const n = @min(dst.len, src.len);

            if (n == 0) return;

            if (n == 1) {
                dst[0] = src[0];

                return;
            }

            if (n <= 3) {
                const h = src[0..2].*;
                const t = src[n - 2 ..][0..2].*;
                dst[0..2].* = h;
                dst[n - 2 ..][0..2].* = t;

                return;
            }

            if (n <= 7) {
                const h = src[0..4].*;
                const t = src[n - 4 ..][0..4].*;
                dst[0..4].* = h;
                dst[n - 4 ..][0..4].* = t;

                return;
            }

            if (n <= 16) {
                const h = src[0..8].*;
                const t = src[n - 8 ..][0..8].*;
                dst[0..8].* = h;
                dst[n - 8 ..][0..8].* = t;

                return;
            }

            if (n <= 32) {
                if (comptime use_simd) {
                    const v0: Vec16 = src[0..16].*;
                    const v1: Vec16 = src[n - 16 ..][0..16].*;
                    dst[0..16].* = v0;
                    dst[n - 16 ..][0..16].* = v1;
                } else {
                    copyScalarWords(dst[0..n], src[0..n]);
                }

                return;
            }

            if (n <= 64) {
                if (comptime use_simd) {
                    const v0: Vec16 = src[0..16].*;
                    const v1: Vec16 = src[16..32].*;
                    const v2: Vec16 = src[n - 32 ..][0..16].*;
                    const v3: Vec16 = src[n - 16 ..][0..16].*;
                    dst[0..16].* = v0;
                    dst[16..32].* = v1;
                    dst[n - 32 ..][0..16].* = v2;
                    dst[n - 16 ..][0..16].* = v3;
                } else {
                    copyScalarWords(dst[0..n], src[0..n]);
                }

                return;
            }

            copyBytesLarge(dst[0..n], src[0..n]);
        }
        pub inline fn copyBytesFixed(comptime N: usize, dst: *[N]u8, src: *const [N]u8) void {
            if (comptime N == 0) return;

            if (comptime N == 1) {
                dst[0] = src[0];

                return;
            }

            if (comptime N <= 3) {
                const h = src[0..2].*;
                const t = src[N - 2 ..][0..2].*;
                dst[0..2].* = h;
                dst[N - 2 ..][0..2].* = t;

                return;
            }

            if (comptime N <= 7) {
                const h = src[0..4].*;
                const t = src[N - 4 ..][0..4].*;
                dst[0..4].* = h;
                dst[N - 4 ..][0..4].* = t;

                return;
            }

            if (comptime N <= 16) {
                const h = src[0..8].*;
                const t = src[N - 8 ..][0..8].*;
                dst[0..8].* = h;
                dst[N - 8 ..][0..8].* = t;

                return;
            }

            if (comptime N <= 32) {
                if (comptime use_simd) {
                    const v0: Vec16 = src[0..16].*;
                    const v1: Vec16 = src[N - 16 ..][0..16].*;
                    dst[0..16].* = v0;
                    dst[N - 16 ..][0..16].* = v1;
                } else {
                    copyScalarFixed(N, dst, src);
                }

                return;
            }

            if (comptime N <= 64) {
                if (comptime use_simd) {
                    const v0: Vec16 = src[0..16].*;
                    const v1: Vec16 = src[16..32].*;
                    const v2: Vec16 = src[N - 32 ..][0..16].*;
                    const v3: Vec16 = src[N - 16 ..][0..16].*;
                    dst[0..16].* = v0;
                    dst[16..32].* = v1;
                    dst[N - 32 ..][0..16].* = v2;
                    dst[N - 16 ..][0..16].* = v3;
                } else {
                    copyScalarFixed(N, dst, src);
                }

                return;
            }

            copyBytesLarge(dst, src);
        }
        pub fn copyBytesLarge(dst: []u8, src: []const u8) void {
            const n = @min(dst.len, src.len);

            if (comptime use_simd) {
                if (n >= NT_STREAM_THRESHOLD) {
                    copyBytesNonTemporal(dst[0..n], src[0..n]);

                    return;
                }
            }

            copyBytesSimd64(dst[0..n], src[0..n]);
        }
        pub fn copyBytesSimd64(dst: []u8, src: []const u8) void {
            const n = @min(dst.len, src.len);

            if (n <= 64) {
                copyBytes(dst[0..n], src[0..n]);

                return;
            }

            if (comptime use_simd) {
                var off: usize = 0;

                while (off + 64 <= n) : (off += 64) {
                    const v0: Vec16 = src[off..][0..16].*;
                    const v1: Vec16 = src[off + 16 ..][0..16].*;
                    const v2: Vec16 = src[off + 32 ..][0..16].*;
                    const v3: Vec16 = src[off + 48 ..][0..16].*;
                    dst[off..][0..16].* = v0;
                    dst[off + 16 ..][0..16].* = v1;
                    dst[off + 32 ..][0..16].* = v2;
                    dst[off + 48 ..][0..16].* = v3;
                }

                if (off < n) {
                    const tail_off = n - 64;
                    const v0: Vec16 = src[tail_off..][0..16].*;
                    const v1: Vec16 = src[tail_off + 16 ..][0..16].*;
                    const v2: Vec16 = src[tail_off + 32 ..][0..16].*;
                    const v3: Vec16 = src[tail_off + 48 ..][0..16].*;
                    dst[tail_off..][0..16].* = v0;
                    dst[tail_off + 16 ..][0..16].* = v1;
                    dst[tail_off + 32 ..][0..16].* = v2;
                    dst[tail_off + 48 ..][0..16].* = v3;
                }
            } else {
                copyScalarWords(dst[0..n], src[0..n]);
            }
        }
        pub fn copyBytesNonTemporal(dst: []u8, src: []const u8) void {
            const n = @min(dst.len, src.len);

            if (n < 128 or !use_simd) {
                copyBytesSimd64(dst[0..n], src[0..n]);

                return;
            }

            if (dst.ptr == src.ptr) return;

            dst[0..16].* = src[0..16].*;

            var off: usize = 16 - (@intFromPtr(dst.ptr) & 15);

            if (comptime builtin.cpu.arch == .aarch64 and builtin.cpu.has(.aarch64, .neon)) {
                while (off + 64 <= n) : (off += 64) {
                    const v0: Vec16 = src[off..][0..16].*;
                    const v1: Vec16 = src[off + 16 ..][0..16].*;
                    const v2: Vec16 = src[off + 32 ..][0..16].*;
                    const v3: Vec16 = src[off + 48 ..][0..16].*;

                    asm volatile ("stnp %[a:q], %[b:q], [%[p]]"
                        :
                        : [a] "w" (v0),
                          [b] "w" (v1),
                          [p] "r" (dst.ptr + off),
                        : .{ .memory = true }
                    );

                    asm volatile ("stnp %[a:q], %[b:q], [%[p]]"
                        :
                        : [a] "w" (v2),
                          [b] "w" (v3),
                          [p] "r" (dst.ptr + off + 32),
                        : .{ .memory = true }
                    );
                }

                asm volatile ("dmb ishst"
                    :
                    :
                    : .{ .memory = true }
                );
            } else if (comptime builtin.cpu.arch == .x86_64 and builtin.cpu.has(.x86, .sse2)) {
                while (off + 64 <= n) : (off += 64) {
                    const v0: Vec16 = src[off..][0..16].*;
                    const v1: Vec16 = src[off + 16 ..][0..16].*;
                    const v2: Vec16 = src[off + 32 ..][0..16].*;
                    const v3: Vec16 = src[off + 48 ..][0..16].*;

                    asm volatile ("movntdq %[v], (%[p])"
                        :
                        : [v] "x" (v0),
                          [p] "r" (dst.ptr + off),
                        : .{ .memory = true }
                    );

                    asm volatile ("movntdq %[v], (%[p])"
                        :
                        : [v] "x" (v1),
                          [p] "r" (dst.ptr + off + 16),
                        : .{ .memory = true }
                    );

                    asm volatile ("movntdq %[v], (%[p])"
                        :
                        : [v] "x" (v2),
                          [p] "r" (dst.ptr + off + 32),
                        : .{ .memory = true }
                    );

                    asm volatile ("movntdq %[v], (%[p])"
                        :
                        : [v] "x" (v3),
                          [p] "r" (dst.ptr + off + 48),
                        : .{ .memory = true }
                    );
                }

                asm volatile ("sfence"
                    :
                    :
                    : .{ .memory = true }
                );
            } else {
                copyBytesSimd64(dst[0..n], src[0..n]);

                return;
            }

            if (off < n) {
                const tail_off = n - 64;
                const v0: Vec16 = src[tail_off..][0..16].*;
                const v1: Vec16 = src[tail_off + 16 ..][0..16].*;
                const v2: Vec16 = src[tail_off + 32 ..][0..16].*;
                const v3: Vec16 = src[tail_off + 48 ..][0..16].*;
                dst[tail_off..][0..16].* = v0;
                dst[tail_off + 16 ..][0..16].* = v1;
                dst[tail_off + 32 ..][0..16].* = v2;
                dst[tail_off + 48 ..][0..16].* = v3;
            }
        }
        pub inline fn copySlice(comptime T: type, dst: []T, src: []const T) void {
            if (comptime @sizeOf(T) == 0) return;

            const n = @min(dst.len, src.len);

            if (n == 0) return;

            copyBytes(std.mem.sliceAsBytes(dst[0..n]), std.mem.sliceAsBytes(src[0..n]));
        }
        pub inline fn eqlBytes(a: []const u8, b: []const u8) bool {
            if (a.len != b.len) return false;
            if (a.ptr == b.ptr or a.len == 0) return true;

            const n = a.len;

            if (n == 1) return a[0] == b[0];

            if (n <= 3) {
                const d0 = readWord(u16, a.ptr) ^ readWord(u16, b.ptr);
                const d1 = readWord(u16, a.ptr + n - 2) ^ readWord(u16, b.ptr + n - 2);

                return (d0 | d1) == 0;
            }

            if (n <= 7) {
                const d0 = readWord(u32, a.ptr) ^ readWord(u32, b.ptr);
                const d1 = readWord(u32, a.ptr + n - 4) ^ readWord(u32, b.ptr + n - 4);

                return (d0 | d1) == 0;
            }

            if (n <= 16) {
                const d0 = readWord(u64, a.ptr) ^ readWord(u64, b.ptr);
                const d1 = readWord(u64, a.ptr + n - 8) ^ readWord(u64, b.ptr + n - 8);

                return (d0 | d1) == 0;
            }

            if (n <= 32) {
                if (comptime use_simd) {
                    const va0: Vec16 = a[0..16].*;
                    const vb0: Vec16 = b[0..16].*;
                    const va1: Vec16 = a[n - 16 ..][0..16].*;
                    const vb1: Vec16 = b[n - 16 ..][0..16].*;

                    return @reduce(.Or, (va0 ^ vb0) | (va1 ^ vb1)) == 0;
                } else {
                    return eqlScalarWords(a.ptr, b.ptr, n);
                }
            }

            if (n <= 64) {
                if (comptime use_simd) {
                    const va0: Vec16 = a[0..16].*;
                    const vb0: Vec16 = b[0..16].*;
                    const va1: Vec16 = a[16..32].*;
                    const vb1: Vec16 = b[16..32].*;
                    const va2: Vec16 = a[n - 32 ..][0..16].*;
                    const vb2: Vec16 = b[n - 32 ..][0..16].*;
                    const va3: Vec16 = a[n - 16 ..][0..16].*;
                    const vb3: Vec16 = b[n - 16 ..][0..16].*;
                    const diff = ((va0 ^ vb0) | (va1 ^ vb1)) | ((va2 ^ vb2) | (va3 ^ vb3));

                    return @reduce(.Or, diff) == 0;
                } else {
                    return eqlScalarWords(a.ptr, b.ptr, n);
                }
            }

            return eqlBytesLarge(a, b);
        }
        pub inline fn eqlBytesFixed(comptime N: usize, a: []const u8, b: *const [N]u8) bool {
            if (a.len != N) return false;
            if (comptime N == 0) return true;

            const ap = a.ptr;
            const bp: [*]const u8 = b;

            if (ap == bp) return true;
            if (comptime N == 1) return ap[0] == bp[0];

            if (comptime N <= 3) {
                const d0 = readWord(u16, ap) ^ readWord(u16, bp);
                const d1 = readWord(u16, ap + N - 2) ^ readWord(u16, bp + N - 2);

                return (d0 | d1) == 0;
            }

            if (comptime N <= 7) {
                const d0 = readWord(u32, ap) ^ readWord(u32, bp);
                const d1 = readWord(u32, ap + N - 4) ^ readWord(u32, bp + N - 4);

                return (d0 | d1) == 0;
            }

            if (comptime N <= 16) {
                const d0 = readWord(u64, ap) ^ readWord(u64, bp);
                const d1 = readWord(u64, ap + N - 8) ^ readWord(u64, bp + N - 8);

                return (d0 | d1) == 0;
            }

            if (comptime N <= 32) {
                if (comptime use_simd) {
                    const va0: Vec16 = ap[0..16].*;
                    const vb0: Vec16 = bp[0..16].*;
                    const va1: Vec16 = (ap + N - 16)[0..16].*;
                    const vb1: Vec16 = (bp + N - 16)[0..16].*;

                    return @reduce(.Or, (va0 ^ vb0) | (va1 ^ vb1)) == 0;
                } else {
                    return eqlScalarFixed(N, ap, bp);
                }
            }

            if (comptime N <= 64) {
                if (comptime use_simd) {
                    const va0: Vec16 = ap[0..16].*;
                    const vb0: Vec16 = bp[0..16].*;
                    const va1: Vec16 = ap[16..32].*;
                    const vb1: Vec16 = bp[16..32].*;
                    const va2: Vec16 = (ap + N - 32)[0..16].*;
                    const vb2: Vec16 = (bp + N - 32)[0..16].*;
                    const va3: Vec16 = (ap + N - 16)[0..16].*;
                    const vb3: Vec16 = (bp + N - 16)[0..16].*;
                    const diff = ((va0 ^ vb0) | (va1 ^ vb1)) | ((va2 ^ vb2) | (va3 ^ vb3));

                    return @reduce(.Or, diff) == 0;
                } else {
                    return eqlScalarFixed(N, ap, bp);
                }
            }

            return eqlBytesLarge(a, b);
        }
        pub fn eqlBytesLarge(a: []const u8, b: []const u8) bool {
            if (a.len != b.len) return false;
            if (a.ptr == b.ptr or a.len == 0) return true;

            const n = a.len;

            if (n <= 64) return eqlBytes(a, b);

            if (comptime use_simd) {
                var off: usize = 0;

                while (off + 64 <= n) : (off += 64) {
                    const ba = Block64.load(a.ptr + off);
                    const bb = Block64.load(b.ptr + off);
                    const diff = ((ba.c0 ^ bb.c0) | (ba.c1 ^ bb.c1)) | ((ba.c2 ^ bb.c2) | (ba.c3 ^ bb.c3));

                    if (@reduce(.Or, diff) != 0) {
                        @branchHint(.cold);

                        return false;
                    }
                }

                if (off < n) {
                    const tail_off = n - 64;
                    const ba = Block64.load(a.ptr + tail_off);
                    const bb = Block64.load(b.ptr + tail_off);
                    const diff = ((ba.c0 ^ bb.c0) | (ba.c1 ^ bb.c1)) | ((ba.c2 ^ bb.c2) | (ba.c3 ^ bb.c3));

                    if (@reduce(.Or, diff) != 0) return false;
                }

                return true;
            } else {
                return eqlScalarWords(a.ptr, b.ptr, n);
            }
        }
        pub inline fn orderBytes(a: []const u8, b: []const u8) std.math.Order {
            if (a.ptr == b.ptr) return std.math.order(a.len, b.len);

            const min_len = @min(a.len, b.len);

            if (min_len == 0) return std.math.order(a.len, b.len);

            if (min_len == 1) {
                if (a[0] != b[0]) return std.math.order(a[0], b[0]);

                return std.math.order(a.len, b.len);
            }

            if (min_len <= 3) {
                const va0 = readBe(u16, a.ptr);
                const vb0 = readBe(u16, b.ptr);

                if (va0 != vb0) return std.math.order(va0, vb0);

                const va1 = readBe(u16, a.ptr + min_len - 2);
                const vb1 = readBe(u16, b.ptr + min_len - 2);

                if (va1 != vb1) return std.math.order(va1, vb1);

                return std.math.order(a.len, b.len);
            }

            if (min_len <= 7) {
                const va0 = readBe(u32, a.ptr);
                const vb0 = readBe(u32, b.ptr);

                if (va0 != vb0) return std.math.order(va0, vb0);

                const va1 = readBe(u32, a.ptr + min_len - 4);
                const vb1 = readBe(u32, b.ptr + min_len - 4);

                if (va1 != vb1) return std.math.order(va1, vb1);

                return std.math.order(a.len, b.len);
            }

            if (min_len <= 16) {
                const va0 = readBe(u64, a.ptr);
                const vb0 = readBe(u64, b.ptr);

                if (va0 != vb0) return std.math.order(va0, vb0);

                const va1 = readBe(u64, a.ptr + min_len - 8);
                const vb1 = readBe(u64, b.ptr + min_len - 8);

                if (va1 != vb1) return std.math.order(va1, vb1);

                return std.math.order(a.len, b.len);
            }

            return orderBytesLarge(a, b);
        }
        pub fn orderBytesLarge(a: []const u8, b: []const u8) std.math.Order {
            if (a.ptr == b.ptr) return std.math.order(a.len, b.len);

            const min_len = @min(a.len, b.len);

            if (min_len <= 16) return orderBytes(a, b);

            if (comptime use_simd) {
                var i: usize = 0;

                while (i + 64 <= min_len) : (i += 64) {
                    const ba = Block64.load(a.ptr + i);
                    const bb = Block64.load(b.ptr + i);
                    const d0 = ba.c0 ^ bb.c0;
                    const d1 = ba.c1 ^ bb.c1;
                    const d2 = ba.c2 ^ bb.c2;
                    const d3 = ba.c3 ^ bb.c3;

                    if (@reduce(.Or, (d0 | d1) | (d2 | d3)) != 0) {
                        @branchHint(.cold);

                        if (@reduce(.Or, d0) != 0) return cmpBlock16(a.ptr, b.ptr, i).?;
                        if (@reduce(.Or, d1) != 0) return cmpBlock16(a.ptr, b.ptr, i + 16).?;
                        if (@reduce(.Or, d2) != 0) return cmpBlock16(a.ptr, b.ptr, i + 32).?;

                        return cmpBlock16(a.ptr, b.ptr, i + 48).?;
                    }
                }

                while (i + 16 <= min_len) : (i += 16) {
                    const va: Vec16 = a[i..][0..16].*;
                    const vb: Vec16 = b[i..][0..16].*;

                    if (@reduce(.Or, va ^ vb) != 0) {
                        return cmpBlock16(a.ptr, b.ptr, i).?;
                    }
                }

                if (i < min_len) {
                    if (cmpBlock16(a.ptr, b.ptr, min_len - 16)) |ord| return ord;
                }
            } else {
                var i: usize = 0;

                while (i + 8 <= min_len) : (i += 8) {
                    const va = readBe(u64, a.ptr + i);
                    const vb = readBe(u64, b.ptr + i);

                    if (va != vb) return std.math.order(va, vb);
                }

                if (i < min_len) {
                    const va = readBe(u64, a.ptr + min_len - 8);
                    const vb = readBe(u64, b.ptr + min_len - 8);

                    if (va != vb) return std.math.order(va, vb);
                }
            }

            return std.math.order(a.len, b.len);
        }
        pub inline fn lessThanBytes(a: []const u8, b: []const u8) bool {
            return orderBytes(a, b) == .lt;
        }
    };
}
