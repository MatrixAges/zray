const std = @import("std");
const builtin = @import("builtin");
pub const Vec16 = @Vector(16, u8);
pub const Vec16i8 = @Vector(16, i8);
pub const Vec32 = @Vector(32, u8);
pub const Vec8u16 = @Vector(8, u16);
pub const Vec16u16 = @Vector(16, u16);
pub const Vec4u32 = @Vector(4, u32);
pub const Vec8u32 = @Vector(8, u32);
pub const Vec2u64 = @Vector(2, u64);
pub const Vec4u64 = @Vector(4, u64);
pub const Vec8u64 = @Vector(8, u64);

pub inline fn llvmSimdEnabled(comptime force_scalar: bool) bool {
    if (force_scalar) return false;

    return builtin.zig_backend == .stage2_llvm and
        (builtin.cpu.arch == .aarch64 or builtin.cpu.arch == .x86_64);
}

pub const Block64 = struct {
    c0: Vec16,
    c1: Vec16,
    c2: Vec16,
    c3: Vec16,
    pub inline fn load(ptr: [*]const u8) Block64 {
        return .{
            .c0 = ptr[0..16].*,
            .c1 = ptr[16..32].*,
            .c2 = ptr[32..48].*,
            .c3 = ptr[48..64].*,
        };
    }

    pub inline fn reduceOr(self: Block64) Vec16 {
        return (self.c0 | self.c1) | (self.c2 | self.c3);
    }

    pub inline fn isAscii(self: Block64) bool {
        return @reduce(.Max, self.reduceOr()) < 0x80;
    }
};

pub inline fn tbl16(table: Vec16, idx: Vec16, comptime force_scalar: bool) Vec16 {
    if (comptime !force_scalar and builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .aarch64) {
        return asm (
            \\tbl %[ret].16b, { %[tbl].16b }, %[idx].16b
            : [ret] "=w" (-> Vec16),
            : [tbl] "w" (table),
              [idx] "w" (idx),
        );
    } else if (comptime !force_scalar and builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .x86_64 and builtin.cpu.has(.x86, .ssse3)) {
        return asm (
            \\pshufb %[idx], %[tbl]
            : [tbl] "=x" (-> Vec16),
            : [idx] "x" (idx),
              [_] "0" (table),
        );
    } else {
        const t: [16]u8 = table;
        const ix: [16]u8 = idx;
        var out: [16]u8 = undefined;

        for (0..16) |k| {
            out[k] = if (ix[k] < 16) t[ix[k]] else 0;
        }

        return out;
    }
}

/// ARM64 `pshufb`-style lookup where high bit `>= 0x80` returns 0, otherwise uses `idx & 0x0f`.
pub inline fn pshufb16(table: Vec16, idx: Vec16, comptime force_scalar: bool) Vec16 {
    if (comptime !force_scalar and builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .x86_64 and builtin.cpu.has(.x86, .ssse3)) {
        return asm (
            \\pshufb %[idx], %[tbl]
            : [tbl] "=x" (-> Vec16),
            : [idx] "x" (idx),
              [_] "0" (table),
        );
    } else if (comptime !force_scalar and builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .aarch64) {
        // On NEON `tbl` zeroes any index >= 16, whereas `pshufb` masks low 4 bits unless bit 7 is set.
        // Masking `(idx & 0x8f)` preserves bit 7 so >= 0x80 maps to >= 16 -> 0, and 0..127 maps to 0..15.
        return tbl16(table, idx & @as(Vec16, @splat(0x8f)), false);
    } else {
        const t: [16]u8 = table;
        const ix: [16]u8 = idx;
        var out: [16]u8 = undefined;

        for (0..16) |k| {
            out[k] = if ((ix[k] & 0x80) != 0) 0 else t[ix[k] & 0x0f];
        }

        return out;
    }
}

pub inline fn addp16(a: Vec16, b: Vec16, comptime force_scalar: bool) Vec16 {
    if (comptime !force_scalar and builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .aarch64) {
        return asm (
            \\addp %[ret].16b, %[a].16b, %[b].16b
            : [ret] "=w" (-> Vec16),
            : [a] "w" (a),
              [b] "w" (b),
        );
    } else {
        const aa: [16]u8 = a;
        const bb: [16]u8 = b;
        var out: [16]u8 = undefined;

        for (0..8) |k| {
            out[k] = aa[2 * k] +% aa[2 * k + 1];
            out[8 + k] = bb[2 * k] +% bb[2 * k + 1];
        }

        return out;
    }
}

pub inline fn prevBytes16(comptime n: u8, cur: Vec16, prev: Vec16) Vec16 {
    const mask: [16]i32 = comptime blk: {
        var m: [16]i32 = undefined;

        for (0..16) |i| {
            m[i] = if (i < n) -@as(i32, @intCast(16 - n + i + 1)) else @as(i32, @intCast(i - n));
        }

        break :blk m;
    };

    return @shuffle(u8, cur, prev, mask);
}

