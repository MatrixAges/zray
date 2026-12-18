//! Byte strings compared and hashed in a way that stays fast when built for size. The standard library compares in
//! vector-sized chunks bit-cast from arrays, which a size-optimized build lowers to a byte-by-byte copy through the
//! stack: about a hundred times slower once a string passes 32 bytes; it reads the words it hashes the same way, as a
//! loop over their bytes. The bootstrap generator builds for size so that it compiles quickly, so where it compares or
//! hashes paths, source texts and outputs, or keys maps by them, it goes through these instead.
const std = @import("std");
const builtin = @import("builtin");
const has_working_vector_reduce = builtin.cpu.arch != .aarch64 or builtin.zig_backend == .stage2_llvm;
const Vec16 = @Vector(16, u8);
// Lookup4 classifies each byte pair by the previous byte's two nibbles
// and the current high nibble. Bit 7 tracks an expected continuation.
const TOO_SHORT: u8 = 1 << 0;
const TOO_LONG: u8 = 1 << 1;
const OVERLONG_3: u8 = 1 << 2;
const TOO_LARGE: u8 = 1 << 3;
const SURROGATE: u8 = 1 << 4;
const OVERLONG_2: u8 = 1 << 5;
const TOO_LARGE_1000: u8 = 1 << 6;
const OVERLONG_4: u8 = 1 << 6;
const TWO_CONTS: u8 = 1 << 7;
const CARRY: u8 = TOO_SHORT | TOO_LONG | TWO_CONTS;

const tbl_byte_1_high: Vec16 = .{
    TOO_LONG, TOO_LONG, TOO_LONG, TOO_LONG,
    TOO_LONG, TOO_LONG, TOO_LONG, TOO_LONG,
    TWO_CONTS, TWO_CONTS, TWO_CONTS, TWO_CONTS,
    TOO_SHORT | OVERLONG_2,
    TOO_SHORT,
    TOO_SHORT | OVERLONG_3 | SURROGATE,
    TOO_SHORT | TOO_LARGE | TOO_LARGE_1000 | OVERLONG_4,
};

const tbl_byte_1_low: Vec16 = .{
    CARRY | OVERLONG_3 | OVERLONG_2 | OVERLONG_4,
    CARRY | OVERLONG_2,
    CARRY,
    CARRY,
    CARRY | TOO_LARGE,
    CARRY | TOO_LARGE | TOO_LARGE_1000,
    CARRY | TOO_LARGE | TOO_LARGE_1000,
    CARRY | TOO_LARGE | TOO_LARGE_1000,
    CARRY | TOO_LARGE | TOO_LARGE_1000,
    CARRY | TOO_LARGE | TOO_LARGE_1000,
    CARRY | TOO_LARGE | TOO_LARGE_1000,
    CARRY | TOO_LARGE | TOO_LARGE_1000,
    CARRY | TOO_LARGE | TOO_LARGE_1000,
    CARRY | TOO_LARGE | TOO_LARGE_1000 | SURROGATE,
    CARRY | TOO_LARGE | TOO_LARGE_1000,
    CARRY | TOO_LARGE | TOO_LARGE_1000,
};

const tbl_byte_2_high: Vec16 = .{
    TOO_SHORT, TOO_SHORT, TOO_SHORT, TOO_SHORT,
    TOO_SHORT, TOO_SHORT, TOO_SHORT, TOO_SHORT,
    TOO_LONG | OVERLONG_2 | TWO_CONTS | OVERLONG_3 | TOO_LARGE_1000 | OVERLONG_4,
    TOO_LONG | OVERLONG_2 | TWO_CONTS | OVERLONG_3 | TOO_LARGE,
    TOO_LONG | OVERLONG_2 | TWO_CONTS | SURROGATE | TOO_LARGE,
    TOO_LONG | OVERLONG_2 | TWO_CONTS | SURROGATE | TOO_LARGE,
    TOO_SHORT, TOO_SHORT, TOO_SHORT, TOO_SHORT,
};

const max_incomplete: Vec16 = .{
    255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 0xf0 - 1, 0xe0 - 1, 0xc0 - 1,
};

