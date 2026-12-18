const std = @import("std");
const builtin = @import("builtin");

pub fn Vec(comptime n: usize, comptime T: type) type {
    return if (builtin.zig_backend == .stage2_llvm) @Vector(n, T) else [n]T;
}

const Vec16 = Vec(16, u8);
const llvm = builtin.zig_backend == .stage2_llvm;
const neon = llvm and builtin.cpu.arch == .aarch64 and builtin.cpu.has(.aarch64, .neon);
const x86 = llvm and builtin.cpu.arch == .x86_64 and builtin.cpu.has(.x86, .sse2);

inline fn load(comptime n: usize, comptime padded: bool, source: []const u8, offset: u64) Vec(n, u8) {
    const off: usize = @intCast(offset);

    if (off <= source.len and source.len - off >= n) return source[off..][0..n].*;

    var bytes: [n]u8 = @splat(0);

    if (padded and off < source.len) {
        const tail = source[off..];

        @memcpy(bytes[0..tail.len], tail);
    }

    return bytes;
}

pub inline fn loadVec16(source: []const u8, offset: u64) Vec16 {
    return load(16, false, source, offset);
}

pub inline fn loadVec16Padded(source: []const u8, offset: u64) Vec16 {
    return load(16, true, source, offset);
}

pub inline fn loadVec32(source: []const u8, offset: u64) Vec(32, u8) {
    return load(32, false, source, offset);
}

pub inline fn loadVec32Padded(source: []const u8, offset: u64) Vec(32, u8) {
    return load(32, true, source, offset);
}

pub inline fn loadVec64(source: []const u8, offset: u64) Vec(64, u8) {
    return load(64, false, source, offset);
}

pub inline fn loadVec64Padded(source: []const u8, offset: u64) Vec(64, u8) {
    return load(64, true, source, offset);
}

pub inline fn tableLookup16(table: Vec16, idx: Vec16) Vec16 {
    if (neon) {
        return asm (
            \\tbl %[ret].16b, { %[tbl].16b }, %[idx].16b
            : [ret] "=w" (-> Vec16),
            : [tbl] "w" (table),
              [idx] "w" (idx),
        );
    }

    if (comptime x86 and builtin.cpu.has(.x86, .ssse3)) {
        // PSHUFB ignores bits 4..6. Set bit 7 for every out-of-range index.
        const control = @select(u8, idx < @as(Vec16, @splat(16)), idx, @as(Vec16, @splat(128)));

        return asm (
            \\pshufb %[idx], %[tbl]
            : [tbl] "=x" (-> Vec16),
            : [idx] "x" (control),
              [_] "0" (table),
        );
    }

    return tableLookup16Or(@splat(0), table, idx);
}

pub inline fn tableLookup16Or(base: Vec16, table: Vec16, idx: Vec16) Vec16 {
    if (neon) {
        return asm (
            \\tbx %[ret].16b, { %[tbl].16b }, %[idx].16b
            : [ret] "=w" (-> Vec16),
            : [_] "0" (base),
              [tbl] "w" (table),
              [idx] "w" (idx),
        );
    }

    const t: [16]u8 = table;
    const ix: [16]u8 = idx;
    var out: [16]u8 = base;

    for (0..16) |k| {
        if (ix[k] < 16) out[k] = t[ix[k]];
    }

    return out;
}

pub inline fn pairAdd16(a: Vec16, b: Vec16) Vec16 {
    if (neon) {
        return asm (
            \\addp %[ret].16b, %[a].16b, %[b].16b
            : [ret] "=w" (-> Vec16),
            : [a] "w" (a),
              [b] "w" (b),
        );
    }

    var out: [16]u8 = undefined;

    inline for (0..8) |k| {
        out[k] = a[2 * k] +% a[2 * k + 1];
        out[8 + k] = b[2 * k] +% b[2 * k + 1];
    }

    return out;
}

pub inline fn shufflePrev16(cur: Vec16, prev: Vec16, count: u8) Vec16 {
    if (count == 0) return cur;
    if (count >= 16) return prev;

    if (llvm) {
        switch (count) {
            inline 1...15 => |n| {
                const mask = comptime blk: {
                    var indices: [16]i32 = undefined;

                    for (0..16) |i| {
                        const pos = 16 - n + i;
                        indices[i] = if (pos < 16) @intCast(pos) else ~@as(i32, @intCast(pos - 16));
                    }

                    break :blk indices;
                };

                return @shuffle(u8, prev, cur, mask);
            },
            else => unreachable,
        }
    }

    var out: [16]u8 = undefined;

    for (0..16) |i| {
        out[i] = if (i < count) prev[16 - count + i] else cur[i - count];
    }

    return out;
}