const neon_bit_mask: Vec16 = .{ 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80 };

pub inline fn movemask16(v: Vec16, comptime force_scalar: bool) u16 {
    if (comptime !force_scalar and builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .x86_64) {
        const m: u32 = asm (
            \\pmovmskb %[v], %[ret]
            : [ret] "=r" (-> u32),
            : [v] "x" (v),
        );

        return @truncate(m);
    } else if (comptime !force_scalar and builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .aarch64) {
        const m = (v >> @as(@Vector(16, u3), @splat(7))) *% neon_bit_mask;
        var sum = addp16(m, m, false);
        sum = addp16(sum, sum, false);
        sum = addp16(sum, sum, false);

        const words: Vec8u16 = @bitCast(sum);

        return words[0];
    } else {
        const bytes: [16]u8 = v;
        var mask: u16 = 0;

        for (0..16) |k| {
            if ((bytes[k] & 0x80) != 0) mask |= @as(u16, 1) << @intCast(k);
        }

        return mask;
    }
}

pub inline fn movemaskBulk64(p0: Vec16, p1: Vec16, p2: Vec16, p3: Vec16, comptime force_scalar: bool) u64 {
    if (comptime !force_scalar and builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .aarch64) {
        var sum0 = addp16(p0 & neon_bit_mask, p1 & neon_bit_mask, false);
        const sum1 = addp16(p2 & neon_bit_mask, p3 & neon_bit_mask, false);

        sum0 = addp16(sum0, sum1, false);
        sum0 = addp16(sum0, sum0, false);

        const lanes: Vec2u64 = @bitCast(sum0);

        return lanes[0];
    } else {
        return @as(u64, movemask16(p0, force_scalar)) |
            (@as(u64, movemask16(p1, force_scalar)) << 16) |
            (@as(u64, movemask16(p2, force_scalar)) << 32) |
            (@as(u64, movemask16(p3, force_scalar)) << 48);
    }
}

pub inline fn eqMask64(b: Block64, needle: u8, comptime force_scalar: bool) u64 {
    const splat_v: Vec16 = @splat(needle);

    if (comptime !force_scalar and builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .aarch64) {
        const ff: Vec16 = @splat(0xff);
        const zz: Vec16 = @splat(0);

        return movemaskBulk64(
            @select(u8, b.c0 == splat_v, ff, zz),
            @select(u8, b.c1 == splat_v, ff, zz),
            @select(u8, b.c2 == splat_v, ff, zz),
            @select(u8, b.c3 == splat_v, ff, zz),
            false,
        );
    } else {
        return @as(u64, boolMask16(b.c0 == splat_v)) |
            (@as(u64, boolMask16(b.c1 == splat_v)) << 16) |
            (@as(u64, boolMask16(b.c2 == splat_v)) << 32) |
            (@as(u64, boolMask16(b.c3 == splat_v)) << 48);
    }
}

pub inline fn boolMask16(lanes: @Vector(16, bool)) u16 {
    const mask: u16 = @bitCast(lanes);

    return if (comptime builtin.cpu.arch.endian() == .little) mask else @bitReverse(mask);
}

pub inline fn reverseBits64(x: u64, comptime force_scalar: bool) u64 {
    if (comptime !force_scalar and builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .aarch64) {
        return asm (
            \\rbit %[ret], %[x]
            : [ret] "=r" (-> u64),
            : [x] "r" (x),
        );
    }

    return @bitReverse(x);
}

pub inline fn prefixXor64(bitmask: u64, comptime use_hw_clmul: bool, comptime force_scalar: bool) u64 {
    if (comptime !force_scalar and builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .x86_64 and use_hw_clmul and builtin.cpu.has(.x86, .pclmul)) {
        const ones: @Vector(2, u64) = .{ 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF };
        const q: @Vector(2, u64) = .{ bitmask, 0 };

        const prod: @Vector(2, u64) = asm (
            \\pclmulqdq $0, %[ones], %[q]
            : [q] "=x" (-> @Vector(2, u64)),
            : [ones] "x" (ones),
              [_] "0" (q),
        );

        return prod[0];
    } else if (comptime !force_scalar and builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .aarch64 and use_hw_clmul and builtin.cpu.has(.aarch64, .aes)) {
        const ones: @Vector(1, u64) = .{0xFFFFFFFFFFFFFFFF};
        const q: @Vector(1, u64) = .{bitmask};

        const prod: @Vector(2, u64) = asm (
            \\pmull %[ret].1q, %[q].1d, %[ones].1d
            : [ret] "=w" (-> @Vector(2, u64)),
            : [q] "w" (q),
              [ones] "w" (ones),
        );

        return prod[0];
    } else {
        var m = bitmask;
        m ^= m << 1;
        m ^= m << 2;
        m ^= m << 4;
        m ^= m << 8;
        m ^= m << 16;
        m ^= m << 32;

        return m;
    }
}
