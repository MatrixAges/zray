const std = @import("std");
const tables = @import("dragonbox_tables.zig");

pub const Decimal64 = struct {
    significand: u64,
    exponent: i32,
};

pub const Decimal32 = struct {
    significand: u32,
    exponent: i32,
};

inline fn floorLog10Pow2(e: i32) i32 {
    return (e * 315653) >> 20;
}

inline fn floorLog2Pow10(e: i32) i32 {
    return (e * 1741647) >> 19;
}

inline fn floorLog10Pow2MinusLog10_4Over3(e: i32) i32 {
    return (e * 631305 - 261663) >> 21;
}

inline fn umul128(a: u64, b: u64) struct { hi: u64, lo: u64 } {
    const p: u128 = @as(u128, a) * @as(u128, b);

    return .{
        .hi = @truncate(p >> 64),
        .lo = @truncate(p),
    };
}

inline fn umul192Upper128(u: u64, cache: tables.Entry128) struct { hi: u64, lo: u64 } {
    var r: u128 = @as(u128, u) * @as(u128, cache.hi);
    const low_hi: u64 = @truncate((@as(u128, u) * @as(u128, cache.lo)) >> 64);
    r +%= low_hi;

    return .{
        .hi = @truncate(r >> 64),
        .lo = @truncate(r),
    };
}

inline fn umul192Lower128(two_f: u64, cache: tables.Entry128) struct { hi: u64, lo: u64 } {
    const high: u64 = two_f *% cache.hi;
    const hl: u128 = @as(u128, two_f) * @as(u128, cache.lo);

    return .{
        .hi = high +% @as(u64, @truncate(hl >> 64)),
        .lo = @truncate(hl),
    };
}

inline fn umul96Upper64(x: u32, y: u64) u64 {
    return @truncate(((@as(u128, x) << 32) * @as(u128, y)) >> 64);
}

inline fn umul96Lower64(x: u32, y: u64) u64 {
    return @as(u64, x) *% y;
}

inline fn isRightEndpointIntegerShorter64(e: i32) bool {
    return e >= 0 and e <= 3;
}

inline fn isLeftEndpointIntegerShorter64(e: i32) bool {
    return e >= 2 and e <= 56;
}

inline fn isRightEndpointIntegerShorter32(e: i32) bool {
    return e >= 0 and e <= 3;
}

inline fn isLeftEndpointIntegerShorter32(e: i32) bool {
    return e >= 2 and e <= 27;
}

