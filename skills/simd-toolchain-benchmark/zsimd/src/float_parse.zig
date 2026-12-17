const std = @import("std");
const tables = @import("float_tables.zig");
pub const ParseFloatError = error{InvalidFloat};

inline fn isDigit(c: u8) bool {
    return c -% '0' <= 9;
}

inline fn parseEightDigits(ptr: [*]const u8) u64 {
    const val = std.mem.readInt(u64, ptr[0..8], .little);
    var v = (val & 0x0F0F_0F0F_0F0F_0F0F) *% 2561 >> 8;

    v = (v & 0x00FF_00FF_00FF_00FF) *% 6553601 >> 16;

    return ((v & 0x0000_FFFF_0000_FFFF) *% 42949672960001) >> 32;
}

inline fn isEightDigits(ptr: [*]const u8) bool {
    const val = std.mem.readInt(u64, ptr[0..8], .little);

    return (((val +% 0x4646_4646_4646_4646) | (val -% 0x3030_3030_3030_3030)) & 0x8080_8080_8080_8080) == 0;
}

inline fn toDouble(mantissa: u64, real_exponent: u64, negative: bool) f64 {
    var val = mantissa;
    val |= real_exponent << 52;
    val |= @as(u64, @intFromBool(negative)) << 63;

    return @bitCast(val);
}

inline fn eiselLemire64(mantissa_in: u64, exp10: i64, negative: bool) ?f64 {
    if (mantissa_in == 0 or exp10 < tables.smallest_power or exp10 > tables.largest_power) return null;

    var i = mantissa_in;
    const exponent: i64 = (((152170 + 65536) * exp10) >> 16) + 1024 + 63;
    var lz: i64 = @intCast(@clz(i));
    i <<= @as(u6, @intCast(lz));
    const index: usize = 2 * @as(usize, @intCast(exp10 - tables.smallest_power));
    const p1: u128 = @as(u128, i) * @as(u128, tables.power_of_five_128[index]);
    var lower: u64 = @truncate(p1);
    var upper: u64 = @truncate(p1 >> 64);

    if ((upper & 0x1FF) == 0x1FF) {
        @branchHint(.unlikely);

        const p2: u128 = @as(u128, i) * @as(u128, tables.power_of_five_128[index + 1]);
        const p2_high: u64 = @truncate(p2 >> 64);
        const sum_low, const carry = @addWithOverflow(lower, p2_high);
        lower = sum_low;
        upper +%= carry;

        if (lower == std.math.maxInt(u64) and (upper & 0x1FF) == 0x1FF) {
            return null;
        }
    }

    const upperbit: u6 = @intCast(upper >> 63);
    var mantissa: u64 = upper >> (upperbit + 9);
    lz += @as(i64, @intCast(1 ^ @as(u64, upperbit)));

    var real_exponent: i64 = exponent - lz;

    if (real_exponent <= 0) return null;

    if (lower <= 1 and exp10 >= -4 and exp10 <= 23 and (mantissa & 3) == 1) {
        @branchHint(.unlikely);

        if ((mantissa << (upperbit + 9)) == upper) {
            mantissa &= ~@as(u64, 1);
        }
    }

    mantissa += mantissa & 1;
    mantissa >>= 1;

    if (mantissa >= (@as(u64, 1) << 53)) {
        mantissa = @as(u64, 1) << 52;
        real_exponent += 1;
    }

    mantissa &= ~(@as(u64, 1) << 52);

    if (real_exponent > 2046) {
        @branchHint(.unlikely);

        return null;
    }

    return toDouble(mantissa, @intCast(real_exponent), negative);
}

const ParsedDecimal = struct {
    negative: bool,
    mantissa: u64,
    exponent: i64,
    truncated: bool,
};

