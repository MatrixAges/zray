const std = @import("std");
const builtin = @import("builtin");
const adler_base: u32 = 65521;
const adler_nmax: usize = 5552;
const adler_simd_blocks_max: usize = 120; // 120 * 32 = 3840 <= 5552; max lane <= 30600 <= 65535

const adler_w_hi: @Vector(16, u16) = .{
    32, 31, 30, 29, 28, 27, 26, 25, 24, 23, 22, 21, 20, 19, 18, 17,
};

const adler_w_lo: @Vector(16, u16) = .{
    16, 15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1,
};

/// Updates an Adler-32 checksum using a scalar unrolled loop.
pub fn adler32Scalar(init_val: u32, data: []const u8) u32 {
    var s1: u32 = (init_val & 0xffff) % adler_base;
    var s2: u32 = ((init_val >> 16) & 0xffff) % adler_base;
    var pos: usize = 0;

    while (pos < data.len) {
        const chunk_end = @min(pos + adler_nmax, data.len);

        while (pos + 16 <= chunk_end) : (pos += 16) {
            inline for (0..16) |j| {
                s1 +%= data[pos + j];
                s2 +%= s1;
            }
        }

        while (pos < chunk_end) : (pos += 1) {
            s1 +%= data[pos];
            s2 +%= s1;
        }

        s1 %= adler_base;
        s2 %= adler_base;
    }

    return s1 | (s2 << 16);
}

/// Updates an Adler-32 checksum using SIMD 32-byte blocks when available.
pub fn adler32Update(init_val: u32, data: []const u8) u32 {
    if (comptime builtin.zig_backend != .stage2_llvm) {
        return adler32Scalar(init_val, data);
    }

    if (data.len < 32) {
        return adler32Scalar(init_val, data);
    }

    var s1: u32 = (init_val & 0xffff) % adler_base;
    var s2: u32 = ((init_val >> 16) & 0xffff) % adler_base;
    var pos: usize = 0;

    while (pos + 32 <= data.len) {
        const blocks = @min((data.len - pos) / 32, adler_simd_blocks_max);
        s2 +%= @as(u32, @intCast(blocks)) *% 32 *% s1;
        var v_a: @Vector(16, u16) = @splat(0);
        var v_b: @Vector(16, u16) = @splat(0);
        var v_p: @Vector(16, u32) = @splat(0);

        for (0..blocks) |_| {
            v_p +%= @as(@Vector(16, u32), v_a) +% @as(@Vector(16, u32), v_b);

            const va: @Vector(16, u8) = data[pos..][0..16].*;
            const vb: @Vector(16, u8) = data[pos + 16 ..][0..16].*;
            v_a +%= va;
            v_b +%= vb;
            pos += 32;
        }

        const va32: @Vector(16, u32) = v_a;
        const vb32: @Vector(16, u32) = v_b;
        const sum_s1 = @reduce(.Add, va32 +% vb32);
        const sum_p = @reduce(.Add, v_p);
        const sum_w = @reduce(.Add, (va32 *% @as(@Vector(16, u32), adler_w_hi)) +% (vb32 *% @as(@Vector(16, u32), adler_w_lo)));

        s1 = (s1 +% sum_s1) % adler_base;
        s2 = (s2 +% (sum_p *% 32) +% sum_w) % adler_base;
    }

    if (pos < data.len) {
        while (pos < data.len) : (pos += 1) {
            s1 +%= data[pos];
            s2 +%= s1;
        }

        s1 %= adler_base;
        s2 %= adler_base;
    }

    return s1 | (s2 << 16);
}

/// Computes the Adler-32 checksum of `data`.
pub fn adler32(data: []const u8) u32 {
    return adler32Update(1, data);
}

const crc32_poly_refl: u32 = 0xEDB88320;
const crc32_poly_full: u64 = 0x104C11DB7;

