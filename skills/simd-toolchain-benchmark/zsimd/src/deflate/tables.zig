const std = @import("std");
const builtin = @import("builtin");
pub const Container = enum { raw, zlib, gzip };

pub const DecompressError = error{
    OutOfMemory,
    TruncatedInput,
    InvalidHeader,
    InvalidHeaderChecksum,
    UnsupportedDictionary,
    InvalidBlockType,
    WrongStoredBlockNlen,
    InvalidDynamicBlockHeader,
    OversubscribedHuffmanTree,
    IncompleteHuffmanTree,
    MissingEndOfBlockCode,
    InvalidCode,
    InvalidMatch,
    InvalidChecksum,
    InvalidLength,
    OutputTooLarge,
    TrailingData,
};

pub const CompressError = error{
    OutOfMemory,
    InvalidCompressionLevel,
    OutputTooSmall,
};

pub const len_base: [29]u16 = .{
    3,  4,  5,  6,  7,  8,  9,  10, 11, 13,
    15, 17, 19, 23, 27, 31, 35, 43, 51, 59,
    67, 83, 99, 115, 131, 163, 195, 227, 258,
};

pub const len_extra: [29]u8 = .{
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1,
    1, 1, 2, 2, 2, 2, 3, 3, 3, 3,
    4, 4, 4, 4, 5, 5, 5, 5, 0,
};

pub const dist_base: [30]u16 = .{
    1,    2,     3,     4,     5,     7,     9,     13,    17,    25,
    33,   49,    65,    97,    129,   193,   257,   385,   513,   769,
    1025, 1537,  2049,  3073,  4097,  6145,  8193,  12289, 16385, 24577,
};

pub const dist_extra: [30]u8 = .{
    0, 0, 0, 0, 1, 1, 2, 2, 3, 3,
    4, 4, 5, 5, 6, 6, 7, 7, 8, 8,
    9, 9, 10, 10, 11, 11, 12, 12, 13, 13,
};

pub const precode_order: [19]u8 = .{
    16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15,
};

pub const fixed_litlen_lens: [288]u8 = blk: {
    var lens: [288]u8 = undefined;

    for (0..144) |i| lens[i] = 8;
    for (144..256) |i| lens[i] = 9;
    for (256..280) |i| lens[i] = 7;
    for (280..288) |i| lens[i] = 8;

    break :blk lens;
};

pub const fixed_dist_lens: [32]u8 = @splat(5);

pub const len_to_slot: [259]u8 = blk: {
    @setEvalBranchQuota(2000);

    var table: [259]u8 = @splat(0);

    for (0..29) |slot| {
        const base = len_base[slot];
        const count = @as(usize, 1) << @intCast(len_extra[slot]);

        for (0..count) |offset| {
            table[base + offset] = @intCast(slot);
        }
    }

    break :blk table;
};

const dist_small: [256]u8 = blk: {
    @setEvalBranchQuota(2000);

    var table: [256]u8 = @splat(0);

    for (0..16) |slot| {
        const base = dist_base[slot];
        const count = @as(usize, 1) << @intCast(dist_extra[slot]);

        for (0..count) |offset| {
            table[(base - 1) + offset] = @intCast(slot);
        }
    }

    break :blk table;
};

const dist_big: [256]u8 = blk: {
    @setEvalBranchQuota(2000);

    var table: [256]u8 = @splat(0);

    for (16..30) |slot| {
        const base = dist_base[slot];
        const count = @as(usize, 1) << @intCast(dist_extra[slot]);
        var offset: usize = 0;

        while (offset < count) : (offset += 128) {
            table[((base - 1) + offset) >> 7] = @intCast(slot);
        }
    }

    break :blk table;
};

/// Maps a 1-based DEFLATE match distance (`1..32768`) to its distance code slot (`0..29`).
pub inline fn distToSlot(dist: u32) u8 {
    std.debug.assert(dist >= 1 and dist <= 32768);

    const d = dist - 1;

    if (d < 256) {
        return dist_small[@as(u8, @truncate(d))];
    }

    return dist_big[@as(u8, @truncate(d >> 7))];
}

/// Returns the number of matching bytes between `src[a..]` and `src[b..]`, up to `max_len`.
pub inline fn matchLength(src: []const u8, a: usize, b: usize, max_len: usize) usize {
    var len: usize = 0;

    while (len + 16 <= max_len) {
        const va: @Vector(16, u8) = src[a + len ..][0..16].*;
        const vb: @Vector(16, u8) = src[b + len ..][0..16].*;
        const raw_mask: u16 = @bitCast(va != vb);
        const diff_mask: u16 = if (comptime builtin.cpu.arch.endian() == .little) raw_mask else @bitReverse(raw_mask);

        if (diff_mask != 0) {
            return len + @ctz(diff_mask);
        }

        len += 16;
    }

    if (len + 8 <= max_len) {
        const wa = std.mem.readInt(u64, src[a + len ..][0..8], .little);
        const wb = std.mem.readInt(u64, src[b + len ..][0..8], .little);
        const diff = wa ^ wb;

        if (diff != 0) {
            return len + (@ctz(diff) >> 3);
        }

        len += 8;
    }

    while (len < max_len and src[a + len] == src[b + len]) {
        len += 1;
    }

    return len;
}