pub fn toDecimal64(two_fc_in: u64, exponent_bits: i32, has_even_significand: bool) Decimal64 {
    const kappa: i32 = 2;
    const big_divisor: u32 = 1000;
    const small_divisor: u32 = 100;
    var two_fc = two_fc_in;
    var binary_exponent: i32 = undefined;

    if (exponent_bits != 0) {
        binary_exponent = exponent_bits - 1023 - 52;

        if (two_fc == 0) {
            const minus_k = floorLog10Pow2MinusLog10_4Over3(binary_exponent);
            const beta: u6 = @intCast(binary_exponent + floorLog2Pow10(-minus_k));
            const cache = tables.binary64_cache[@intCast(-minus_k - tables.binary64_min_k)];
            var xi = (cache.hi - (cache.hi >> 54)) >> @intCast(11 - @as(u7, beta));
            var zi = (cache.hi + (cache.hi >> 53)) >> @intCast(11 - @as(u7, beta));

            if (!isRightEndpointIntegerShorter64(binary_exponent)) {
                zi -= 1;
            }

            if (!isLeftEndpointIntegerShorter64(binary_exponent)) {
                xi += 1;
            }

            // Divide by 10 via 64-bit magic multiplier (exact for zi <= 4.6e18): ceil(2^64/10) = 1844674407370955162
            var sig: u64 = @truncate((@as(u128, zi) * @as(u128, 1844674407370955162)) >> 64);

            if (sig * 10 >= xi) {
                return .{ .significand = sig, .exponent = minus_k + 1 };
            }

            sig = ((cache.hi >> @intCast(10 - @as(u7, beta))) + 1) / 2;

            if ((sig & 1) != 0 and binary_exponent >= -77 and binary_exponent <= -54) {
                sig -= 1;
            } else if (sig < xi) {
                sig += 1;
            }

            return .{ .significand = sig, .exponent = minus_k };
        }

        two_fc |= @as(u64, 1) << 53;
    } else {
        binary_exponent = -1022 - 52;
    }

    const minus_k = floorLog10Pow2(binary_exponent) - kappa;
    const cache = tables.binary64_cache[@intCast(-minus_k - tables.binary64_min_k)];
    const beta: u6 = @intCast(binary_exponent + floorLog2Pow10(-minus_k));
    const deltai: u32 = @truncate(cache.hi >> @intCast(63 - @as(u7, beta)));
    const z_res = umul192Upper128((two_fc | 1) << beta, cache);
    var sig: u64 = z_res.hi / big_divisor;
    var r: u32 = @truncate(z_res.hi - @as(u64, big_divisor) * sig);
    const z_is_int = (z_res.lo == 0);
    var fell_through = false;

    if (r < deltai) {
        if ((r | @intFromBool(!z_is_int) | @intFromBool(has_even_significand)) == 0) {
            sig -= 1;
            r = big_divisor;
            fell_through = true;
        }
    } else if (r > deltai) {
        fell_through = true;
    } else {
        const x_res = umul192Lower128(two_fc - 1, cache);
        const x_parity = ((x_res.hi >> @intCast(64 - @as(u7, beta))) & 1) != 0;
        const x_is_int = (((x_res.hi << beta) | (x_res.lo >> @intCast(64 - @as(u7, beta)))) == 0);

        if (!(x_parity or (x_is_int and has_even_significand))) {
            fell_through = true;
        }
    }

    if (!fell_through) {
        return .{ .significand = sig, .exponent = minus_k + kappa + 1 };
    }

    sig *= 10;

    var dist: u32 = r -% (deltai / 2) +% (small_divisor / 2);
    const approx_y_parity = ((dist ^ (small_divisor / 2)) & 1) != 0;
    // check_divisibility_and_divide_by_pow10<2> for u32: magic=656, shift=16
    const prod: u32 = dist *% 656;
    const divisible = (prod & 0xFFFF) < 656;
    dist = prod >> 16;
    sig += dist;

    if (divisible) {
        const y_res = umul192Lower128(two_fc, cache);
        const y_parity = ((y_res.hi >> @intCast(64 - @as(u7, beta))) & 1) != 0;
        const y_is_int = (((y_res.hi << beta) | (y_res.lo >> @intCast(64 - @as(u7, beta)))) == 0);

        if (y_parity != approx_y_parity) {
            sig -= 1;
        } else if (((sig & 1) != 0) and y_is_int) {
            sig -= 1;
        }
    }

    return .{ .significand = sig, .exponent = minus_k + kappa };
}

