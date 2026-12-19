const std = @import("std");
const builtin = @import("builtin");
const fast = @import("bytes_backend");
const has_working_vector_reduce = builtin.zig_backend == .stage2_llvm;
const Vec = @Vector(16, u8);
const Hits = @Vector(16, bool);

pub const ByteSet = struct {
    lo_lut: Vec,
    hi_lut: Vec,
    mask: [4]u64,
    pub fn init(chars: []const u8) ByteSet {
        var rows: [32]u8 = @splat(0);
        var mask: [4]u64 = @splat(0);

        for (chars) |b| {
            rows[b >> 3] |= @as(u8, 1) << @truncate(b);
            mask[b >> 6] |= @as(u64, 1) << @truncate(b);
        }

        return .{ .lo_lut = rows[0..16].*, .hi_lut = rows[16..32].*, .mask = mask };
    }

    pub inline fn contains(self: *const ByteSet, b: u8) bool {
        return self.mask[b >> 6] & (@as(u64, 1) << @truncate(b)) != 0;
    }

    inline fn containsVector(self: *const ByteSet, v: Vec) Hits {
        const row = v >> @as(@Vector(16, u3), @splat(3));
        const group = tbl16(self.lo_lut, row) | tbl16(self.hi_lut, row -% @as(Vec, @splat(16)));
        const bits = @as(Vec, @splat(1)) << @as(@Vector(16, u3), @truncate(v));

        return (group & bits) != @as(Vec, @splat(0));
    }
};

inline fn tbl16(table: Vec, idx: Vec) Vec {
    if (comptime has_working_vector_reduce and builtin.cpu.arch == .aarch64 and builtin.cpu.has(.aarch64, .neon)) {
        return asm (
            \\tbl %[ret].16b, { %[tbl].16b }, %[idx].16b
            : [ret] "=w" (-> Vec),
            : [tbl] "w" (table),
              [idx] "w" (idx),
        );
    }

    if (comptime has_working_vector_reduce and builtin.cpu.arch == .x86_64 and builtin.cpu.has(.x86, .ssse3)) {
        const control = @select(u8, idx < @as(Vec, @splat(16)), idx, @as(Vec, @splat(0x80)));

        return asm (
            \\pshufb %[idx], %[tbl]
            : [tbl] "=x" (-> Vec),
            : [idx] "x" (control),
              [_] "0" (table),
        );
    }

    var out: [16]u8 = undefined;

    for (0..16) |i| out[i] = if (idx[i] < 16) table[idx[i]] else 0;

    return out;
}

pub fn countScalar(haystack: []const u8, needle: u8) usize {
    if (comptime !has_working_vector_reduce) return std.mem.countScalar(u8, haystack, needle);

    const target: Vec = @splat(needle);
    var total: usize = 0;
    var pos: usize = 0;

    while (haystack.len - pos >= 64) {
        const batch = @min(haystack.len - pos, @as(usize, 60 * 64));
        const end = pos + (batch & ~@as(usize, 63));
        var acc: [4]Vec = @splat(@splat(0));

        while (pos < end) : (pos += 64) {
            inline for (0..4) |i| {
                const chunk: Vec = haystack[pos + i * 16 ..][0..16].*;
                acc[i] +%= @select(u8, chunk == target, @as(Vec, @splat(1)), @as(Vec, @splat(0)));
            }
        }

        // Four counters of at most 60 fit in each byte before widening.
        const sums = acc[0] +% acc[1] +% acc[2] +% acc[3];

        total += @reduce(.Add, @as(@Vector(16, u16), sums));
    }

    while (haystack.len - pos >= 16) : (pos += 16) {
        const chunk: Vec = haystack[pos..][0..16].*;
        total += @popCount(@as(u16, @bitCast(chunk == target)));
    }

    for (haystack[pos..]) |b| total += @intFromBool(b == needle);

    return total;
}

const Search = enum { byte, pair, substring, small_set, set, whitespace };