const crc32_tables: [8][256]u32 = blk: {
    @setEvalBranchQuota(25000);

    var t: [8][256]u32 = undefined;

    for (0..256) |i| {
        var c: u32 = @intCast(i);

        for (0..8) |_| {
            c = (c >> 1) ^ ((c & 1) * crc32_poly_refl);
        }

        t[0][i] = c;
    }

    for (1..8) |k| {
        for (0..256) |i| {
            const prev = t[k - 1][i];
            t[k][i] = (prev >> 8) ^ t[0][prev & 0xff];
        }
    }

    break :blk t;
};

fn crc32Slice8(init_crc: u32, data: []const u8) u32 {
    var crc = init_crc;
    var i: usize = 0;

    while (i + 8 <= data.len) : (i += 8) {
        const lo = std.mem.readInt(u32, data[i..][0..4], .little);
        const hi = std.mem.readInt(u32, data[i + 4 ..][0..4], .little);
        const c = crc ^ lo;

        crc = crc32_tables[7][c & 0xff] ^
            crc32_tables[6][(c >> 8) & 0xff] ^
            crc32_tables[5][(c >> 16) & 0xff] ^
            crc32_tables[4][(c >> 24) & 0xff] ^
            crc32_tables[3][hi & 0xff] ^
            crc32_tables[2][(hi >> 8) & 0xff] ^
            crc32_tables[1][(hi >> 16) & 0xff] ^
            crc32_tables[0][(hi >> 24) & 0xff];
    }

    while (i < data.len) : (i += 1) {
        crc = crc32_tables[0][(crc ^ data[i]) & 0xff] ^ (crc >> 8);
    }

    return crc;
}

/// Updates an IEEE 802.3 CRC-32 checksum using portable slicing-by-8.
pub fn crc32Scalar(init_val: u32, data: []const u8) u32 {
    return ~crc32Slice8(~init_val, data);
}

fn gf2MulMod32(a_in: u64, b_in: u64) u32 {
    var acc: u64 = 0;
    var a = a_in;
    var b = b_in;

    while (b != 0) {
        if ((b & 1) != 0) acc ^= a;
        b >>= 1;
        a <<= 1;

        if ((a & (@as(u64, 1) << 32)) != 0) a ^= crc32_poly_full;
    }

    return @truncate(acc);
}

fn gf2PowMod32(exp_in: u32) u32 {
    var res: u64 = 1;
    var base: u64 = 2;
    var exp = exp_in;

    while (exp > 0) {
        if ((exp & 1) != 0) res = gf2MulMod32(res, base);

        base = gf2MulMod32(base, base);

        exp >>= 1;
    }

    return @truncate(res);
}

fn crcFoldConst(exp: u32) u64 {
    return @as(u64, @bitReverse(gf2PowMod32(exp))) << 1;
}

const crc_k_512: @Vector(2, u64) = blk: {
    @setEvalBranchQuota(5000);

    break :blk .{ crcFoldConst(512 + 32), crcFoldConst(512 - 32) };
};

const crc_k_256: @Vector(2, u64) = blk: {
    @setEvalBranchQuota(5000);

    break :blk .{ crcFoldConst(256 + 32), crcFoldConst(256 - 32) };
};

const crc_k_128: @Vector(2, u64) = blk: {
    @setEvalBranchQuota(5000);

    break :blk .{ crcFoldConst(128 + 32), crcFoldConst(128 - 32) };
};

const crc_k_rk4: @Vector(2, u64) = blk: {
    @setEvalBranchQuota(5000);

    break :blk .{ crcFoldConst(128 - 32), 0 };
};

const crc_k_rk5: @Vector(2, u64) = blk: {
    @setEvalBranchQuota(5000);

    break :blk .{ crcFoldConst(64), 0 };
};

const crc_k_mu: @Vector(2, u64) = blk: {
    @setEvalBranchQuota(5000);

    var rem: u65 = @as(u65, 1) << 64;
    var mu_norm: u33 = 0;
    var i: usize = 33;

    while (i > 0) {
        i -= 1;

        if (((rem >> @intCast(i + 32)) & 1) != 0) {
            mu_norm |= @as(u33, 1) << @intCast(i);
            rem ^= @as(u65, crc32_poly_full) << @intCast(i);
        }
    }

    break :blk .{ @as(u64, @bitReverse(mu_norm)), 0 };
};