pub fn toDecimal32(two_fc_in: u32, exponent_bits: i32, has_even_significand: bool) Decimal32 {
    const kappa: i32 = 1;
    const big_divisor: u32 = 100;
    const small_divisor: u32 = 10;
    var two_fc = two_fc_in;
    var binary_exponent: i32 = undefined;

    if (exponent_bits != 0) {
        binary_exponent = exponent_bits - 127 - 23;

        if (two_fc == 0) {
            const minus_k = floorLog10Pow2MinusLog10_4Over3(binary_exponent);
            const beta: u6 = @intCast(binary_exponent + floorLog2Pow10(-minus_k));
            const cache = tables.binary32_cache[@intCast(-minus_k - tables.binary32_min_k)];
            var xi: u32 = @truncate((cache - (cache >> 25)) >> @intCast(40 - @as(u7, beta)));
            var zi: u32 = @truncate((cache + (cache >> 24)) >> @intCast(40 - @as(u7, beta)));

            if (!isRightEndpointIntegerShorter32(binary_exponent)) {
                zi -= 1;
            }

            if (!isLeftEndpointIntegerShorter32(binary_exponent)) {
                xi += 1;
            }

            var sig: u32 = @truncate((@as(u64, zi) * 429496730) >> 32);

            if (sig * 10 >= xi) {
                return .{ .significand = sig, .exponent = minus_k + 1 };
            }

            sig = @truncate(((cache >> @intCast(39 - @as(u7, beta))) + 1) / 2);

            if ((sig & 1) != 0 and binary_exponent >= -35 and binary_exponent <= -25) {
                sig -= 1;
            } else if (sig < xi) {
                sig += 1;
            }

            return .{ .significand = sig, .exponent = minus_k };
        }

        two_fc |= @as(u32, 1) << 24;
    } else {
        binary_exponent = -126 - 23;
    }

    const minus_k = floorLog10Pow2(binary_exponent) - kappa;
    const cache = tables.binary32_cache[@intCast(-minus_k - tables.binary32_min_k)];
    const beta: u6 = @intCast(binary_exponent + floorLog2Pow10(-minus_k));
    const deltai: u32 = @truncate(cache >> @intCast(63 - @as(u7, beta)));
    const z_res = umul96Upper64((two_fc | 1) << @intCast(beta), cache);
    const z_int: u32 = @truncate(z_res >> 32);
    const z_is_int: bool = (@as(u32, @truncate(z_res)) == 0);
    var sig: u32 = z_int / big_divisor;
    var r: u32 = z_int - big_divisor * sig;
    var fell_through = false;

    if (r < deltai) {
        if ((r | @intFromBool(!z_is_int) | @intFromBool(has_even_significand)) == 0) {
            sig -= 1;
            r = big_divisor;
            fell_through = true;
        }
    } else if (r > deltai) {
        fell_through = true;
    } else {
        const x_res = umul96Lower64(two_fc - 1, cache);
        const x_parity = ((x_res >> @intCast(64 - @as(u7, beta))) & 1) != 0;
        const x_is_int = (@as(u32, @truncate(x_res >> @intCast(32 - @as(u7, beta)))) == 0);

        if (!(x_parity or (x_is_int and has_even_significand))) {
            fell_through = true;
        }
    }

    if (!fell_through) {
        return .{ .significand = sig, .exponent = minus_k + kappa + 1 };
    }

    sig *= 10;

    var dist: u32 = r -% (deltai / 2) +% (small_divisor / 2);
    const approx_y_parity = ((dist ^ (small_divisor / 2)) & 1) != 0;
    // check_divisibility_and_divide_by_pow10<1> for u32: magic=6554, shift=16
    const prod: u32 = dist *% 6554;
    const divisible = (prod & 0xFFFF) < 6554;
    dist = prod >> 16;
    sig += dist;

    if (divisible) {
        const y_res = umul96Lower64(two_fc, cache);
        const y_parity = ((y_res >> @intCast(64 - @as(u7, beta))) & 1) != 0;
        const y_is_int = (@as(u32, @truncate(y_res >> @intCast(32 - @as(u7, beta)))) == 0);

        if (y_parity != approx_y_parity) {
            sig -= 1;
        } else if (((sig & 1) != 0) and y_is_int) {
            sig -= 1;
        }
    }

    return .{ .significand = sig, .exponent = minus_k + kappa };
}

inline fn write2Digits(n: usize, out: [*]u8) void {
    const idx = n * 2;
    out[0] = tables.digits100[idx];
    out[1] = tables.digits100[idx + 1];
}

inline fn writeHeadChars(n: usize, out: [*]u8) void {
    const idx = n * 2;
    const c = tables.digits100[idx];
    out[0] = if (n >= 10) c else tables.digits100[idx + 1];
    out[1] = '.';
}

