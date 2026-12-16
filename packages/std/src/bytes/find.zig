const std = @import("std");
const builtin = @import("builtin");
const avx2 = builtin.cpu.arch == .x86_64 and builtin.cpu.has(.x86, .avx2);
const width: comptime_int = if (avx2) 32 else 16;
const Lanes = @Vector(width, u8);
const has_working_vector_reduce = builtin.cpu.arch != .aarch64 or builtin.zig_backend == .stage2_llvm;

const nibble_mask = has_working_vector_reduce and width == 16 and
    builtin.cpu.arch == .aarch64 and builtin.cpu.arch.endian() == .little;

inline fn firstHitMask(eq: @Vector(width, bool)) u64 {
    if (comptime nibble_mask) {
        // NEON SHRN packs two adjacent comparison bytes into two nibbles.
        const bytes = @select(u8, eq, @as(Lanes, @splat(0xff)), @as(Lanes, @splat(0)));
        const pairs: @Vector(8, u16) = @bitCast(bytes);
        const narrowed: @Vector(8, u8) = @truncate(pairs >> @as(@Vector(8, u16), @splat(4)));

        return @as(u64, @bitCast(narrowed)) & 0x1111_1111_1111_1111;
    }

    if (!@reduce(.Or, eq)) return 0;

    const mask: if (width == 32) u32 else u16 = @bitCast(eq);

    return if (builtin.cpu.arch.endian() == .little) mask else @bitReverse(mask);
}

inline fn firstLane(mask: u64) usize {
    return if (nibble_mask) @ctz(mask) >> 2 else @ctz(mask);
}

pub fn findScalar(haystack: []const u8, start: usize, needle: u8) ?usize {
    if (start >= haystack.len) return null;

    var index = start;

    if (comptime has_working_vector_reduce) {
        const target: Lanes = @splat(needle);

        while (haystack.len - index >= width) : (index += width) {
            const chunk: Lanes = haystack[index..][0..width].*;
            const mask = firstHitMask(chunk == target);

            if (mask != 0) return index + firstLane(mask);
        }
    }

    for (haystack[index..], index..) |b, i| {
        if (b == needle) return i;
    }

    return null;
}

pub fn find(haystack: []const u8, start: usize, needle: []const u8) ?usize {
    if (start > haystack.len or needle.len > haystack.len - start) return null;
    if (needle.len == 0) return start;
    if (needle.len == 1) return findScalar(haystack, start, needle[0]);

    const limit = haystack.len - needle.len + 1;
    var index = start;

    if (comptime has_working_vector_reduce) {
        const first: Lanes = @splat(needle[0]);
        const last: Lanes = @splat(needle[needle.len - 1]);

        while (limit - index >= width) : (index += width) {
            const heads: Lanes = haystack[index..][0..width].*;
            const tails: Lanes = haystack[index + needle.len - 1 ..][0..width].*;
            var candidates = firstHitMask((heads == first) & (tails == last));

            while (candidates != 0) : (candidates &= candidates - 1) {
                const at = index + firstLane(candidates);

                if (std.mem.eql(u8, haystack[at..][0..needle.len], needle)) return at;
            }
        }
    }

    return std.mem.indexOfPos(u8, haystack, index, needle);
}

pub fn findAny(haystack: []const u8, start: usize, needles: []const u8) ?usize {
    if (start >= haystack.len or needles.len == 0) return null;
    if (needles.len == 1) return findScalar(haystack, start, needles[0]);
    if (needles.len > 4) return std.mem.indexOfAnyPos(u8, haystack, start, needles);

    var index = start;

    if (comptime has_working_vector_reduce) {
        var splats: [4]Lanes = undefined;

        for (needles, 0..) |b, i| splats[i] = @splat(b);

        while (haystack.len - index >= width) : (index += width) {
            const chunk: Lanes = haystack[index..][0..width].*;
            var eq = chunk == splats[0];

            for (1..needles.len) |i| eq |= (chunk == splats[i]);

            const mask = firstHitMask(eq);

            if (mask != 0) return index + firstLane(mask);
        }
    }

    return std.mem.indexOfAnyPos(u8, haystack, index, needles);
}

pub fn spanAsciiWhitespace(haystack: []const u8, start: usize) usize {
    if (start >= haystack.len) return haystack.len;

    var index = start;

    if (comptime has_working_vector_reduce) {
        const space: Lanes = @splat(' ');
        const tab: Lanes = @splat('\t');
        const cr: Lanes = @splat('\r');

        while (haystack.len - index >= width) : (index += width) {
            const chunk: Lanes = haystack[index..][0..width].*;
            const mask = firstHitMask((chunk != space) & ((chunk < tab) | (chunk > cr)));

            if (mask != 0) return index + firstLane(mask);
        }
    }

    while (index < haystack.len) : (index += 1) {
        const b = haystack[index];

        if (b != ' ' and (b < '\t' or b > '\r')) break;
    }

    return index;
}