const crc_k_poly: @Vector(2, u64) = .{
    @as(u64, @bitReverse(@as(u33, crc32_poly_full))),
    0,
};

comptime {
    if (crc_k_512[0] != 0x154442bd4 or crc_k_512[1] != 0x1c6e41596) @compileError("crc_k_512 mismatch");
    if (crc_k_128[0] != 0x1751997d0 or crc_k_128[1] != 0x0ccaa009e) @compileError("crc_k_128 mismatch");
    if (crc_k_rk5[0] != 0x163cd6124) @compileError("crc_k_rk5 mismatch");
    if (crc_k_mu[0] != 0x1f7011641 or crc_k_poly[0] != 0x1db710641) @compileError("crc Barrett mismatch");
}

inline fn load128(ptr: [*]const u8) @Vector(2, u64) {
    const v: @Vector(16, u8) = ptr[0..16].*;

    return @bitCast(v);
}

inline fn clmulLoLo(a: @Vector(2, u64), b: @Vector(2, u64)) @Vector(2, u64) {
    if (comptime builtin.cpu.arch == .aarch64) {
        return asm (
            \\pmull %[ret].1q, %[a].1d, %[b].1d
            : [ret] "=w" (-> @Vector(2, u64)),
            : [a] "w" (a),
              [b] "w" (b),
        );
    } else {
        return asm (
            \\pclmulqdq $0x00, %[b], %[a]
            : [a] "=x" (-> @Vector(2, u64)),
            : [b] "x" (b),
              [_] "0" (a),
        );
    }
}

inline fn clmulHiHi(a: @Vector(2, u64), b: @Vector(2, u64)) @Vector(2, u64) {
    if (comptime builtin.cpu.arch == .aarch64) {
        return asm (
            \\pmull2 %[ret].1q, %[a].2d, %[b].2d
            : [ret] "=w" (-> @Vector(2, u64)),
            : [a] "w" (a),
              [b] "w" (b),
        );
    } else {
        return asm (
            \\pclmulqdq $0x11, %[b], %[a]
            : [a] "=x" (-> @Vector(2, u64)),
            : [b] "x" (b),
              [_] "0" (a),
        );
    }
}

inline fn foldVec(v: @Vector(2, u64), k: @Vector(2, u64)) @Vector(2, u64) {
    return clmulLoLo(v, k) ^ clmulHiHi(v, k);
}

inline fn fold128To32(x: @Vector(2, u64)) u32 {
    const mask32: @Vector(2, u64) = .{ 0xFFFFFFFF, 0 };
    const zero4: @Vector(4, u32) = .{ 0, 0, 0, 0 };
    const t0 = clmulLoLo(x, crc_k_rk4);
    const hi_in_lo: @Vector(2, u64) = .{ x[1], 0 };
    const xmm0 = t0 ^ hi_in_lo;
    const words0: @Vector(4, u32) = @bitCast(xmm0);
    const shifted0: @Vector(2, u64) = @bitCast(@shuffle(u32, words0, zero4, [4]i32{ 1, 2, 3, -1 }));
    const xmm1 = shifted0 ^ clmulLoLo(xmm0 & mask32, crc_k_rk5);
    const t1 = clmulLoLo(xmm1 & mask32, crc_k_mu);
    const t2 = clmulLoLo(t1 & mask32, crc_k_poly);
    const res = xmm1 ^ t2;

    return @truncate(res[0] >> 32);
}