inline fn print9Digits(s32: u32, exponent: *i32, buf_ptr: *[*]u8) void {
    var buffer = buf_ptr.*;

    if (s32 >= 100_000_000) {
        var prod: u64 = (@as(u64, s32) * 1441151882) >> 25;

        writeHeadChars(@intCast(prod >> 32), buffer);

        prod = (prod & 0xffffffff) * 100;

        write2Digits(@intCast(prod >> 32), buffer + 2);

        prod = (prod & 0xffffffff) * 100;

        write2Digits(@intCast(prod >> 32), buffer + 4);

        prod = (prod & 0xffffffff) * 100;

        write2Digits(@intCast(prod >> 32), buffer + 6);

        prod = (prod & 0xffffffff) * 100;

        write2Digits(@intCast(prod >> 32), buffer + 8);

        exponent.* += 8;
        buffer += 10;
    } else if (s32 >= 1_000_000) {
        var prod: u64 = (@as(u64, s32) * 281474978) >> 16;
        const head: usize = @intCast(prod >> 32);

        exponent.* += (6 + @as(i32, @intFromBool(head >= 10)));

        writeHeadChars(head, buffer);

        buffer[2] = tables.digits100[head * 2 + 1];

        if ((prod & 0xffffffff) <= (1 << 32) / 1_000_000) {
            buffer += 1 + @as(usize, @intFromBool(head >= 10 and buffer[2] > '0')) * 2;
        } else {
            buffer += @intFromBool(head >= 10);
            prod = (prod & 0xffffffff) * 100;

            write2Digits(@intCast(prod >> 32), buffer + 2);

            if ((prod & 0xffffffff) <= (1 << 32) / 10_000) {
                buffer += 3 + @as(usize, @intFromBool(buffer[3] > '0'));
            } else {
                prod = (prod & 0xffffffff) * 100;

                write2Digits(@intCast(prod >> 32), buffer + 4);

                if ((prod & 0xffffffff) <= (1 << 32) / 100) {
                    buffer += 5 + @as(usize, @intFromBool(buffer[5] > '0'));
                } else {
                    prod = (prod & 0xffffffff) * 100;

                    write2Digits(@intCast(prod >> 32), buffer + 6);

                    buffer += 7 + @as(usize, @intFromBool(buffer[7] > '0'));
                }
            }
        }
    } else if (s32 >= 10_000) {
        var prod: u64 = @as(u64, s32) * 429497;
        const head: usize = @intCast(prod >> 32);

        exponent.* += (4 + @as(i32, @intFromBool(head >= 10)));

        writeHeadChars(head, buffer);

        buffer[2] = tables.digits100[head * 2 + 1];

        if ((prod & 0xffffffff) <= (1 << 32) / 10_000) {
            buffer += 1 + @as(usize, @intFromBool(head >= 10 and buffer[2] > '0')) * 2;
        } else {
            buffer += @intFromBool(head >= 10);
            prod = (prod & 0xffffffff) * 100;

            write2Digits(@intCast(prod >> 32), buffer + 2);

            if ((prod & 0xffffffff) <= (1 << 32) / 100) {
                buffer += 3 + @as(usize, @intFromBool(buffer[3] > '0'));
            } else {
                prod = (prod & 0xffffffff) * 100;

                write2Digits(@intCast(prod >> 32), buffer + 4);

                buffer += 5 + @as(usize, @intFromBool(buffer[5] > '0'));
            }
        }
    } else if (s32 >= 100) {
        var prod: u64 = @as(u64, s32) * 42949673;
        const head: usize = @intCast(prod >> 32);
        exponent.* += (2 + @as(i32, @intFromBool(head >= 10)));

        writeHeadChars(head, buffer);

        buffer[2] = tables.digits100[head * 2 + 1];

        if ((prod & 0xffffffff) <= (1 << 32) / 100) {
            buffer += 1 + @as(usize, @intFromBool(head >= 10 and buffer[2] > '0')) * 2;
        } else {
            buffer += @intFromBool(head >= 10);
            prod = (prod & 0xffffffff) * 100;

            write2Digits(@intCast(prod >> 32), buffer + 2);

            buffer += 3 + @as(usize, @intFromBool(buffer[3] > '0'));
        }
    } else {
        exponent.* += @intFromBool(s32 >= 10);

        const idx: usize = @intCast(s32);

        writeHeadChars(idx, buffer);

        buffer[2] = tables.digits100[idx * 2 + 1];
        buffer += 1 + @as(usize, @intFromBool(s32 >= 10 and buffer[2] > '0')) * 2;
    }

    buf_ptr.* = buffer;
}