inline fn matches(comptime kind: Search, data: []const u8, needle: []const u8, set: *const ByteSet) Hits {
    const v: Vec = data[0..16].*;

    if (kind == .set) return set.containsVector(v);
    if (kind == .whitespace) return (v != @as(Vec, @splat(' '))) & ((v < @as(Vec, @splat('\t'))) | (v > @as(Vec, @splat('\r'))));

    var hits = v == @as(Vec, @splat(needle[0]));

    if (kind == .small_set) for (needle[1..]) |b| {
        hits |= v == @as(Vec, @splat(b));
    };

    if (kind == .pair or kind == .substring) {
        const last = needle.len - 1;
        hits &= @as(Vec, data[last..][0..16].*) == @as(Vec, @splat(needle[last]));
    }

    if (kind == .substring) {
        const mid = needle.len / 2;

        hits &= @as(Vec, data[mid..][0..16].*) == @as(Vec, @splat(needle[mid]));
    }

    return hits;
}

fn scan(comptime kind: Search, data: []const u8, start: usize, needle: []const u8) ?usize {
    const limit = if (kind == .substring or kind == .pair) data.len - needle.len + 1 else data.len;
    const set = if (kind == .set) ByteSet.init(needle) else @as(ByteSet, undefined);
    var pos = start;

    if (comptime has_working_vector_reduce) {
        inline for (.{ 4, 1 }) |chunks| {
            while (limit - pos >= chunks * 16) : (pos += chunks * 16) {
                var masks: [chunks]Hits = undefined;
                var any: Hits = @splat(false);

                inline for (0..chunks) |i| {
                    masks[i] = matches(kind, data[pos + i * 16 ..], needle, &set);
                    any |= masks[i];
                }

                if (!@reduce(.Or, any)) continue;

                inline for (masks, 0..) |mask, i| {
                    const bits: u16 = @bitCast(mask);
                    var candidates = if (builtin.cpu.arch.endian() == .little) bits else @bitReverse(bits);

                    while (candidates != 0) : (candidates &= candidates - 1) {
                        const at = pos + i * 16 + @ctz(candidates);

                        if (kind != .substring or fast.equal(data[at..][0..needle.len], needle)) return at;
                    }
                }
            }
        }
    }

    for (data[pos..limit], pos..) |b, i| {
        if (switch (kind) {
            .byte => b == needle[0],
            .pair, .substring => fast.equal(data[i..][0..needle.len], needle),
            .small_set => std.mem.indexOfScalar(u8, needle, b) != null,
            .set => set.contains(b),
            .whitespace => b != ' ' and (b < '\t' or b > '\r'),
        }) return i;
    }

    return null;
}

pub inline fn findScalar(haystack: []const u8, start: usize, needle: u8) ?usize {
    if (start >= haystack.len) return null;
    if (haystack.len - start < 64) return std.mem.findScalarPos(u8, haystack, start, needle);

    return scan(.byte, haystack, start, &.{needle});
}

pub fn find(haystack: []const u8, start: usize, needle: []const u8) ?usize {
    if (start > haystack.len or needle.len > haystack.len - start) return null;
    if (needle.len == 0) return start;
    if (needle.len == 1) return findScalar(haystack, start, needle[0]);
    if (comptime !has_working_vector_reduce) return std.mem.indexOfPos(u8, haystack, start, needle);
    if (needle.len == 2) return scan(.pair, haystack, start, needle);

    return scan(.substring, haystack, start, needle);
}

pub fn findAny(haystack: []const u8, start: usize, needles: []const u8) ?usize {
    if (start >= haystack.len or needles.len == 0) return null;
    if (needles.len == 1) return findScalar(haystack, start, needles[0]);
    if (needles.len <= 4) return scan(.small_set, haystack, start, needles);

    return scan(.set, haystack, start, needles);
}

pub fn spanAsciiWhitespace(haystack: []const u8, start: usize) usize {
    return scan(.whitespace, haystack, @min(start, haystack.len), "") orelse haystack.len;
}