fn crc32ArmHw(init_crc: u32, slice: []const u8) u32 {
    var crc = init_crc;
    var i: usize = 0;

    while (i + 8 <= slice.len) : (i += 8) {
        const val = std.mem.readInt(u64, slice[i..][0..8], .little);

        crc = asm (
            \\crc32x %[ret:w], %[crc:w], %[val:x]
            : [ret] "=r" (-> u32),
            : [crc] "r" (crc),
              [val] "r" (val),
        );
    }

    if (i + 4 <= slice.len) {
        const val = std.mem.readInt(u32, slice[i..][0..4], .little);

        crc = asm (
            \\crc32w %[ret:w], %[crc:w], %[val:w]
            : [ret] "=r" (-> u32),
            : [crc] "r" (crc),
              [val] "r" (val),
        );

        i += 4;
    }

    if (i + 2 <= slice.len) {
        const val: u32 = std.mem.readInt(u16, slice[i..][0..2], .little);

        crc = asm (
            \\crc32h %[ret:w], %[crc:w], %[val:w]
            : [ret] "=r" (-> u32),
            : [crc] "r" (crc),
              [val] "r" (val),
        );

        i += 2;
    }

    if (i < slice.len) {
        const val: u32 = slice[i];

        crc = asm (
            \\crc32b %[ret:w], %[crc:w], %[val:w]
            : [ret] "=r" (-> u32),
            : [crc] "r" (crc),
              [val] "r" (val),
        );
    }

    return crc;
}

inline fn crc32Tail(crc: u32, tail: []const u8) u32 {
    if (comptime builtin.cpu.arch == .aarch64 and builtin.cpu.has(.aarch64, .crc)) {
        return crc32ArmHw(crc, tail);
    }

    return crc32Slice8(crc, tail);
}

fn crc32Clmul(init_val: u32, data: []const u8) u32 {
    var crc = ~init_val;
    const has_arm_crc = comptime (builtin.cpu.arch == .aarch64 and builtin.cpu.has(.aarch64, .crc));

    if (has_arm_crc and data.len < 64) {
        return ~crc32ArmHw(crc, data);
    }

    if (data.len < 16) {
        return ~crc32Tail(crc, data);
    }

    var pos: usize = 0;
    var x: @Vector(2, u64) = undefined;

    if (data.len >= 64) {
        var v0 = load128(data.ptr) ^ @Vector(2, u64){ crc, 0 };
        var v1 = load128(data.ptr + 16);
        var v2 = load128(data.ptr + 32);
        var v3 = load128(data.ptr + 48);

        pos = 64;

        while (pos + 64 <= data.len) : (pos += 64) {
            v0 = foldVec(v0, crc_k_512) ^ load128(data.ptr + pos);
            v1 = foldVec(v1, crc_k_512) ^ load128(data.ptr + pos + 16);
            v2 = foldVec(v2, crc_k_512) ^ load128(data.ptr + pos + 32);
            v3 = foldVec(v3, crc_k_512) ^ load128(data.ptr + pos + 48);
        }

        v2 ^= foldVec(v0, crc_k_256);
        v3 ^= foldVec(v1, crc_k_256);
        x = v3 ^ foldVec(v2, crc_k_128);
    } else {
        x = load128(data.ptr) ^ @Vector(2, u64){ crc, 0 };
        pos = 16;
    }

    while (pos + 16 <= data.len) : (pos += 16) {
        x = foldVec(x, crc_k_128) ^ load128(data.ptr + pos);
    }

    crc = fold128To32(x);

    if (pos < data.len) {
        crc = crc32Tail(crc, data[pos..]);
    }

    return ~crc;
}

/// Updates an IEEE 802.3 CRC-32 checksum using hardware acceleration when available.
pub fn crc32Update(init_val: u32, data: []const u8) u32 {
    if (comptime builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .aarch64) {
        if (comptime builtin.cpu.has(.aarch64, .aes)) {
            return crc32Clmul(init_val, data);
        } else if (comptime builtin.cpu.has(.aarch64, .crc)) {
            return ~crc32ArmHw(~init_val, data);
        } else {
            return crc32Scalar(init_val, data);
        }
    } else if (comptime builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .x86_64) {
        if (comptime builtin.cpu.has(.x86, .pclmul)) {
            return crc32Clmul(init_val, data);
        } else {
            return crc32Scalar(init_val, data);
        }
    } else {
        return crc32Scalar(init_val, data);
    }
}

/// Computes the IEEE 802.3 CRC-32 checksum of `data`.
pub fn crc32(data: []const u8) u32 {
    return crc32Update(0, data);
}