/// Formats IEEE-754 `f64` using Jeon Dragonbox exact shortest round-trip representation (e.g. `1.5E0`).
/// Caller buffer must have >= 32 bytes. Returns written slice.
pub fn f64ToChars(val: f64, out: []u8) []const u8 {
    const bits: u64 = @bitCast(val);
    const exp_bits: i32 = @intCast((bits >> 52) & 0x7FF);
    const sig_bits: u64 = bits & 0x000F_FFFF_FFFF_FFFF;
    const is_neg = (bits >> 63) != 0;
    var ptr: [*]u8 = out.ptr;

    if (exp_bits == 0x7FF) {
        if (sig_bits == 0) {
            if (is_neg) {
                ptr[0] = '-';
                ptr += 1;
            }

            @memcpy(ptr[0..8], "Infinity");

            ptr += 8;
        } else {
            @memcpy(ptr[0..3], "NaN");

            ptr += 3;
        }

        return out[0 .. @intFromPtr(ptr) - @intFromPtr(out.ptr)];
    }

    if (is_neg) {
        ptr[0] = '-';
        ptr += 1;
    }

    if (exp_bits == 0 and sig_bits == 0) {
        @memcpy(ptr[0..3], "0E0");

        ptr += 3;

        return out[0 .. @intFromPtr(ptr) - @intFromPtr(out.ptr)];
    }

    const dec = toDecimal64(sig_bits << 1, exp_bits, (sig_bits & 1) == 0);
    var exponent = dec.exponent;
    var first_block: u32 = undefined;
    var second_block: u32 = 0;
    var no_second = true;

    if (dec.significand >= 100_000_000) {
        first_block = @intCast(dec.significand / 100_000_000);
        second_block = @intCast(dec.significand - @as(u64, first_block) * 100_000_000);
        exponent += 8;
        no_second = (second_block == 0);
    } else {
        first_block = @intCast(dec.significand);
    }

    if (no_second) {
        print9Digits(first_block, &exponent, &ptr);
    } else {
        if (first_block >= 100_000_000) {
            var prod: u64 = (@as(u64, first_block) * 1441151882) >> 25;

            writeHeadChars(@intCast(prod >> 32), ptr);

            prod = (prod & 0xffffffff) * 100;

            write2Digits(@intCast(prod >> 32), ptr + 2);

            prod = (prod & 0xffffffff) * 100;

            write2Digits(@intCast(prod >> 32), ptr + 4);

            prod = (prod & 0xffffffff) * 100;

            write2Digits(@intCast(prod >> 32), ptr + 6);

            prod = (prod & 0xffffffff) * 100;

            write2Digits(@intCast(prod >> 32), ptr + 8);

            prod = ((@as(u64, second_block) * 281474978) >> 16) + 1;

            write2Digits(@intCast(prod >> 32), ptr + 10);

            prod = (prod & 0xffffffff) * 100;

            write2Digits(@intCast(prod >> 32), ptr + 12);

            prod = (prod & 0xffffffff) * 100;

            write2Digits(@intCast(prod >> 32), ptr + 14);

            prod = (prod & 0xffffffff) * 100;

            write2Digits(@intCast(prod >> 32), ptr + 16);

            exponent += 8;
            ptr += 18;
        } else {
            if (first_block >= 1_000_000) {
                var prod: u64 = (@as(u64, first_block) * 281474978) >> 16;
                const head: usize = @intCast(prod >> 32);

                writeHeadChars(head, ptr);

                ptr[2] = tables.digits100[head * 2 + 1];
                exponent += (6 + @as(i32, @intFromBool(head >= 10)));
                ptr += @intFromBool(head >= 10);
                prod = (prod & 0xffffffff) * 100;

                write2Digits(@intCast(prod >> 32), ptr + 2);

                prod = (prod & 0xffffffff) * 100;

                write2Digits(@intCast(prod >> 32), ptr + 4);

                prod = (prod & 0xffffffff) * 100;

                write2Digits(@intCast(prod >> 32), ptr + 6);

                ptr += 8;
            } else if (first_block >= 10_000) {
                var prod: u64 = @as(u64, first_block) * 429497;
                const head: usize = @intCast(prod >> 32);

                writeHeadChars(head, ptr);

                ptr[2] = tables.digits100[head * 2 + 1];
                exponent += (4 + @as(i32, @intFromBool(head >= 10)));
                ptr += @intFromBool(head >= 10);
                prod = (prod & 0xffffffff) * 100;

                write2Digits(@intCast(prod >> 32), ptr + 2);

                prod = (prod & 0xffffffff) * 100;

                write2Digits(@intCast(prod >> 32), ptr + 4);

                ptr += 6;
            } else if (first_block >= 100) {
                var prod: u64 = @as(u64, first_block) * 42949673;
                const head: usize = @intCast(prod >> 32);

                writeHeadChars(head, ptr);

                ptr[2] = tables.digits100[head * 2 + 1];
                exponent += (2 + @as(i32, @intFromBool(head >= 10)));
                ptr += @intFromBool(head >= 10);
                prod = (prod & 0xffffffff) * 100;

                write2Digits(@intCast(prod >> 32), ptr + 2);

                ptr += 4;
            } else {
                const idx: usize = @intCast(first_block);

                writeHeadChars(idx, ptr);

                ptr[2] = tables.digits100[idx * 2 + 1];
                exponent += @intFromBool(first_block >= 10);
                ptr += 2 + @as(usize, @intFromBool(first_block >= 10));
            }

            var prod: u64 = ((@as(u64, second_block) * 281474978) >> 16) + 1;

            write2Digits(@intCast(prod >> 32), ptr);

            if ((prod & 0xffffffff) <= (1 << 32) / 1_000_000) {
                ptr += 1 + @as(usize, @intFromBool(ptr[1] > '0'));
            } else {
                prod = (prod & 0xffffffff) * 100;

                write2Digits(@intCast(prod >> 32), ptr + 2);

                if ((prod & 0xffffffff) <= (1 << 32) / 10_000) {
                    ptr += 3 + @as(usize, @intFromBool(ptr[3] > '0'));
                } else {
                    prod = (prod & 0xffffffff) * 100;

                    write2Digits(@intCast(prod >> 32), ptr + 4);

                    if ((prod & 0xffffffff) <= (1 << 32) / 100) {
                        ptr += 5 + @as(usize, @intFromBool(ptr[5] > '0'));
                    } else {
                        prod = (prod & 0xffffffff) * 100;

                        write2Digits(@intCast(prod >> 32), ptr + 6);

                        ptr += 7 + @as(usize, @intFromBool(ptr[7] > '0'));
                    }
                }
            }
        }
    }

    if (exponent < 0) {
        ptr[0] = 'E';
        ptr[1] = '-';
        ptr += 2;
        exponent = -exponent;
    } else {
        ptr[0] = 'E';
        ptr += 1;
    }

    if (exponent >= 100) {
        const d1: usize = @intCast((@as(u32, @intCast(exponent)) * 6554) >> 16);
        const d2: u8 = @intCast(@as(u32, @intCast(exponent)) - 10 * @as(u32, @intCast(d1)));

        write2Digits(d1, ptr);

        ptr[2] = '0' | d2;
        ptr += 3;
    } else if (exponent >= 10) {
        write2Digits(@intCast(exponent), ptr);

        ptr += 2;
    } else {
        ptr[0] = '0' | @as(u8, @intCast(exponent));
        ptr += 1;
    }

    return out[0 .. @intFromPtr(ptr) - @intFromPtr(out.ptr)];
}