inline fn checkUtf8Bytes(err: *Vec16, input: Vec16, prev_input: Vec16) void {
    const shift4: @Vector(16, u3) = @splat(4);
    const mask0f: Vec16 = @splat(0x0f);
    const prev1 = prevBytes16(1, input, prev_input);
    const b1h = lookupNibble(tbl_byte_1_high, prev1 >> shift4);
    const b1l = lookupNibble(tbl_byte_1_low, prev1 & mask0f);
    const b2h = lookupNibble(tbl_byte_2_high, input >> shift4);
    const sc = b1h & b1l & b2h;
    const prev2 = prevBytes16(2, input, prev_input);
    const prev3 = prevBytes16(3, input, prev_input);
    const must23 = (prev2 -| @as(Vec16, @splat(0xe0 - 0x80))) | (prev3 -| @as(Vec16, @splat(0xf0 - 0x80)));
    err.* |= (must23 & @as(Vec16, @splat(0x80))) ^ sc;
}

inline fn prevBytes16(comptime n: u8, cur: Vec16, prev: Vec16) Vec16 {
    const mask: [16]i32 = comptime blk: {
        var m: [16]i32 = undefined;

        for (0..16) |i| {
            m[i] = if (i < n) -@as(i32, @intCast(16 - n + i + 1)) else @as(i32, @intCast(i - n));
        }

        break :blk m;
    };

    return @shuffle(u8, cur, prev, mask);
}

inline fn lookupNibble(table: Vec16, idx: Vec16) Vec16 {
    if (comptime builtin.cpu.arch == .aarch64 and builtin.cpu.has(.aarch64, .neon)) {
        return asm (
            \\tbl %[ret].16b, { %[tbl].16b }, %[idx].16b
            : [ret] "=w" (-> Vec16),
            : [tbl] "w" (table),
              [idx] "w" (idx),
        );
    } else if (comptime builtin.cpu.arch == .x86_64 and builtin.cpu.has(.x86, .ssse3)) {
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
            out[k] = t[ix[k]];
        }

        return out;
    }
}

pub fn isValidUtf8(bytes: []const u8) bool {
    var index: usize = 0;

    if (comptime has_working_vector_reduce and builtin.zig_backend == .stage2_llvm) {
        var err: Vec16 = @splat(0);
        var prev: Vec16 = @splat(0);
        var incomplete: Vec16 = @splat(0);

        while (bytes.len - index >= 64) : (index += 64) {
            const block = bytes[index..][0..64];
            const a: Vec16 = block[0..16].*;
            const b: Vec16 = block[16..32].*;
            const c: Vec16 = block[32..48].*;
            const d: Vec16 = block[48..64].*;

            if (@reduce(.Max, (a | b) | (c | d)) < 128) {
                err |= incomplete;

                continue;
            }

            checkUtf8Bytes(&err, a, prev);
            checkUtf8Bytes(&err, b, a);
            checkUtf8Bytes(&err, c, b);
            checkUtf8Bytes(&err, d, c);

            incomplete = @select(u8, d > max_incomplete, @as(Vec16, @splat(255)), @as(Vec16, @splat(0)));
            prev = d;
        }

        if (@reduce(.Or, err) != 0) return false;

        // Restart the tail at the lead byte of a split character.
        if (@reduce(.Or, incomplete) != 0) {
            index -= 1;

            while (index > 0 and bytes[index] & 0xc0 == 0x80) index -= 1;
        }
    }

    while (index < bytes.len) {
        if (bytes[index] < 128) {
            index += 1;

            continue;
        }

        const len = std.unicode.utf8ByteSequenceLength(bytes[index]) catch return false;

        if (len > bytes.len - index) return false;

        _ = std.unicode.utf8Decode(bytes[index..][0..len]) catch return false;
        index += len;
    }

    return true;
}

pub fn isUtf8Boundary(bytes: []const u8, index: usize) bool {
    return index == 0 or index == bytes.len or (index < bytes.len and (bytes[index] & 0xC0) != 0x80);
}