inline fn weightedBits(p: Vec(16, bool)) Vec16 {
    const weights: Vec16 = .{ 1, 2, 4, 8, 16, 32, 64, 128, 1, 2, 4, 8, 16, 32, 64, 128 };

    return @select(u8, p, weights, @as(Vec16, @splat(0)));
}

inline fn highBits(v: Vec16) Vec16 {
    return weightedBits(v >= @as(Vec16, @splat(128)));
}

pub inline fn movemask16(v: Vec16) u16 {
    if (x86) {
        const mask = asm (
            \\pmovmskb %[v], %[ret]
            : [ret] "=r" (-> u32),
            : [v] "x" (v),
        );

        return @truncate(mask);
    }

    if (neon) {
        const bits = highBits(v);
        const pairs = pairAdd16(bits, bits);
        const fours = pairAdd16(pairs, pairs);
        const words: Vec(8, u16) = @bitCast(pairAdd16(fours, fours));

        return words[0];
    }

    var mask: u16 = 0;

    for (0..16) |k| {
        if (v[k] & 0x80 != 0) mask |= @as(u16, 1) << @intCast(k);
    }

    return mask;
}

pub inline fn boolMask16(v: Vec(16, bool)) u16 {
    if (llvm) {
        const bits: u16 = @bitCast(v);

        return if (builtin.cpu.arch.endian() == .little) bits else @bitReverse(bits);
    }

    var mask: u16 = 0;

    for (0..16) |k| {
        if (v[k]) mask |= @as(u16, 1) << @intCast(k);
    }

    return mask;
}

inline fn reduceMask64(p0: Vec16, p1: Vec16, p2: Vec16, p3: Vec16) u64 {
    const lo = pairAdd16(p0, p1);
    const hi = pairAdd16(p2, p3);
    const fours = pairAdd16(lo, hi);
    const words: Vec(2, u64) = @bitCast(pairAdd16(fours, fours));

    return words[0];
}

pub inline fn boolMaskBulk64(p0: Vec(16, bool), p1: Vec(16, bool), p2: Vec(16, bool), p3: Vec(16, bool)) u64 {
    if (neon) {
        return reduceMask64(weightedBits(p0), weightedBits(p1), weightedBits(p2), weightedBits(p3));
    }

    return @as(u64, boolMask16(p0)) |
        (@as(u64, boolMask16(p1)) << 16) |
        (@as(u64, boolMask16(p2)) << 32) |
        (@as(u64, boolMask16(p3)) << 48);
}

pub inline fn movemaskBulk64(p0: Vec16, p1: Vec16, p2: Vec16, p3: Vec16) u64 {
    if (neon) {
        return reduceMask64(highBits(p0), highBits(p1), highBits(p2), highBits(p3));
    }

    return @as(u64, movemask16(p0)) |
        (@as(u64, movemask16(p1)) << 16) |
        (@as(u64, movemask16(p2)) << 32) |
        (@as(u64, movemask16(p3)) << 48);
}

pub inline fn prefixXor64(mask: u64) u64 {
    if (comptime x86 and builtin.cpu.has(.x86, .pclmul)) {
        const ones: Vec(2, u64) = @splat(std.math.maxInt(u64));
        const input: Vec(2, u64) = .{ mask, 0 };

        const prod = asm (
            \\pclmulqdq $0, %[ones], %[q]
            : [q] "=x" (-> Vec(2, u64)),
            : [ones] "x" (ones),
              [_] "0" (input),
        );

        return prod[0];
    }

    var m = mask;
    m ^= m << 1;
    m ^= m << 2;
    m ^= m << 4;
    m ^= m << 8;
    m ^= m << 16;
    m ^= m << 32;

    return m;
}

pub inline fn bytePopCount64(mask: u64) u64 {
    if (comptime neon) {
        const v: Vec(8, u8) = @bitCast(mask);

        const c = asm (
            \\cnt %[ret].8b, %[v].8b
            : [ret] "=w" (-> Vec(8, u8)),
            : [v] "w" (v),
        );

        return @bitCast(c);
    }

    var x = mask;

    x = x - ((x >> 1) & 0x5555555555555555);
    x = (x & 0x3333333333333333) + ((x >> 2) & 0x3333333333333333);

    return (x + (x >> 4)) & 0x0F0F0F0F0F0F0F0F;
}

pub inline fn low8(v: Vec16) Vec(8, u8) {
    if (comptime llvm) {
        const halves: [2]Vec(8, u8) = @bitCast(v);

        return halves[0];
    }

    return v[0..8].*;
}
