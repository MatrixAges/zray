const std = @import("std");
const builtin = @import("builtin");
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

    if (comptime builtin.zig_backend == .stage2_llvm) {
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