pub fn f32ToChars(val: f32, out: []u8) []const u8 {
    const bits: u32 = @bitCast(val);
    const exp_bits: i32 = @intCast((bits >> 23) & 0xFF);
    const sig_bits: u32 = bits & 0x007F_FFFF;
    const is_neg = (bits >> 31) != 0;
    var ptr: [*]u8 = out.ptr;

    if (exp_bits == 0xFF) {
        if (sig_bits == 0) {
            if (is_neg) {
                ptr[0] = '-';
                ptr += 1;
            }

            @memcpy(ptr[0..8], "Infinity");

            ptr += 8;
        } else {
            @memcpy(ptr[0..3], "NaN");

            ptr += 3;
        }

        return out[0 .. @intFromPtr(ptr) - @intFromPtr(out.ptr)];
    }

    if (is_neg) {
        ptr[0] = '-';
        ptr += 1;
    }

    if (exp_bits == 0 and sig_bits == 0) {
        @memcpy(ptr[0..3], "0E0");

        ptr += 3;

        return out[0 .. @intFromPtr(ptr) - @intFromPtr(out.ptr)];
    }

    const dec = toDecimal32(sig_bits << 1, exp_bits, (sig_bits & 1) == 0);
    var exponent = dec.exponent;

    print9Digits(dec.significand, &exponent, &ptr);

    if (exponent < 0) {
        ptr[0] = 'E';
        ptr[1] = '-';
        ptr += 2;
        exponent = -exponent;
    } else {
        ptr[0] = 'E';
        ptr += 1;
    }

    if (exponent >= 10) {
        write2Digits(@intCast(exponent), ptr);

        ptr += 2;
    } else {
        ptr[0] = '0' | @as(u8, @intCast(exponent));
        ptr += 1;
    }

    return out[0 .. @intFromPtr(ptr) - @intFromPtr(out.ptr)];
}
