const std = @import("std");
const builtin = @import("builtin");
pub const padding: usize = 64;

pub const Backend = enum {
    arm64_neon,
    x86_avx512,
    x86_avx2,
    x86_sse42,
    scalar,
};

pub const active_backend: Backend = blk: {
    if (builtin.zig_backend != .stage2_llvm) break :blk .scalar;
    if (builtin.cpu.arch == .aarch64) break :blk .arm64_neon;

    if (builtin.cpu.arch == .x86_64) {
        if (builtin.cpu.hasAll(.x86, &.{ .avx512f, .avx512bw, .avx512dq, .pclmul })) break :blk .x86_avx512;
        if (builtin.cpu.hasAll(.x86, &.{ .avx2, .pclmul })) break :blk .x86_avx2;
        if (builtin.cpu.hasAll(.x86, &.{ .sse4_2, .pclmul })) break :blk .x86_sse42;

        break :blk .x86_sse42;
    }

    break :blk .scalar;
};

pub const Vec16 = @Vector(16, u8);
pub const Vec32 = @Vector(32, u8);
pub const Vec64 = @Vector(64, u8);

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
        if (builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .aarch64) {
            // vmaxvq_u32 / vmaxvq_u8 with 0x80 test or < 0x80
            return @reduce(.Max, self.reduceOr()) < 0x80;
        }

        return @reduce(.Max, self.reduceOr()) < 0x80;
    }
};