fn scanDecimal(slice: []const u8) ParseFloatError!ParsedDecimal {
    if (slice.len == 0) return error.InvalidFloat;

    var i: usize = 0;
    var negative = false;

    if (slice[i] == '-') {
        negative = true;
        i += 1;

        if (i >= slice.len) return error.InvalidFloat;
    }

    // Fast 8-digit integer / fractional accumulation matching fast_float semantics
    var mantissa: u64 = 0;
    var digits: usize = 0;
    var truncated = false;
    const int_start = i;

    while (i + 8 <= slice.len and isEightDigits(slice.ptr + i)) {
        if (digits <= 11) {
            const chunk = parseEightDigits(slice.ptr + i);

            mantissa = mantissa * 100_000_000 + chunk;

            if (mantissa != 0) digits += 8;
        } else {
            truncated = true;
        }

        i += 8;
    }

    while (i < slice.len and isDigit(slice[i])) {
        if (digits < 19) {
            mantissa = mantissa * 10 + (slice[i] - '0');

            if (mantissa != 0) digits += 1;
        } else {
            truncated = true;
        }

        i += 1;
    }

    const int_digits = i - int_start;
    var frac_digits: usize = 0;
    var exponent: i64 = 0;

    if (i < slice.len and slice[i] == '.') {
        i += 1;
        const frac_start = i;

        while (i + 8 <= slice.len and isEightDigits(slice.ptr + i)) {
            if (digits <= 11) {
                const chunk = parseEightDigits(slice.ptr + i);

                mantissa = mantissa * 100_000_000 + chunk;

                if (mantissa != 0) digits += 8;

                exponent -= 8;
            } else {
                truncated = true;
            }

            i += 8;
        }

        while (i < slice.len and isDigit(slice[i])) {
            if (digits < 19) {
                mantissa = mantissa * 10 + (slice[i] - '0');

                if (mantissa != 0) digits += 1;

                exponent -= 1;
            } else {
                truncated = true;
            }

            i += 1;
        }

        frac_digits = i - frac_start;
    }

    if (int_digits == 0 and frac_digits == 0) return error.InvalidFloat;

    if (i < slice.len and (slice[i] == 'e' or slice[i] == 'E')) {
        i += 1;

        if (i >= slice.len) return error.InvalidFloat;

        var exp_neg = false;

        if (slice[i] == '-') {
            exp_neg = true;
            i += 1;
        } else if (slice[i] == '+') {
            i += 1;
        }

        if (i >= slice.len or !isDigit(slice[i])) return error.InvalidFloat;

        var exp_val: i64 = 0;

        while (i < slice.len and isDigit(slice[i])) {
            if (exp_val < 100_000) exp_val = exp_val * 10 + (slice[i] - '0');

            i += 1;
        }

        exponent += if (exp_neg) -exp_val else exp_val;
    }

    if (i != slice.len) return error.InvalidFloat;

    return .{
        .negative = negative,
        .mantissa = mantissa,
        .exponent = exponent,
        .truncated = truncated,
    };
}

/// Parses a finite/overflow IEEE-754 `f64` matching `fast_float::from_chars` decimal semantics.
pub fn parseF64(slice: []const u8) ParseFloatError!f64 {
    const d = try scanDecimal(slice);

    if (d.mantissa == 0) return if (d.negative) -0.0 else 0.0;

    if (!d.truncated) {
        // Clinger exact f64 fast path
        if (d.exponent >= 0 and d.exponent <= 22 and d.mantissa <= (@as(u64, 1) << 53) - 1) {
            var val: f64 = @floatFromInt(d.mantissa);
            val *= tables.power_of_ten[@intCast(d.exponent)];

            return if (d.negative) -val else val;
        }

        if (d.exponent < 0 and d.exponent >= -22 and d.mantissa <= (@as(u64, 1) << 53) - 1) {
            var val: f64 = @floatFromInt(d.mantissa);
            val /= tables.power_of_ten[@intCast(-d.exponent)];

            return if (d.negative) -val else val;
        }

        if (eiselLemire64(d.mantissa, d.exponent, d.negative)) |v| return v;
    }

    // Overflow / underflow / exact tie fallback via std.fmt.parseFloat (already validated grammar: no underscores/hex/+)
    const v = std.fmt.parseFloat(f64, slice) catch return error.InvalidFloat;

    if (!std.math.isFinite(v) or v == 0.0) return error.InvalidFloat;

    return v;
}

pub fn parseF32(slice: []const u8) ParseFloatError!f32 {
    const d = try scanDecimal(slice);

    if (d.mantissa == 0) return if (d.negative) -0.0 else 0.0;

    if (!d.truncated) {
        // Exact fast path when exact in f64 without double rounding, otherwise use std.fmt.parseFloat(f32)
        if (d.exponent >= -10 and d.exponent <= 10 and d.mantissa <= (@as(u64, 1) << 24) - 1) {
            var v: f32 = @floatFromInt(d.mantissa);

            if (d.exponent >= 0) {
                v *= @as(f32, @floatCast(tables.power_of_ten[@intCast(d.exponent)]));
            } else {
                v /= @as(f32, @floatCast(tables.power_of_ten[@intCast(-d.exponent)]));
            }

            return if (d.negative) -v else v;
        }
    }

    const v = std.fmt.parseFloat(f32, slice) catch return error.InvalidFloat;

    if (!std.math.isFinite(v) or v == 0.0) return error.InvalidFloat;

    return v;
}
