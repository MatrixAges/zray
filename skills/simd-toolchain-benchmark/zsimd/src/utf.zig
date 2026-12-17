const std = @import("std");
const simd = @import("simd_ops.zig");
const Vec16 = simd.Vec16;
const Vec16i8 = simd.Vec16i8;
const Vec8u16 = simd.Vec8u16;
const Vec16u16 = simd.Vec16u16;
const Vec4u32 = simd.Vec4u32;
const Vec2u64 = simd.Vec2u64;
const Block64 = simd.Block64;

pub const Bom = enum {
    none,
    utf8,
    utf16_le,
    utf16_be,
    utf32_le,
    utf32_be,
    pub fn length(self: Bom) usize {
        return switch (self) {
            .none => 0,
            .utf8 => 3,
            .utf16_le, .utf16_be => 2,
            .utf32_le, .utf32_be => 4,
        };
    }
};

pub fn detectBom(input: []const u8) Bom {
    if (input.len >= 4) {
        if (input[0] == 0x00 and input[1] == 0x00 and input[2] == 0xFE and input[3] == 0xFF) return .utf32_be;
        if (input[0] == 0xFF and input[1] == 0xFE and input[2] == 0x00 and input[3] == 0x00) return .utf32_le;
    }

    if (input.len >= 3) {
        if (input[0] == 0xEF and input[1] == 0xBB and input[2] == 0xBF) return .utf8;
    }

    if (input.len >= 2) {
        if (input[0] == 0xFE and input[1] == 0xFF) return .utf16_be;
        if (input[0] == 0xFF and input[1] == 0xFE) return .utf16_le;
    }

    return .none;
}

pub const UtfError = error{
    InvalidUtf8,
    InvalidUtf16,
    InvalidUtf32,
    OutputTooSmall,
};