pub inline fn equal(left: []const u8, right: []const u8) bool {
    if (left.len != right.len) return false;
    if (left.ptr == right.ptr) return true;

    if (left.len > 32) {
        @branchHint(.cold);

        return @call(.never_inline, equalLong, .{ left, right });
    }

    if (left.len >= 16) {
        const a0 = word(u64, left, 0) ^ word(u64, right, 0);
        const a1 = word(u64, left, 8) ^ word(u64, right, 8);

        if ((a0 | a1) != 0) return false;

        const b0 = word(u64, left, left.len - 16) ^ word(u64, right, right.len - 16);
        const b1 = word(u64, left, left.len - 8) ^ word(u64, right, right.len - 8);

        return (b0 | b1) == 0;
    }

    if (left.len >= 8) {
        return word(u64, left, 0) == word(u64, right, 0) and
            word(u64, left, left.len - 8) == word(u64, right, right.len - 8);
    }

    if (left.len >= 4) {
        return word(u32, left, 0) == word(u32, right, 0) and
            word(u32, left, left.len - 4) == word(u32, right, right.len - 4);
    }

    if (left.len >= 2) {
        return word(u16, left, 0) == word(u16, right, 0) and
            left[left.len - 1] == right[right.len - 1];
    }

    if (left.len == 1) return left[0] == right[0];

    return true;
}

fn equalLong(left: []const u8, right: []const u8) bool {
    if (comptime has_working_vector_reduce) {
        const Chunk = @Vector(16, u8);
        var index: usize = 0;

        while (left.len - index >= 16) : (index += 16) {
            const a: Chunk = left[index..][0..16].*;
            const b: Chunk = right[index..][0..16].*;

            if (@reduce(.Or, a != b)) return false;
        }

        if (index < left.len) {
            const a: Chunk = left[left.len - 16 ..][0..16].*;
            const b: Chunk = right[right.len - 16 ..][0..16].*;

            return !@reduce(.Or, a != b);
        }
    } else {
        for (left, right) |a, b| {
            if (a != b) return false;
        }
    }

    return true;
}

/// `std.hash.Wyhash.hash`, with the same results, reading each word with one load.
pub fn hash(seed: u64, input: []const u8) u64 {
    const secret = [_]u64{ 0xa0761d6478bd642f, 0xe7037ed1a0b428db, 0x8ebc6af09c88c6e3, 0x589965cc75374cc3 };
    var state: [3]u64 = @splat(seed ^ mix(seed ^ secret[0], secret[1]));
    var a: u64 = 0;
    var b: u64 = 0;

    if (input.len > 16) {
        var index: usize = 0;

        if (input.len >= 48) {
            while (index + 48 < input.len) : (index += 48) {
                inline for (&state, 0..) |*lane, at| lane.* = mix(word(u64, input, index + 16 * at) ^ secret[at + 1], word(u64, input, index + 16 * at + 8) ^ lane.*);
            }

            state[0] ^= state[1] ^ state[2];
        }

        while (index + 16 < input.len) : (index += 16) state[0] = mix(word(u64, input, index) ^ secret[1], word(u64, input, index + 8) ^ state[0]);

        a = word(u64, input, input.len - 16);
        b = word(u64, input, input.len - 8);
    } else if (input.len >= 4) {
        const end = input.len - 4;
        const quarter = (input.len >> 3) << 2;
        a = @as(u64, word(u32, input, 0)) << 32 | word(u32, input, quarter);
        b = @as(u64, word(u32, input, end)) << 32 | word(u32, input, end - quarter);
    } else if (input.len > 0) {
        a = @as(u64, input[0]) << 16 | @as(u64, input[input.len >> 1]) << 8 | input[input.len - 1];
    }

    a ^= secret[1];
    b ^= state[0];
    const product = @as(u128, a) * b;

    return mix(@as(u64, @truncate(product)) ^ secret[0] ^ input.len, @as(u64, @truncate(product >> 64)) ^ secret[1]);
}

fn mix(a: u64, b: u64) u64 {
    const product = @as(u128, a) * b;

    return @as(u64, @truncate(product)) ^ @as(u64, @truncate(product >> 64));
}

fn word(comptime Word: type, input: []const u8, at: usize) Word {
    return std.mem.littleToNative(Word, @as(*align(1) const Word, @ptrCast(input[at..].ptr)).*);
}