pub inline fn tbl16(table: Vec16, idx: Vec16) Vec16 {
    if (comptime builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .aarch64) {
        return asm (
            \\tbl %[ret].16b, { %[tbl].16b }, %[idx].16b
            : [ret] "=w" (-> Vec16),
            : [tbl] "w" (table),
              [idx] "w" (idx),
        );
    } else if (comptime builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .x86_64 and builtin.cpu.has(.x86, .ssse3)) {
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

/// ARM64 vqtbx1q_u8: keeps `base` byte when index >= 16, replaces with `table[idx]` when idx < 16.
pub inline fn tbx16(base: Vec16, table: Vec16, idx: Vec16) Vec16 {
    if (comptime builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .aarch64) {
        return asm (
            \\tbx %[ret].16b, { %[tbl].16b }, %[idx].16b
            : [ret] "=w" (-> Vec16),
            : [_] "0" (base),
              [tbl] "w" (table),
              [idx] "w" (idx),
        );
    } else {
        const t: [16]u8 = table;
        const ix: [16]u8 = idx;
        const b: [16]u8 = base;
        var out: [16]u8 = undefined;

        for (0..16) |k| {
            out[k] = if (ix[k] < 16) t[ix[k]] else b[k];
        }

        return out;
    }
}

/// NEON `vpaddq_u8` (`addp v.16b, a.16b, b.16b`)
pub inline fn addp16(a: Vec16, b: Vec16) Vec16 {
    if (comptime builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .aarch64) {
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

        inline for (0..8) |k| {
            out[k] = aa[2 * k] +% aa[2 * k + 1];
            out[8 + k] = bb[2 * k] +% bb[2 * k + 1];
        }

        return out;
    }
}

/// NEON `vextq_u8(prev, cur, 16 - N)`: shifts in N trailing bytes from `prev` into `cur`.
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

/// Converts 4 byte-mask vectors (each lane 0x00 or 0xFF) into a 64-bit bitmask.
pub inline fn movemaskBulk(p0: Vec16, p1: Vec16, p2: Vec16, p3: Vec16) u64 {
    if (comptime builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .aarch64) {
        var sum0 = addp16(p0 & neon_bit_mask, p1 & neon_bit_mask);
        const sum1 = addp16(p2 & neon_bit_mask, p3 & neon_bit_mask);

        sum0 = addp16(sum0, sum1);
        sum0 = addp16(sum0, sum0);

        const lanes: @Vector(2, u64) = @bitCast(sum0);

        return lanes[0];
    } else if (comptime builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .x86_64) {
        const m0: u16 = movemask16(p0);
        const m1: u16 = movemask16(p1);
        const m2: u16 = movemask16(p2);
        const m3: u16 = movemask16(p3);

        return @as(u64, m0) | (@as(u64, m1) << 16) | (@as(u64, m2) << 32) | (@as(u64, m3) << 48);
    } else {
        return @as(u64, movemask16(p0)) |
            (@as(u64, movemask16(p1)) << 16) |
            (@as(u64, movemask16(p2)) << 32) |
            (@as(u64, movemask16(p3)) << 48);
    }
}

pub inline fn movemask16(v: Vec16) u16 {
    if (comptime builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .x86_64) {
        const m: u32 = asm (
            \\pmovmskb %[v], %[ret]
            : [ret] "=r" (-> u32),
            : [v] "x" (v),
        );

        return @truncate(m);
    } else if (comptime builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .aarch64) {
        // High bit of each byte -> bitmask via bit_mask & 3x addp
        const m = (v >> @as(Vec16, @splat(7))) *% neon_bit_mask;
        var sum = addp16(m, m);
        sum = addp16(sum, sum);
        sum = addp16(sum, sum);

        const words: @Vector(8, u16) = @bitCast(sum);

        return words[0];
    } else {
        const bytes: [16]u8 = v;
        var mask: u16 = 0;

        inline for (0..16) |k| {
            if ((bytes[k] & 0x80) != 0) mask |= @as(u16, 1) << @intCast(k);
        }

        return mask;
    }
}

/// Fast 16-byte boolean predicate mask -> u16 (assumes each lane is 0x00 or 0xFF).
pub inline fn boolMask16(lanes: @Vector(16, bool)) u16 {
    const mask: u16 = @bitCast(lanes);

    return if (comptime builtin.cpu.arch.endian() == .little) mask else @bitReverse(mask);
}

/// Fast 16-byte predicate from `Vec16` of 0x00/0xFF (for ARM64 `v == c` -> `@bitCast` directly!).
pub inline fn vecToMask16(v: Vec16) u16 {
    return boolMask16(v != @as(Vec16, @splat(0)));
}

/// Cumulative XOR over 64 bits (prefix_xor).
/// Note: on ARM64, simdjson uses 6-step GPR XOR shifts because GPR units are otherwise idle
/// and PMULL requires GPR<->FP moves. On x86_64 with PCLMULQDQ, pclmulqdq is faster.
pub inline fn prefixXor(bitmask: u64, comptime use_hw_clmul: bool) u64 {
    if (comptime builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .x86_64 and use_hw_clmul and builtin.cpu.has(.x86, .pclmul)) {
        const ones: @Vector(2, u64) = .{ 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF };
        const q: @Vector(2, u64) = .{ bitmask, 0 };

        const prod = asm (
            \\pclmulqdq $0, %[ones], %[q]
            : [q] "=x" (-> @Vector(2, u64)),
            : [ones] "x" (ones),
              [_] "0" (q),
        );

        return prod[0];
    } else if (comptime builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .aarch64 and use_hw_clmul and builtin.cpu.has(.aarch64, .aes)) {
        const ones: @Vector(1, u64) = .{0xFFFFFFFFFFFFFFFF};
        const q: @Vector(1, u64) = .{bitmask};

        const prod = asm (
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

/// ARM64 `rbit` + `@clz` helper or standard `@ctz`.
pub inline fn reverseBits64(x: u64) u64 {
    if (comptime builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .aarch64) {
        return asm (
            \\rbit %[ret], %[x]
            : [ret] "=r" (-> u64),
            : [x] "r" (x),
        );
    }

    return @bitReverse(x);
}

/// Runtime CPU dispatch selection for x86_64 binaries built with baseline features.
pub fn detectRuntimeBackend() Backend {
    if (builtin.cpu.arch == .aarch64) return .arm64_neon;

    if (builtin.cpu.arch == .x86_64) {
        if (std.Target.x86.featureSetHas(builtin.cpu.features, .avx512f) and
            std.Target.x86.featureSetHas(builtin.cpu.features, .avx512bw) and
            std.Target.x86.featureSetHas(builtin.cpu.features, .pclmul))
        {
            return .x86_avx512;
        }

        if (std.Target.x86.featureSetHas(builtin.cpu.features, .avx2) and
            std.Target.x86.featureSetHas(builtin.cpu.features, .pclmul))
        {
            return .x86_avx2;
        }

        if (std.Target.x86.featureSetHas(builtin.cpu.features, .sse4_2)) {
            return .x86_sse42;
        }
    }

    return .scalar;
}

/// Classify 64 bytes into `whitespace` (' ', '\t', '\n', '\r') and `op` ('{','}','[',']',':',',').
pub inline fn classifyBlock64(b: Block64) struct { whitespace: u64, op: u64 } {
    if (comptime builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .aarch64) {
        // Exact simdjson/src/arm64.cpp implementation using tbl + tbx
        const op_table: Vec16 = .{ 0xff, 0, ',', ':', 0, '[', ']', '{', '}', 0, 0, 0, 0, 0, 0, 0 };
        const ws_table: Vec16 = .{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, 0, 0, 0xff, 0, 0 };
        const three: Vec16 = @splat(3);
        const shift4: Vec16 = @splat(4);
        const space: Vec16 = @splat(' ');
        const m_op0: Vec16 = @select(u8, tbl16(op_table, (b.c0 +% three) >> shift4) == b.c0, @as(Vec16, @splat(0xff)), @as(Vec16, @splat(0)));
        const m_op1: Vec16 = @select(u8, tbl16(op_table, (b.c1 +% three) >> shift4) == b.c1, @as(Vec16, @splat(0xff)), @as(Vec16, @splat(0)));
        const m_op2: Vec16 = @select(u8, tbl16(op_table, (b.c2 +% three) >> shift4) == b.c2, @as(Vec16, @splat(0xff)), @as(Vec16, @splat(0)));
        const m_op3: Vec16 = @select(u8, tbl16(op_table, (b.c3 +% three) >> shift4) == b.c3, @as(Vec16, @splat(0xff)), @as(Vec16, @splat(0)));
        const sp0: Vec16 = @select(u8, b.c0 == space, @as(Vec16, @splat(0xff)), @as(Vec16, @splat(0)));
        const sp1: Vec16 = @select(u8, b.c1 == space, @as(Vec16, @splat(0xff)), @as(Vec16, @splat(0)));
        const sp2: Vec16 = @select(u8, b.c2 == space, @as(Vec16, @splat(0xff)), @as(Vec16, @splat(0)));
        const sp3: Vec16 = @select(u8, b.c3 == space, @as(Vec16, @splat(0xff)), @as(Vec16, @splat(0)));
        const m_ws0 = tbx16(sp0, ws_table, b.c0);
        const m_ws1 = tbx16(sp1, ws_table, b.c1);
        const m_ws2 = tbx16(sp2, ws_table, b.c2);
        const m_ws3 = tbx16(sp3, ws_table, b.c3);

        return .{
            .whitespace = movemaskBulk(m_ws0, m_ws1, m_ws2, m_ws3),
            .op = movemaskBulk(m_op0, m_op1, m_op2, m_op3),
        };
    } else {
        // Generic portable nibble-table classification (works with pshufb on x86_64 and any vector target)
        const ln_table: Vec16 = .{ 16, 0, 0, 0, 0, 0, 0, 0, 0, 8, 12, 1, 2, 9, 0, 0 };
        const hn_table: Vec16 = .{ 8, 0, 18, 4, 0, 1, 0, 1, 0, 0, 0, 3, 2, 1, 0, 0 };
        const zero: Vec16 = @splat(0);
        const mask0f: Vec16 = @splat(0x0f);
        const shift4: Vec16 = @splat(4);
        const ws_bits: Vec16 = @splat(0b11000);
        const op_bits: Vec16 = @splat(0b00111);
        var ws: u64 = 0;
        var op: u64 = 0;

        inline for (.{ b.c0, b.c1, b.c2, b.c3 }, 0..) |v, idx| {
            const desired = tbl16(ln_table, v & mask0f) & tbl16(hn_table, v >> shift4);
            const w_mask: u64 = boolMask16((desired & ws_bits) != zero);
            const o_mask: u64 = boolMask16((desired & op_bits) != zero);
            ws |= w_mask << @intCast(idx * 16);
            op |= o_mask << @intCast(idx * 16);
        }

        return .{ .whitespace = ws, .op = op };
    }
}

pub inline fn eqMask64(b: Block64, needle: u8) u64 {
    const splat_v: Vec16 = @splat(needle);

    if (comptime builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .aarch64) {
        const ff: Vec16 = @splat(0xff);
        const zz: Vec16 = @splat(0);

        return movemaskBulk(
            @select(u8, b.c0 == splat_v, ff, zz),
            @select(u8, b.c1 == splat_v, ff, zz),
            @select(u8, b.c2 == splat_v, ff, zz),
            @select(u8, b.c3 == splat_v, ff, zz),
        );
    } else {
        return @as(u64, boolMask16(b.c0 == splat_v)) |
            (@as(u64, boolMask16(b.c1 == splat_v)) << 16) |
            (@as(u64, boolMask16(b.c2 == splat_v)) << 32) |
            (@as(u64, boolMask16(b.c3 == splat_v)) << 48);
    }
}

pub inline fn lteqMask64(b: Block64, bound: u8) u64 {
    const splat_v: Vec16 = @splat(bound);

    if (comptime builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .aarch64) {
        const ff: Vec16 = @splat(0xff);
        const zz: Vec16 = @splat(0);

        return movemaskBulk(
            @select(u8, b.c0 <= splat_v, ff, zz),
            @select(u8, b.c1 <= splat_v, ff, zz),
            @select(u8, b.c2 <= splat_v, ff, zz),
            @select(u8, b.c3 <= splat_v, ff, zz),
        );
    } else {
        return @as(u64, boolMask16(b.c0 <= splat_v)) |
            (@as(u64, boolMask16(b.c1 <= splat_v)) << 16) |
            (@as(u64, boolMask16(b.c2 <= splat_v)) << 32) |
            (@as(u64, boolMask16(b.c3 <= splat_v)) << 48);
    }
}