pub fn Utf(comptime force_scalar: bool) type {
    return struct {
        const use_simd = simd.llvmSimdEnabled(force_scalar);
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
            const prev1 = simd.prevBytes16(1, input, prev_input);
            const b1h = simd.tbl16(tbl_byte_1_high, prev1 >> shift4, force_scalar);
            const b1l = simd.tbl16(tbl_byte_1_low, prev1 & mask0f, force_scalar);
            const b2h = simd.tbl16(tbl_byte_2_high, input >> shift4, force_scalar);
            const sc = b1h & b1l & b2h;
            const prev2 = simd.prevBytes16(2, input, prev_input);
            const prev3 = simd.prevBytes16(3, input, prev_input);
            const must23 = (prev2 -| @as(Vec16, @splat(0xe0 - 0x80))) | (prev3 -| @as(Vec16, @splat(0xf0 - 0x80)));
            err.* |= (must23 & @as(Vec16, @splat(0x80))) ^ sc;
        }
        pub fn validateAscii(input: []const u8) bool {
            var pos: usize = 0;

            if (comptime use_simd) {
                while (pos + 64 <= input.len) : (pos += 64) {
                    const b = Block64.load(input.ptr + pos);

                    if (!b.isAscii()) return false;
                }

                while (pos + 16 <= input.len) : (pos += 16) {
                    const v: Vec16 = input[pos..][0..16].*;

                    if (@reduce(.Max, v) >= 0x80) return false;
                }
            }

            while (pos < input.len) : (pos += 1) {
                if (input[pos] >= 0x80) return false;
            }

            return true;
        }
        pub fn validateUtf8(input: []const u8) bool {
            var pos: usize = 0;

            if (comptime use_simd) {
                var err: Vec16 = @splat(0);
                var prev_input: Vec16 = @splat(0);
                var prev_incomplete: Vec16 = @splat(0);

                while (pos + 64 <= input.len) : (pos += 64) {
                    const b = Block64.load(input.ptr + pos);

                    if (b.isAscii()) {
                        err |= prev_incomplete;
                    } else {
                        @branchHint(.unlikely);
                        checkUtf8Bytes(&err, b.c0, prev_input);
                        checkUtf8Bytes(&err, b.c1, b.c0);
                        checkUtf8Bytes(&err, b.c2, b.c1);
                        checkUtf8Bytes(&err, b.c3, b.c2);
                        prev_incomplete = @select(u8, b.c3 > max_incomplete, @as(Vec16, @splat(0xff)), @as(Vec16, @splat(0)));
                        prev_input = b.c3;
                    }
                }

                if (@reduce(.Or, err) != 0) return false;

                if (pos > 0 and @reduce(.Or, prev_incomplete) != 0) {
                    // Backtrack up to 3 bytes to re-validate split trailing scalar in scalar tail.
                    pos -= 3;

                    while (pos > 0 and (input[pos] & 0xC0) == 0x80) {
                        pos -= 1;
                    }
                }
            }

            return validateUtf8Scalar(input[pos..]);
        }
        fn validateUtf8Scalar(slice: []const u8) bool {
            var i: usize = 0;

            while (i < slice.len) {
                const b0 = slice[i];

                if (b0 < 0x80) {
                    i += 1;
                } else if (b0 < 0xC2) {
                    return false;
                } else if (b0 < 0xE0) {
                    if (i + 1 >= slice.len) return false;
                    if ((slice[i + 1] & 0xC0) != 0x80) return false;

                    i += 2;
                } else if (b0 < 0xF0) {
                    if (i + 2 >= slice.len) return false;

                    const b1 = slice[i + 1];
                    const b2 = slice[i + 2];

                    if ((b1 & 0xC0) != 0x80 or (b2 & 0xC0) != 0x80) return false;
                    if (b0 == 0xE0 and b1 < 0xA0) return false;
                    if (b0 == 0xED and b1 >= 0xA0) return false;

                    i += 3;
                } else if (b0 <= 0xF4) {
                    if (i + 3 >= slice.len) return false;

                    const b1 = slice[i + 1];
                    const b2 = slice[i + 2];
                    const b3 = slice[i + 3];

                    if ((b1 & 0xC0) != 0x80 or (b2 & 0xC0) != 0x80 or (b3 & 0xC0) != 0x80) return false;
                    if (b0 == 0xF0 and b1 < 0x90) return false;
                    if (b0 == 0xF4 and b1 >= 0x90) return false;

                    i += 4;
                } else {
                    return false;
                }
            }

            return true;
        }
        /// Counts UTF-8 code points assuming `input` is valid UTF-8 (matches `simdutf::count_utf8`).
        pub fn countUtf8(input: []const u8) usize {
            var pos: usize = 0;
            var count: usize = input.len;
            var continuations: usize = 0;

            if (comptime use_simd) {
                const limit: Vec16i8 = @splat(-65); // < -64 means 10xxxxxx continuation byte
                const one: Vec16 = @splat(1);
                const zero: Vec16 = @splat(0);

                // 64 bytes per iteration => up to 63 iterations (4032 bytes) fit safely in 16 x u8 accumulators (<255).
                while (pos + 64 * 60 <= input.len) {
                    var acc0: Vec16 = @splat(0);
                    var acc1: Vec16 = @splat(0);
                    var acc2: Vec16 = @splat(0);
                    var acc3: Vec16 = @splat(0);

                    for (0..60) |_| {
                        const b = Block64.load(input.ptr + pos);
                        const s0: Vec16i8 = @bitCast(b.c0);
                        const s1: Vec16i8 = @bitCast(b.c1);
                        const s2: Vec16i8 = @bitCast(b.c2);
                        const s3: Vec16i8 = @bitCast(b.c3);
                        acc0 +%= @select(u8, s0 <= limit, one, zero);
                        acc1 +%= @select(u8, s1 <= limit, one, zero);
                        acc2 +%= @select(u8, s2 <= limit, one, zero);
                        acc3 +%= @select(u8, s3 <= limit, one, zero);
                        pos += 64;
                    }

                    const sum16: Vec16u16 = @as(Vec16u16, acc0) + @as(Vec16u16, acc1) + @as(Vec16u16, acc2) + @as(Vec16u16, acc3);

                    continuations += @reduce(.Add, sum16);
                }

                var acc: Vec16u16 = @splat(0);

                while (pos + 16 <= input.len) : (pos += 16) {
                    const v: Vec16i8 = @bitCast(input[pos..][0..16].*);
                    acc += @as(Vec16u16, @select(u8, v <= limit, one, zero));
                }

                continuations += @reduce(.Add, acc);
            }

            while (pos < input.len) : (pos += 1) {
                if (@as(i8, @bitCast(input[pos])) <= -65) continuations += 1;
            }

            count -= continuations;

            return count;
        }
        /// Counts UTF-16 code units needed for valid UTF-8 (`simdutf::utf16_length_from_utf8`).
        pub fn countUtf16FromUtf8(input: []const u8) usize {
            var pos: usize = 0;
            var continuations: usize = 0;
            var four_bytes: usize = 0;

            if (comptime use_simd) {
                const limit: Vec16i8 = @splat(-65);
                const f0_bound: Vec16 = @splat(0xF0);
                const one: Vec16 = @splat(1);
                const zero: Vec16 = @splat(0);

                while (pos + 64 * 60 <= input.len) {
                    var c_acc0: Vec16 = @splat(0);
                    var c_acc1: Vec16 = @splat(0);
                    var c_acc2: Vec16 = @splat(0);
                    var c_acc3: Vec16 = @splat(0);
                    var f_acc: Vec16 = @splat(0);

                    for (0..60) |_| {
                        const b = Block64.load(input.ptr + pos);
                        const s0: Vec16i8 = @bitCast(b.c0);
                        const s1: Vec16i8 = @bitCast(b.c1);
                        const s2: Vec16i8 = @bitCast(b.c2);
                        const s3: Vec16i8 = @bitCast(b.c3);
                        c_acc0 +%= @select(u8, s0 <= limit, one, zero);
                        c_acc1 +%= @select(u8, s1 <= limit, one, zero);
                        c_acc2 +%= @select(u8, s2 <= limit, one, zero);
                        c_acc3 +%= @select(u8, s3 <= limit, one, zero);

                        f_acc +%= @select(u8, b.c0 >= f0_bound, one, zero) +%
                            @select(u8, b.c1 >= f0_bound, one, zero) +%
                            @select(u8, b.c2 >= f0_bound, one, zero) +%
                            @select(u8, b.c3 >= f0_bound, one, zero);

                        pos += 64;
                    }

                    continuations += @reduce(.Add, @as(Vec16u16, c_acc0) + @as(Vec16u16, c_acc1) + @as(Vec16u16, c_acc2) + @as(Vec16u16, c_acc3));
                    four_bytes += @reduce(.Add, @as(Vec16u16, f_acc));
                }

                var c_acc: Vec16u16 = @splat(0);
                var f_acc2: Vec16u16 = @splat(0);

                while (pos + 16 <= input.len) : (pos += 16) {
                    const u: Vec16 = input[pos..][0..16].*;
                    const v: Vec16i8 = @bitCast(u);
                    c_acc += @as(Vec16u16, @select(u8, v <= limit, one, zero));
                    f_acc2 += @as(Vec16u16, @select(u8, u >= f0_bound, one, zero));
                }

                continuations += @reduce(.Add, c_acc);
                four_bytes += @reduce(.Add, f_acc2);
            }

            while (pos < input.len) : (pos += 1) {
                const b = input[pos];

                if (@as(i8, @bitCast(b)) <= -65) continuations += 1;
                if (b >= 0xF0) four_bytes += 1;
            }

            return input.len - continuations + four_bytes;
        }
        /// Converts UTF-8 bytes into little-endian UTF-16 code units, validating all UTF-8 invariants.
        pub fn utf8ToUtf16Le(input: []const u8, out: []u16) UtfError!usize {
            var pos: usize = 0;
            var written: usize = 0;

            while (pos < input.len) {
                if (comptime use_simd) {
                    while (pos + 16 <= input.len and written + 16 <= out.len) {
                        const v: Vec16 = input[pos..][0..16].*;

                        if (@reduce(.Max, v) >= 0x80) break;

                        const wide: Vec16u16 = v;
                        out[written..][0..16].* = wide;
                        pos += 16;
                        written += 16;
                    }

                    if (pos >= input.len) break;
                }

                // Tight ASCII burst in scalar / end
                while (pos < input.len and input[pos] < 0x80) {
                    if (written >= out.len) return error.OutputTooSmall;

                    out[written] = input[pos];
                    pos += 1;
                    written += 1;
                }

                if (pos >= input.len) break;

                // Decode multi-byte run until hitting ASCII again
                while (pos < input.len and input[pos] >= 0x80) {
                    const b0 = input[pos];

                    if (b0 < 0xC2) {
                        return error.InvalidUtf8;
                    } else if (b0 < 0xE0) {
                        if (pos + 1 >= input.len) return error.InvalidUtf8;

                        const b1 = input[pos + 1];

                        if ((b1 & 0xC0) != 0x80) return error.InvalidUtf8;
                        if (written >= out.len) return error.OutputTooSmall;

                        const cp: u16 = (@as(u16, b0 & 0x1F) << 6) | @as(u16, b1 & 0x3F);
                        out[written] = cp;
                        written += 1;
                        pos += 2;
                    } else if (b0 < 0xF0) {
                        if (pos + 2 >= input.len) return error.InvalidUtf8;

                        const b1 = input[pos + 1];
                        const b2 = input[pos + 2];

                        if ((b1 & 0xC0) != 0x80 or (b2 & 0xC0) != 0x80) return error.InvalidUtf8;
                        if (b0 == 0xE0 and b1 < 0xA0) return error.InvalidUtf8;
                        if (b0 == 0xED and b1 >= 0xA0) return error.InvalidUtf8;
                        if (written >= out.len) return error.OutputTooSmall;

                        const cp: u16 = (@as(u16, b0 & 0x0F) << 12) | (@as(u16, b1 & 0x3F) << 6) | @as(u16, b2 & 0x3F);
                        out[written] = cp;
                        written += 1;
                        pos += 3;
                    } else if (b0 <= 0xF4) {
                        if (pos + 3 >= input.len) return error.InvalidUtf8;

                        const b1 = input[pos + 1];
                        const b2 = input[pos + 2];
                        const b3 = input[pos + 3];

                        if ((b1 & 0xC0) != 0x80 or (b2 & 0xC0) != 0x80 or (b3 & 0xC0) != 0x80) return error.InvalidUtf8;
                        if (b0 == 0xF0 and b1 < 0x90) return error.InvalidUtf8;
                        if (b0 == 0xF4 and b1 >= 0x90) return error.InvalidUtf8;
                        if (written + 2 > out.len) return error.OutputTooSmall;

                        const cp: u32 = (@as(u32, b0 & 0x07) << 18) | (@as(u32, b1 & 0x3F) << 12) | (@as(u32, b2 & 0x3F) << 6) | @as(u32, b3 & 0x3F);
                        const adj = cp - 0x10000;
                        out[written] = @intCast(0xD800 + (adj >> 10));
                        out[written + 1] = @intCast(0xDC00 + (adj & 0x3FF));
                        written += 2;
                        pos += 4;
                    } else {
                        return error.InvalidUtf8;
                    }
                }
            }

            return written;
        }
        /// Converts little-endian UTF-16 code units to UTF-8 bytes with SIMD ASCII and 3-byte BMP fast paths.
        pub fn utf16LeToUtf8(input: []const u16, out: []u8) UtfError!usize {
            var pos: usize = 0;
            var written: usize = 0;

            while (pos < input.len) {
                if (comptime use_simd) {
                    const mask_non_ascii: Vec8u16 = @splat(0xFF80);
                    const min_3byte: Vec8u16 = @splat(0x0800);
                    const surr_base: Vec8u16 = @splat(0xD800);

                    while (pos + 8 <= input.len) {
                        const v: Vec8u16 = input[pos..][0..8].*;

                        if (@reduce(.Or, v & mask_non_ascii) == 0) {
                            if (written + 8 > out.len) break;

                            const narrow: @Vector(8, u8) = @truncate(v);
                            out[written..][0..8].* = narrow;
                            pos += 8;
                            written += 8;

                            continue;
                        }

                        // Fast path for pure 3-byte BMP runs (CJK/Japanese/Korean `[0x0800..0xFFFF]` excl. surrogates):
                        const has_small = @reduce(.Min, v) < 0x0800;
                        const is_surr = (v -% surr_base) < min_3byte;

                        if (!has_small and !@reduce(.Or, is_surr)) {
                            if (written + 24 > out.len) break;

                            const b0: @Vector(8, u8) = @truncate((v >> @as(@Vector(8, u4), @splat(12))) | @as(Vec8u16, @splat(0xE0)));
                            const b1: @Vector(8, u8) = @truncate(((v >> @as(@Vector(8, u4), @splat(6))) & @as(Vec8u16, @splat(0x3F))) | @as(Vec8u16, @splat(0x80)));
                            const b2: @Vector(8, u8) = @truncate((v & @as(Vec8u16, @splat(0x3F))) | @as(Vec8u16, @splat(0x80)));
                            const b0_arr: [8]u8 = b0;
                            const b1_arr: [8]u8 = b1;
                            const b2_arr: [8]u8 = b2;
                            const b01 = @shuffle(u8, @as(Vec16, b0_arr ++ b1_arr), undefined, [16]i32{ 0, 8, 1, 9, 2, 10, 3, 11, 4, 12, 5, 13, 6, 14, 7, 15 });
                            const b2_pad: Vec16 = b2_arr ++ @as([8]u8, @splat(0));
                            const lo16 = @shuffle(u8, b01, b2_pad, [16]i32{ 0, 1, -1, 2, 3, -2, 4, 5, -3, 6, 7, -4, 8, 9, -5, 10 });
                            const hi8 = @shuffle(u8, b01, b2_pad, [8]i32{ 11, -6, 12, 13, -7, 14, 15, -8 });
                            out[written..][0..16].* = lo16;
                            out[written + 16 ..][0..8].* = hi8;
                            pos += 8;
                            written += 24;

                            continue;
                        }

                        break;
                    }

                    if (pos >= input.len) break;
                }

                const c0 = input[pos];

                if (c0 < 0x80) {
                    if (written >= out.len) return error.OutputTooSmall;

                    out[written] = @intCast(c0);
                    written += 1;
                    pos += 1;
                } else if (c0 < 0x800) {
                    if (written + 2 > out.len) return error.OutputTooSmall;

                    out[written] = @intCast(0xC0 | (c0 >> 6));
                    out[written + 1] = @intCast(0x80 | (c0 & 0x3F));
                    written += 2;
                    pos += 1;
                } else if (c0 < 0xD800 or c0 > 0xDFFF) {
                    if (written + 3 > out.len) return error.OutputTooSmall;

                    out[written] = @intCast(0xE0 | (c0 >> 12));
                    out[written + 1] = @intCast(0x80 | ((c0 >> 6) & 0x3F));
                    out[written + 2] = @intCast(0x80 | (c0 & 0x3F));
                    written += 3;
                    pos += 1;
                } else {
                    if (c0 > 0xDBFF or pos + 1 >= input.len) return error.InvalidUtf16;

                    const c1 = input[pos + 1];

                    if (c1 < 0xDC00 or c1 > 0xDFFF) return error.InvalidUtf16;
                    if (written + 4 > out.len) return error.OutputTooSmall;

                    const cp: u32 = 0x10000 + ((@as(u32, c0 - 0xD800) << 10) | @as(u32, c1 - 0xDC00));
                    out[written] = @intCast(0xF0 | (cp >> 18));
                    out[written + 1] = @intCast(0x80 | ((cp >> 12) & 0x3F));
                    out[written + 2] = @intCast(0x80 | ((cp >> 6) & 0x3F));
                    out[written + 3] = @intCast(0x80 | (cp & 0x3F));
                    written += 4;
                    pos += 2;
                }
            }

            return written;
        }
        pub fn utf8ToUtf32(input: []const u8, out: []u32) UtfError!usize {
            var pos: usize = 0;
            var written: usize = 0;

            while (pos < input.len) {
                if (comptime use_simd) {
                    while (pos + 16 <= input.len and written + 16 <= out.len) {
                        const v: Vec16 = input[pos..][0..16].*;

                        if (@reduce(.Max, v) >= 0x80) break;

                        const wide: @Vector(16, u32) = v;
                        out[written..][0..16].* = wide;
                        pos += 16;
                        written += 16;
                    }

                    if (pos >= input.len) break;
                }

                const b0 = input[pos];

                if (b0 < 0x80) {
                    if (written >= out.len) return error.OutputTooSmall;

                    out[written] = b0;
                    written += 1;
                    pos += 1;
                } else if (b0 < 0xC2) {
                    return error.InvalidUtf8;
                } else if (b0 < 0xE0) {
                    if (pos + 1 >= input.len) return error.InvalidUtf8;

                    const b1 = input[pos + 1];

                    if ((b1 & 0xC0) != 0x80) return error.InvalidUtf8;
                    if (written >= out.len) return error.OutputTooSmall;

                    out[written] = (@as(u32, b0 & 0x1F) << 6) | @as(u32, b1 & 0x3F);
                    written += 1;
                    pos += 2;
                } else if (b0 < 0xF0) {
                    if (pos + 2 >= input.len) return error.InvalidUtf8;

                    const b1 = input[pos + 1];
                    const b2 = input[pos + 2];

                    if ((b1 & 0xC0) != 0x80 or (b2 & 0xC0) != 0x80) return error.InvalidUtf8;
                    if (b0 == 0xE0 and b1 < 0xA0) return error.InvalidUtf8;
                    if (b0 == 0xED and b1 >= 0xA0) return error.InvalidUtf8;
                    if (written >= out.len) return error.OutputTooSmall;

                    out[written] = (@as(u32, b0 & 0x0F) << 12) | (@as(u32, b1 & 0x3F) << 6) | @as(u32, b2 & 0x3F);
                    written += 1;
                    pos += 3;
                } else if (b0 <= 0xF4) {
                    if (pos + 3 >= input.len) return error.InvalidUtf8;

                    const b1 = input[pos + 1];
                    const b2 = input[pos + 2];
                    const b3 = input[pos + 3];

                    if ((b1 & 0xC0) != 0x80 or (b2 & 0xC0) != 0x80 or (b3 & 0xC0) != 0x80) return error.InvalidUtf8;
                    if (b0 == 0xF0 and b1 < 0x90) return error.InvalidUtf8;
                    if (b0 == 0xF4 and b1 >= 0x90) return error.InvalidUtf8;
                    if (written >= out.len) return error.OutputTooSmall;

                    out[written] = (@as(u32, b0 & 0x07) << 18) | (@as(u32, b1 & 0x3F) << 12) | (@as(u32, b2 & 0x3F) << 6) | @as(u32, b3 & 0x3F);
                    written += 1;
                    pos += 4;
                } else {
                    return error.InvalidUtf8;
                }
            }

            return written;
        }
        pub fn utf32ToUtf8(input: []const u32, out: []u8) UtfError!usize {
            var pos: usize = 0;
            var written: usize = 0;

            while (pos < input.len) {
                if (comptime use_simd) {
                    const mask_non_ascii: Vec4u32 = @splat(0xFFFFFF80);

                    while (pos + 4 <= input.len and written + 4 <= out.len) {
                        const v: Vec4u32 = input[pos..][0..4].*;

                        if (@reduce(.Or, v & mask_non_ascii) != 0) break;

                        const narrow: @Vector(4, u8) = @truncate(v);
                        out[written..][0..4].* = narrow;
                        pos += 4;
                        written += 4;
                    }

                    if (pos >= input.len) break;
                }

                const cp = input[pos];

                if (cp < 0x80) {
                    if (written >= out.len) return error.OutputTooSmall;

                    out[written] = @intCast(cp);
                    written += 1;
                } else if (cp < 0x800) {
                    if (written + 2 > out.len) return error.OutputTooSmall;

                    out[written] = @intCast(0xC0 | (cp >> 6));
                    out[written + 1] = @intCast(0x80 | (cp & 0x3F));
                    written += 2;
                } else if (cp < 0x10000) {
                    if (cp >= 0xD800 and cp <= 0xDFFF) return error.InvalidUtf32;
                    if (written + 3 > out.len) return error.OutputTooSmall;

                    out[written] = @intCast(0xE0 | (cp >> 12));
                    out[written + 1] = @intCast(0x80 | ((cp >> 6) & 0x3F));
                    out[written + 2] = @intCast(0x80 | (cp & 0x3F));
                    written += 3;
                } else if (cp <= 0x10FFFF) {
                    if (written + 4 > out.len) return error.OutputTooSmall;

                    out[written] = @intCast(0xF0 | (cp >> 18));
                    out[written + 1] = @intCast(0x80 | ((cp >> 12) & 0x3F));
                    out[written + 2] = @intCast(0x80 | ((cp >> 6) & 0x3F));
                    out[written + 3] = @intCast(0x80 | (cp & 0x3F));
                    written += 4;
                } else {
                    return error.InvalidUtf32;
                }

                pos += 1;
            }

            return written;
        }
    };
}
