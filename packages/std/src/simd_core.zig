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

    if (source.len >= n and off <= source.len - n) {
        @branchHint(.likely);

        if (comptime llvm) return @as(*align(1) const Vec(n, u8), @ptrCast(source.ptr + off)).*;

        return source[off..][0..n].*;
    }

    var bytes: [n]u8 = @splat(0);

    if (padded and off < source.len) {
        const tail = source[off..];

        @memcpy(bytes[0..tail.len], tail);
    }

    return bytes;
}

pub inline fn loadU32Le(source: []const u8, offset: u64) u32 {
    if (source.len < 4 or offset > source.len - 4) return 0;

    return std.mem.readInt(u32, source[@intCast(offset)..][0..4], .little);
}

pub inline fn loadU64Le(source: []const u8, offset: u64) u64 {
    if (source.len < 8 or offset > source.len - 8) return 0;

    return std.mem.readInt(u64, source[@intCast(offset)..][0..8], .little);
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

const shuffle_prev16_masks: [16][16]i32 = blk: {
    @setEvalBranchQuota(4000);

    var table: [16][16]i32 = undefined;

    for (0..16) |n| {
        for (0..16) |i| {
            const pos = 16 - n + i;

            table[n][i] = if (pos < 16) @intCast(pos) else ~@as(i32, @intCast(pos - 16));
        }
    }

    break :blk table;
};

pub inline fn shufflePrev16(cur: Vec16, prev: Vec16, count: u8) Vec16 {
    @setEvalBranchQuota(100_000);

    if (count == 0) return cur;
    if (count >= 16) return prev;

    if (llvm) {
        switch (count) {
            inline 1...15 => |n| return @shuffle(u8, prev, cur, shuffle_prev16_masks[n]),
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
    return boolMask(u16, v);
}

pub inline fn boolMask32(v: Vec(32, bool)) u32 {
    return boolMask(u32, v);
}

inline fn boolMask(comptime T: type, v: Vec(@bitSizeOf(T), bool)) T {
    if (llvm) {
        const bits: T = @bitCast(v);

        return if (builtin.cpu.arch.endian() == .little) bits else @bitReverse(bits);
    }

    var mask: T = 0;

    for (0..@bitSizeOf(T)) |k| {
        if (v[k]) mask |= @as(T, 1) << @intCast(k);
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
    if (comptime llvm and builtin.cpu.arch == .aarch64 and builtin.cpu.has(.aarch64, .aes)) {
        const prod = clmulLoLo(.{ mask, 0 }, .{ std.math.maxInt(u64), 0 });

        return prod[0];
    }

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

pub const Lanes3 = struct { a: Vec16, b: Vec16, c: Vec16 };
pub const Lanes3Low8 = struct { a: Vec(8, u8), b: Vec(8, u8), c: Vec(8, u8) };
pub const Lanes4 = struct { a: Vec16, b: Vec16, c: Vec16, d: Vec16 };
pub const Bytes24 = struct { lo: Vec16, hi: Vec(8, u8) };

pub inline fn loadVec8U16(source: []const u16, offset: u64) Vec(8, u16) {
    if (source.len >= 8 and offset <= source.len - 8) {
        @branchHint(.likely);

        const off: usize = @intCast(offset);

        if (comptime llvm) return @as(*align(1) const Vec(8, u16), @ptrCast(source.ptr + off)).*;

        return source[off..][0..8].*;
    }

    return @splat(0);
}

pub inline fn loadVec4U32(source: []const u32, offset: u64) Vec(4, u32) {
    if (source.len >= 4 and offset <= source.len - 4) {
        @branchHint(.likely);

        const off: usize = @intCast(offset);

        if (comptime llvm) return @as(*align(1) const Vec(4, u32), @ptrCast(source.ptr + off)).*;

        return source[off..][0..4].*;
    }

    return @splat(0);
}

pub inline fn loadVec2U64(source: []const u64, offset: u64) Vec(2, u64) {
    if (source.len >= 2 and offset <= source.len - 2) {
        @branchHint(.likely);

        const off: usize = @intCast(offset);

        if (comptime llvm) return @as(*align(1) const Vec(2, u64), @ptrCast(source.ptr + off)).*;

        return source[off..][0..2].*;
    }

    return @splat(0);
}

pub inline fn loadVec4U64(source: []const u64, offset: u64) Vec(4, u64) {
    if (source.len >= 4 and offset <= source.len - 4) {
        @branchHint(.likely);

        const off: usize = @intCast(offset);

        if (comptime llvm) return @as(*align(1) const Vec(4, u64), @ptrCast(source.ptr + off)).*;

        return source[off..][0..4].*;
    }

    return @splat(0);
}

pub inline fn popCountU64x4(v: Vec(4, u64)) Vec(16, u8) {
    if (comptime llvm) {
        const bytes: [2]Vec(16, u8) = @bitCast(v);

        return @as(Vec(16, u8), @popCount(bytes[0])) +% @as(Vec(16, u8), @popCount(bytes[1]));
    }

    const lanes: [4]u64 = v;
    var out: [16]u8 = @splat(0);

    inline for (0..16) |i| {
        const w0 = lanes[i / 8];
        const w1 = lanes[2 + i / 8];
        const shift: u6 = @intCast((i % 8) * 8);
        const b0: u8 = @truncate(w0 >> shift);
        const b1: u8 = @truncate(w1 >> shift);
        out[i] = @popCount(b0) +% @popCount(b1);
    }

    return out;
}

pub inline fn signedLteq16(v: Vec16, limit: u8) Vec(16, bool) {
    const bound: i8 = @bitCast(limit);

    if (comptime llvm) {
        const signed: @Vector(16, i8) = @bitCast(v);

        return signed <= @as(@Vector(16, i8), @splat(bound));
    }

    var result: [16]bool = undefined;

    for (v, 0..) |byte, i| result[i] = @as(i8, @bitCast(byte)) <= bound;

    return result;
}

pub inline fn widenU8ToU16Vec16(v: Vec16) Vec(16, u16) {
    if (comptime llvm) return @intCast(v);

    var result: [16]u16 = undefined;

    for (v, 0..) |byte, i| result[i] = byte;

    return result;
}

pub inline fn widenU8ToU16Vec8(v: Vec(8, u8)) Vec(8, u16) {
    if (comptime llvm) return @intCast(v);

    var result: [8]u16 = undefined;

    for (v, 0..) |byte, i| result[i] = byte;

    return result;
}

pub inline fn widenU8ToU32Vec16(v: Vec16) Vec(16, u32) {
    if (comptime llvm) return @intCast(v);

    var result: [16]u32 = undefined;

    for (v, 0..) |byte, i| result[i] = byte;

    return result;
}

pub inline fn truncateU16ToU8Vec8(v: Vec(8, u16)) Vec(8, u8) {
    if (comptime llvm) return @truncate(v);

    var result: [8]u8 = undefined;

    for (v, 0..) |word, i| result[i] = @truncate(word);

    return result;
}

pub inline fn truncateU32ToU8Vec4(v: Vec(4, u32)) Vec(4, u8) {
    if (comptime llvm) return @truncate(v);

    var result: [4]u8 = undefined;

    for (v, 0..) |word, i| result[i] = @truncate(word);

    return result;
}

inline fn permute(a: Vec16, b: Vec16, comptime mask: [16]i32) Vec16 {
    if (comptime llvm) return @shuffle(u8, a, b, mask);

    var result: [16]u8 = undefined;

    inline for (mask, 0..) |k, i| result[i] = if (k < 0) b[@intCast(~k)] else a[@intCast(k)];

    return result;
}

pub inline fn zipLo16(a: Vec16, b: Vec16) Vec16 {
    return permute(a, b, .{ 0, -1, 1, -2, 2, -3, 3, -4, 4, -5, 5, -6, 6, -7, 7, -8 });
}

pub inline fn zipHi16(a: Vec16, b: Vec16) Vec16 {
    return permute(a, b, .{ 8, -9, 9, -10, 10, -11, 11, -12, 12, -13, 13, -14, 14, -15, 15, -16 });
}

pub inline fn unzipEven16(a: Vec16, b: Vec16) Vec16 {
    return permute(a, b, .{ 0, 2, 4, 6, 8, 10, 12, 14, -1, -3, -5, -7, -9, -11, -13, -15 });
}

pub inline fn unzipOdd16(a: Vec16, b: Vec16) Vec16 {
    return permute(a, b, .{ 1, 3, 5, 7, 9, 11, 13, 15, -2, -4, -6, -8, -10, -12, -14, -16 });
}

pub inline fn tableLookup64Raw(t0: Vec16, t1: Vec16, t2: Vec16, t3: Vec16, idx: Vec16) Vec16 {
    if (comptime neon) {
        return asm ("tbl %[ret].16b, { v16.16b, v17.16b, v18.16b, v19.16b }, %[idx].16b"
            : [ret] "=w" (-> Vec16),
            : [t0] "{v16}" (t0),
              [t1] "{v17}" (t1),
              [t2] "{v18}" (t2),
              [t3] "{v19}" (t3),
              [idx] "w" (idx),
        );
    }

    if (comptime llvm) {
        const r0 = tableLookup16(t0, idx);
        const r1 = tableLookup16(t1, idx -% @as(Vec16, @splat(16)));
        const r2 = tableLookup16(t2, idx -% @as(Vec16, @splat(32)));
        const r3 = tableLookup16(t3, idx -% @as(Vec16, @splat(48)));

        return (r0 | r1) | (r2 | r3);
    }

    const table = t0 ++ t1 ++ t2 ++ t3;
    var result: Vec16 = undefined;

    for (idx, 0..) |k, i| result[i] = if (k < 64) table[k] else 0;

    return result;
}

pub inline fn tableLookup128Raw(
    lo0: Vec16,
    lo1: Vec16,
    lo2: Vec16,
    lo3: Vec16,
    hi0: Vec16,
    hi1: Vec16,
    hi2: Vec16,
    hi3: Vec16,
    idx: Vec16,
) Vec16 {
    if (comptime neon) {
        const lo = asm ("tbl %[ret].16b, { v20.16b, v21.16b, v22.16b, v23.16b }, %[idx].16b"
            : [ret] "=w" (-> Vec16),
            : [t0] "{v20}" (lo0),
              [t1] "{v21}" (lo1),
              [t2] "{v22}" (lo2),
              [t3] "{v23}" (lo3),
              [idx] "w" (idx),
        );

        const hi = asm ("tbl %[ret].16b, { v24.16b, v25.16b, v26.16b, v27.16b }, %[idx].16b"
            : [ret] "=w" (-> Vec16),
            : [t0] "{v24}" (hi0),
              [t1] "{v25}" (hi1),
              [t2] "{v26}" (hi2),
              [t3] "{v27}" (hi3),
              [idx] "w" (idx -% @as(Vec16, @splat(64))),
        );

        return lo | hi;
    }

    if (comptime llvm) {
        return tableLookup64Raw(lo0, lo1, lo2, lo3, idx) |
            tableLookup64Raw(hi0, hi1, hi2, hi3, idx -% @as(Vec16, @splat(64)));
    }

    const table = lo0 ++ lo1 ++ lo2 ++ lo3 ++ hi0 ++ hi1 ++ hi2 ++ hi3;

    var result: Vec16 = undefined;

    for (idx, 0..) |k, i| result[i] = if (k < 128) table[k] else 0;

    return result;
}

pub inline fn tableLookup64(t0: Vec16, t1: Vec16, t2: Vec16, t3: Vec16, idx: Vec16) Vec16 {
    return tableLookup64Raw(t0, t1, t2, t3, idx);
}

pub inline fn tableLookup128(
    lo0: Vec16,
    lo1: Vec16,
    lo2: Vec16,
    lo3: Vec16,
    hi0: Vec16,
    hi1: Vec16,
    hi2: Vec16,
    hi3: Vec16,
    idx: Vec16,
) Vec16 {
    return tableLookup128Raw(lo0, lo1, lo2, lo3, hi0, hi1, hi2, hi3, idx);
}

// A two-input shuffle addresses its second vector with complemented indices.
// Split the absolute 0..47 positions into two successive shuffles.
inline fn permute3(a: Vec16, b: Vec16, c: Vec16, comptime mask: [16]u8) Vec16 {
    comptime var ab: [16]i32 = undefined;
    comptime var abc: [16]i32 = undefined;

    inline for (mask, 0..) |k, i| {
        const pos: i32 = k;

        ab[i] = if (pos < 16) pos else if (pos < 32) ~(pos - 16) else 0;
        abc[i] = if (pos < 32) i else ~(pos - 32);
    }

    return permute(permute(a, b, ab), c, abc);
}

fn everyThird(comptime lane: usize) [16]u8 {
    var mask: [16]u8 = undefined;

    for (0..16) |i| mask[i] = @intCast(3 * i + lane);

    return mask;
}

pub inline fn loadDeinterleave3Raw(ptr: [*]const u8) Lanes3 {
    if (comptime neon) {
        var a: Vec16 = undefined;
        var b: Vec16 = undefined;
        var c: Vec16 = undefined;

        asm ("ld3 { v0.16b, v1.16b, v2.16b }, [%[ptr]]"
            : [a] "={v0}" (a),
              [b] "={v1}" (b),
              [c] "={v2}" (c),
            : [ptr] "r" (ptr),
            : .{ .memory = true });

        return .{ .a = a, .b = b, .c = c };
    }

    const x: Vec16 = ptr[0..16].*;
    const y: Vec16 = ptr[16..32].*;
    const z: Vec16 = ptr[32..48].*;

    return .{
        .a = permute3(x, y, z, everyThird(0)),
        .b = permute3(x, y, z, everyThird(1)),
        .c = permute3(x, y, z, everyThird(2)),
    };
}

pub inline fn loadDeinterleave3Low8Raw(ptr: [*]const u8) Lanes3Low8 {
    if (comptime neon) {
        var a: Vec16 = undefined;
        var b: Vec16 = undefined;
        var c: Vec16 = undefined;

        asm ("ld3 { v0.8b, v1.8b, v2.8b }, [%[ptr]]"
            : [a] "={v0}" (a),
              [b] "={v1}" (b),
              [c] "={v2}" (c),
            : [ptr] "r" (ptr),
            : .{ .memory = true });

        return .{ .a = low8(a), .b = low8(b), .c = low8(c) };
    }

    var a: [8]u8 = undefined;
    var b: [8]u8 = undefined;
    var c: [8]u8 = undefined;

    inline for (0..8) |i| {
        a[i] = ptr[i * 3];
        b[i] = ptr[i * 3 + 1];
        c[i] = ptr[i * 3 + 2];
    }

    return .{ .a = a, .b = b, .c = c };
}

pub inline fn loadDeinterleave4Raw(ptr: [*]const u8) Lanes4 {
    if (comptime neon) {
        var a: Vec16 = undefined;
        var b: Vec16 = undefined;
        var c: Vec16 = undefined;
        var d: Vec16 = undefined;

        asm ("ld4 { v0.16b, v1.16b, v2.16b, v3.16b }, [%[ptr]]"
            : [a] "={v0}" (a),
              [b] "={v1}" (b),
              [c] "={v2}" (c),
              [d] "={v3}" (d),
            : [ptr] "r" (ptr),
            : .{ .memory = true });

        return .{ .a = a, .b = b, .c = c, .d = d };
    }

    const ac0 = unzipEven16(ptr[0..16].*, ptr[16..32].*);
    const ac1 = unzipEven16(ptr[32..48].*, ptr[48..64].*);
    const bd0 = unzipOdd16(ptr[0..16].*, ptr[16..32].*);
    const bd1 = unzipOdd16(ptr[32..48].*, ptr[48..64].*);

    return .{
        .a = unzipEven16(ac0, ac1),
        .b = unzipEven16(bd0, bd1),
        .c = unzipOdd16(ac0, ac1),
        .d = unzipOdd16(bd0, bd1),
    };
}

fn tripleMask(comptime start: usize) [16]u8 {
    var mask: [16]u8 = undefined;

    for (0..16) |i| {
        const pos = start + i;

        mask[i] = @intCast((pos % 3) * 16 + pos / 3);
    }

    return mask;
}

pub inline fn interleave3Raw(a: Vec16, b: Vec16, c: Vec16) Lanes3 {
    if (comptime neon) {
        const m0: Vec16 = comptime tripleMask(0);
        const m1: Vec16 = comptime tripleMask(16);
        const m2: Vec16 = comptime tripleMask(32);
        var r0: Vec16 = undefined;
        var r1: Vec16 = undefined;
        var r2: Vec16 = undefined;

        asm (
            \\tbl %[r0].16b, { v4.16b, v5.16b, v6.16b }, %[m0].16b
            \\tbl %[r1].16b, { v4.16b, v5.16b, v6.16b }, %[m1].16b
            \\tbl %[r2].16b, { v4.16b, v5.16b, v6.16b }, %[m2].16b
            : [r0] "=&w" (r0),
              [r1] "=&w" (r1),
              [r2] "=&w" (r2),
            : [a] "{v4}" (a),
              [b] "{v5}" (b),
              [c] "{v6}" (c),
              [m0] "w" (m0),
              [m1] "w" (m1),
              [m2] "w" (m2),
        );

        return .{ .a = r0, .b = r1, .c = r2 };
    }

    return .{
        .a = permute3(a, b, c, tripleMask(0)),
        .b = permute3(a, b, c, tripleMask(16)),
        .c = permute3(a, b, c, tripleMask(32)),
    };
}

pub inline fn interleave4Raw(a: Vec16, b: Vec16, c: Vec16, d: Vec16) Lanes4 {
    if (comptime llvm) {
        const ab0: Vec(8, u16) = @bitCast(zipLo16(a, b));
        const ab1: Vec(8, u16) = @bitCast(zipHi16(a, b));
        const cd0: Vec(8, u16) = @bitCast(zipLo16(c, d));
        const cd1: Vec(8, u16) = @bitCast(zipHi16(c, d));
        const lo_mask = [8]i32{ 0, -1, 1, -2, 2, -3, 3, -4 };
        const hi_mask = [8]i32{ 4, -5, 5, -6, 6, -7, 7, -8 };

        return .{
            .a = @bitCast(@shuffle(u16, ab0, cd0, lo_mask)),
            .b = @bitCast(@shuffle(u16, ab0, cd0, hi_mask)),
            .c = @bitCast(@shuffle(u16, ab1, cd1, lo_mask)),
            .d = @bitCast(@shuffle(u16, ab1, cd1, hi_mask)),
        };
    }

    const ac0 = zipLo16(a, c);
    const ac1 = zipHi16(a, c);
    const bd0 = zipLo16(b, d);
    const bd1 = zipHi16(b, d);

    return .{
        .a = zipLo16(ac0, bd0),
        .b = zipHi16(ac0, bd0),
        .c = zipLo16(ac1, bd1),
        .d = zipHi16(ac1, bd1),
    };
}

pub inline fn interleave3Low8Raw(a: Vec(8, u8), b: Vec(8, u8), c: Vec(8, u8)) Bytes24 {
    if (comptime llvm) {
        const ab = @shuffle(u8, a, b, [16]i32{ 0, -1, 1, -2, 2, -3, 3, -4, 4, -5, 5, -6, 6, -7, 7, -8 });
        const padded: Vec16 = @as([8]u8, c) ++ @as([8]u8, @splat(0));

        return .{
            .lo = @shuffle(u8, ab, padded, [16]i32{ 0, 1, -1, 2, 3, -2, 4, 5, -3, 6, 7, -4, 8, 9, -5, 10 }),
            .hi = @shuffle(u8, ab, padded, [8]i32{ 11, -6, 12, 13, -7, 14, 15, -8 }),
        };
    }

    var bytes: [24]u8 = undefined;

    for (0..8) |i| bytes[3 * i ..][0..3].* = .{ a[i], b[i], c[i] };

    return .{ .lo = bytes[0..16].*, .hi = bytes[16..24].* };
}

pub inline fn u64x4ToBytesLe(v: Vec(4, u64)) Vec(32, u8) {
    if (comptime llvm and builtin.cpu.arch.endian() == .little) return @bitCast(v);

    const lanes: [4]u64 = v;
    var out: [32]u8 = undefined;

    inline for (0..4) |i| {
        std.mem.writeInt(u64, out[i * 8 ..][0..8], lanes[i], .little);
    }

    return out;
}

pub inline fn widenU16ToU32Vec16(v: Vec(16, u16)) Vec(16, u32) {
    if (comptime llvm) return @intCast(v);

    var result: [16]u32 = undefined;

    for (v, 0..) |word, i| result[i] = word;

    return result;
}

pub inline fn u32ToBytesLe(v: u32) Vec(4, u8) {
    if (comptime llvm and builtin.cpu.arch.endian() == .little) return @bitCast(v);

    var out: [4]u8 = undefined;

    std.mem.writeInt(u32, &out, v, .little);

    return out;
}

pub inline fn u64ToBytesLe(v: u64) Vec(8, u8) {
    if (comptime llvm and builtin.cpu.arch.endian() == .little) return @bitCast(v);

    var out: [8]u8 = undefined;

    std.mem.writeInt(u64, &out, v, .little);

    return out;
}

pub inline fn loadVec8(source: []const u8, offset: u64) Vec(8, u8) {
    return load(8, false, source, offset);
}

pub inline fn loadVec2U64FromBytes(source: []const u8, offset: u64) Vec(2, u64) {
    if (source.len >= 16 and offset <= source.len - 16) {
        @branchHint(.likely);

        const off: usize = @intCast(offset);

        if (comptime llvm and builtin.cpu.arch.endian() == .little) {
            return @as(*align(1) const Vec(2, u64), @ptrCast(source.ptr + off)).*;
        }

        return .{
            std.mem.readInt(u64, source[off..][0..8], .little),
            std.mem.readInt(u64, source[off + 8 ..][0..8], .little),
        };
    }

    return @splat(0);
}

pub inline fn hasHardwareClmul() bool {
    return comptime llvm and
        ((builtin.cpu.arch == .aarch64 and builtin.cpu.has(.aarch64, .aes)) or
            (builtin.cpu.arch == .x86_64 and builtin.cpu.has(.x86, .pclmul)));
}

pub inline fn hasHardwareCrc32() bool {
    return comptime llvm and builtin.cpu.arch == .aarch64 and builtin.cpu.has(.aarch64, .crc);
}

pub inline fn hasHardwareSha256() bool {
    return comptime llvm and
        ((builtin.cpu.arch == .aarch64 and builtin.cpu.has(.aarch64, .sha2)) or
            (builtin.cpu.arch == .x86_64 and builtin.cpu.hasAll(.x86, &.{ .sha, .avx2 })));
}

inline fn gf2Mul64(x: u64, y: u64) Vec(2, u64) {
    var lo: u64 = 0;
    var hi: u64 = 0;

    for (0..64) |i| {
        if (((x >> @intCast(i)) & 1) != 0) {
            if (i == 0) {
                lo ^= y;
            } else {
                lo ^= y << @intCast(i);
                hi ^= y >> @intCast(64 - i);
            }
        }
    }

    return .{ lo, hi };
}

pub inline fn clmulLoLo(a: Vec(2, u64), b: Vec(2, u64)) Vec(2, u64) {
    if (comptime llvm and builtin.cpu.arch == .aarch64 and builtin.cpu.has(.aarch64, .aes)) {
        return asm (
            \\pmull %[ret].1q, %[a].1d, %[b].1d
            : [ret] "=w" (-> Vec(2, u64)),
            : [a] "w" (a),
              [b] "w" (b),
        );
    }

    if (comptime llvm and builtin.cpu.arch == .x86_64 and builtin.cpu.has(.x86, .pclmul)) {
        return asm (
            \\pclmulqdq $0x00, %[b], %[a]
            : [a] "=x" (-> Vec(2, u64)),
            : [b] "x" (b),
              [_] "0" (a),
        );
    }

    return gf2Mul64(a[0], b[0]);
}

pub inline fn clmulHiHi(a: Vec(2, u64), b: Vec(2, u64)) Vec(2, u64) {
    if (comptime llvm and builtin.cpu.arch == .aarch64 and builtin.cpu.has(.aarch64, .aes)) {
        return asm (
            \\pmull2 %[ret].1q, %[a].2d, %[b].2d
            : [ret] "=w" (-> Vec(2, u64)),
            : [a] "w" (a),
              [b] "w" (b),
        );
    }

    if (comptime llvm and builtin.cpu.arch == .x86_64 and builtin.cpu.has(.x86, .pclmul)) {
        return asm (
            \\pclmulqdq $0x11, %[b], %[a]
            : [a] "=x" (-> Vec(2, u64)),
            : [b] "x" (b),
              [_] "0" (a),
        );
    }

    return gf2Mul64(a[1], b[1]);
}

pub inline fn crc32Hw(crc: u32, source: []const u8, offset: u64) u32 {
    if (offset >= source.len) return crc;

    const slice = source[@intCast(offset)..];

    if (comptime llvm and builtin.cpu.arch == .aarch64 and builtin.cpu.has(.aarch64, .crc)) {
        var c = crc;
        var i: usize = 0;

        while (i + 8 <= slice.len) : (i += 8) {
            const val = std.mem.readInt(u64, slice[i..][0..8], .little);

            c = asm (
                \\crc32x %[ret:w], %[crc:w], %[val:x]
                : [ret] "=r" (-> u32),
                : [crc] "r" (c),
                  [val] "r" (val),
            );
        }

        if (i + 4 <= slice.len) {
            const val = std.mem.readInt(u32, slice[i..][0..4], .little);

            c = asm (
                \\crc32w %[ret:w], %[crc:w], %[val:w]
                : [ret] "=r" (-> u32),
                : [crc] "r" (c),
                  [val] "r" (val),
            );

            i += 4;
        }

        if (i + 2 <= slice.len) {
            const val: u32 = std.mem.readInt(u16, slice[i..][0..2], .little);

            c = asm (
                \\crc32h %[ret:w], %[crc:w], %[val:w]
                : [ret] "=r" (-> u32),
                : [crc] "r" (c),
                  [val] "r" (val),
            );

            i += 2;
        }

        if (i < slice.len) {
            const val: u32 = slice[i];

            c = asm (
                \\crc32b %[ret:w], %[crc:w], %[val:w]
                : [ret] "=r" (-> u32),
                : [crc] "r" (c),
                  [val] "r" (val),
            );
        }

        return c;
    }

    var c = crc;

    for (slice) |byte| {
        c ^= byte;

        for (0..8) |_| {
            c = (c >> 1) ^ ((c & 1) * 0xEDB88320);
        }
    }

    return c;
}

const sha256_k = [64]u32{
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
};

fn sha256Scalar(initial: [8]u32, data: []const u8) [8]u32 {
    const rotr = std.math.rotr;
    var state = initial;
    var i: usize = 0;

    while (i + 64 <= data.len) : (i += 64) {
        var w: [64]u32 = undefined;

        for (0..16) |j| w[j] = std.mem.readInt(u32, data[i + j * 4 ..][0..4], .big);

        for (16..64) |j| {
            const x = w[j - 15];
            const y = w[j - 2];
            const s0 = rotr(u32, x, 7) ^ rotr(u32, x, 18) ^ (x >> 3);
            const s1 = rotr(u32, y, 17) ^ rotr(u32, y, 19) ^ (y >> 10);
            w[j] = w[j - 16] +% s0 +% w[j - 7] +% s1;
        }

        var work = state;

        for (w, sha256_k) |word, k| {
            const a, const b, const c, const d, const e, const f, const g, const h = work;
            const s1 = rotr(u32, e, 6) ^ rotr(u32, e, 11) ^ rotr(u32, e, 25);
            const s0 = rotr(u32, a, 2) ^ rotr(u32, a, 13) ^ rotr(u32, a, 22);
            const t1 = h +% s1 +% ((e & f) ^ (~e & g)) +% k +% word;
            const t2 = s0 +% ((a & b) ^ (a & c) ^ (b & c));

            work = .{ t1 +% t2, a, b, c, d +% t1, e, f, g };
        }

        for (&state, work) |*dst, word| dst.* +%= word;
    }

    return state;
}

pub fn sha256BlocksHw(state: Vec(8, u32), source: []const u8, offset: u64) Vec(8, u32) {
    if (offset >= source.len or source.len - offset < 64) return state;

    const slice = source[@intCast(offset)..];

    if (!hasHardwareSha256() or @inComptime()) return sha256Scalar(state, slice);

    const Words = @Vector(4, u32);
    const arm = builtin.cpu.arch == .aarch64;
    const initial: [8]u32 = state;
    // SHA-NI uses FEBA and HGDC. Keep that order across block boundaries.
    var x: Words = if (arm) initial[0..4].* else .{ state[5], state[4], state[1], state[0] };
    var y: Words = if (arm) initial[4..8].* else .{ state[7], state[6], state[3], state[2] };
    var i: usize = 0;

    while (i + 64 <= slice.len) : (i += 64) {
        const prev_x = x;
        const prev_y = y;
        var schedule: [16]Words = undefined;

        inline for (0..4) |k| {
            schedule[k] = @byteSwap(@as(*align(1) const Words, @ptrCast(slice.ptr + i + 16 * k)).*);
        }

        inline for (0..16) |k| {
            const w = schedule[k] +% @as(Words, sha256_k[4 * k ..][0..4].*);

            if (k < 12) {
                if (arm) {
                    schedule[k + 4] = asm (
                        \\sha256su0.4s %[a], %[b]
                        \\sha256su1.4s %[a], %[c], %[d]
                        : [a] "=&w" (-> Words),
                        : [_] "0" (schedule[k]),
                          [b] "w" (schedule[k + 1]),
                          [c] "w" (schedule[k + 2]),
                          [d] "w" (schedule[k + 3]),
                    );
                } else {
                    var tmp = schedule[k];

                    schedule[k + 4] = asm (
                        \\sha256msg1 %[b], %[a]
                        \\vpalignr $4, %[c], %[d], %[result]
                        \\paddd %[a], %[result]
                        \\sha256msg2 %[d], %[result]
                        : [a] "=&x" (tmp),
                          [result] "=&x" (-> Words),
                        : [_] "0" (tmp),
                          [b] "x" (schedule[k + 1]),
                          [c] "x" (schedule[k + 2]),
                          [d] "x" (schedule[k + 3]),
                    );
                }
            }

            if (arm) {
                const old_x = x;

                x = asm ("sha256h.4s %[x], %[y], %[w]"
                    : [x] "=w" (-> Words),
                    : [_] "0" (x),
                      [y] "w" (y),
                      [w] "w" (w),
                );

                y = asm ("sha256h2.4s %[y], %[x], %[w]"
                    : [y] "=w" (-> Words),
                    : [_] "0" (y),
                      [x] "w" (old_x),
                      [w] "w" (w),
                );
            } else {
                y = asm ("sha256rnds2 %[x], %[y]"
                    : [y] "=x" (-> Words),
                    : [_] "0" (y),
                      [x] "x" (x),
                      [_] "{xmm0}" (w),
                );

                x = asm ("sha256rnds2 %[y], %[x]"
                    : [x] "=x" (-> Words),
                    : [_] "0" (x),
                      [y] "x" (y),
                      [_] "{xmm0}" (@shuffle(u32, w, undefined, [4]i32{ 2, 3, 0, 1 })),
                );
            }
        }

        x +%= prev_x;
        y +%= prev_y;
    }

    if (arm) return @as([4]u32, x) ++ @as([4]u32, y);

    return .{ x[3], x[2], y[3], y[2], x[1], x[0], y[1], y[0] };
}
