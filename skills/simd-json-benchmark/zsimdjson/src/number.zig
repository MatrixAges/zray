const std = @import("std");
const builtin = @import("builtin");
const tables = @import("number_tables.zig");

pub const NumberError = error{
    InvalidNumber,
    BigIntOverflow,
    IncorrectType,
};

pub const NumberValue = union(enum) {
    signed: i64,
    unsigned: u64,
    double: f64,
};

pub const is_structural_or_whitespace: [256]bool = blk: {
    var t: [256]bool = @splat(false);

    t[' '] = true;
    t['\t'] = true;
    t['\n'] = true;
    t['\r'] = true;
    t['{'] = true;
    t['}'] = true;
    t['['] = true;
    t[']'] = true;
    t[':'] = true;
    t[','] = true;

    break :blk t;
};

const Finisher = enum(u8) {
    success = 0,
    incorrect_type = 1,
    number_error = 2,
};

const integer_string_finisher: [256]Finisher = blk: {
    var t: [256]Finisher = @splat(.number_error);
    t[' '] = .success;
    t['\t'] = .success;
    t['\n'] = .success;
    t['\r'] = .success;
    t['{'] = .success;
    t['}'] = .success;
    t['['] = .success;
    t[']'] = .success;
    t[':'] = .success;
    t[','] = .success;
    t['.'] = .incorrect_type;
    t['e'] = .incorrect_type;
    t['E'] = .incorrect_type;

    break :blk t;
};

inline fn readU64LE(p: [*]const u8) u64 {
    return std.mem.littleToNative(u64, @as(*align(1) const u64, @ptrCast(p)).*);
}

inline fn readU32LE(p: [*]const u8) u32 {
    return std.mem.littleToNative(u32, @as(*align(1) const u32, @ptrCast(p)).*);
}

inline fn isMadeOfEightDigitsFast(p: [*]const u8) bool {
    if (comptime builtin.cpu.arch.endian() != .little) return false;

    const val = readU64LE(p);

    return (((val & 0xF0F0F0F0F0F0F0F0) |
        (((val +% 0x0606060606060606) & 0xF0F0F0F0F0F0F0F0) >> 4)) ==
        0x3333333333333333);
}

inline fn parseEightDigitsSwar(val: u64) u64 {
    var v = (val & 0x0F0F0F0F0F0F0F0F) *% 2561 >> 8;

    v = (v & 0x00FF00FF00FF00FF) *% 6553601 >> 16;

    return ((v & 0x0000FFFF0000FFFF) *% 42949672960001) >> 32;
}

inline fn parseEightDigitsUnrolled(p: [*]const u8) u64 {
    return parseEightDigitsSwar(readU64LE(p));
}

inline fn isMadeOfFourDigitsFast(p: [*]const u8) bool {
    if (comptime builtin.cpu.arch.endian() != .little) return false;

    const val = readU32LE(p);

    return (((val +% 0x46464646) | (val -% 0x30303030)) & 0x80808080) == 0;
}

inline fn parseFourDigitsUnrolled(p: [*]const u8) u64 {
    var val = readU32LE(p);
    val -%= 0x30303030;
    val = (val *% 10) +% (val >> 8);

    return (((val & 0x00FF00FF) *% 0x00640001) >> 16) & 0xFFFF;
}

inline fn markNonDigits(val: u64) u64 {
    return ((val +% 0x4646464646464646) | (val -% 0x3030303030303030)) & 0x8080808080808080;
}

inline fn parseDigit(c: u8, i: *u64) bool {
    const digit = c -% '0';

    if (digit > 9) return false;

    i.* = i.* *% 10 +% digit;

    return true;
}

inline fn parseIntegerDigitsFast(p_ptr: *[*]const u8) u64 {
    var p = p_ptr.*;

    if (comptime builtin.cpu.arch.endian() == .little) {
        const val = readU64LE(p);
        const non_digits = markNonDigits(val);

        if (non_digits != 0) {
            const digit_count: usize = @ctz(non_digits) / 8;

            if (digit_count == 0) return 0;

            p_ptr.* = p + digit_count;

            return parseEightDigitsSwar(val << @as(u6, @intCast(64 - 8 * digit_count)));
        }

        var i = parseEightDigitsUnrolled(p);
        p += 8;
        const swar_end = p + 8;

        while (@intFromPtr(p) < @intFromPtr(swar_end) and isMadeOfFourDigitsFast(p)) {
            i = i *% 10000 +% parseFourDigitsUnrolled(p);
            p += 4;
        }

        while (parseDigit(p[0], &i)) {
            p += 1;
        }

        p_ptr.* = p;

        return i;
    } else {
        var i: u64 = 0;

        while (parseDigit(p[0], &i)) {
            p += 1;
        }

        p_ptr.* = p;

        return i;
    }
}

inline fn parseFractionDigits(p_ptr: *[*]const u8, i: *u64) void {
    var p = p_ptr.*;

    while (isMadeOfEightDigitsFast(p)) {
        i.* = i.* *% 100000000 +% parseEightDigitsUnrolled(p);
        p += 8;
    }

    if (isMadeOfFourDigitsFast(p)) {
        i.* = i.* *% 10000 +% parseFourDigitsUnrolled(p);
        p += 4;
    }

    while (parseDigit(p[0], i)) {
        p += 1;
    }

    p_ptr.* = p;
}

inline fn toDouble(mantissa_in: u64, real_exponent: u64, negative: bool) f64 {
    var m = mantissa_in & ~(@as(u64, 1) << 52);
    m |= real_exponent << 52;
    m |= @as(u64, @intFromBool(negative)) << 63;

    return @bitCast(m);
}

pub inline fn computeFloat64(power: i64, i_in: u64, negative: bool) ?f64 {
    // Clinger fast path: exact conversion for -22 <= power <= 22 and i <= 2^53 - 1
    if (-22 <= power and power <= 22 and i_in <= 9007199254740991) {
        var d: f64 = @floatFromInt(i_in);

        if (power < 0) {
            d = d / tables.power_of_ten[@intCast(-power)];
        } else {
            d = d * tables.power_of_ten[@intCast(power)];
        }

        return if (negative) -d else d;
    }

    if (i_in == 0) {
        return if (negative) -0.0 else 0.0;
    }

    var i = i_in;
    const exponent: i64 = (((152170 + 65536) * power) >> 16) + 1024 + 63;
    var lz: i64 = @intCast(@clz(i));
    i <<= @as(u6, @intCast(lz));

    const index: usize = 2 * @as(usize, @intCast(power - tables.smallest_power));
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
    }

    const upperbit: u6 = @intCast(upper >> 63);
    var mantissa: u64 = upper >> (upperbit + 9);
    lz += @as(i64, @intCast(1 ^ @as(u64, upperbit)));

    var real_exponent: i64 = exponent - lz;

    if (real_exponent <= 0) {
        @branchHint(.unlikely);

        if (-real_exponent + 1 >= 64) {
            return if (negative) -0.0 else 0.0;
        }

        mantissa >>= @as(u6, @intCast(-real_exponent + 1));
        mantissa += mantissa & 1;
        mantissa >>= 1;
        const exp_bits: u64 = if (mantissa < (@as(u64, 1) << 52)) 0 else 1;

        return toDouble(mantissa, exp_bits, negative);
    }

    if (lower <= 1 and power >= -4 and power <= 23 and (mantissa & 3) == 1) {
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

fn parseFloatFallbackSlice(slice: []const u8) NumberError!f64 {
    const d = std.fmt.parseFloat(f64, slice) catch return error.InvalidNumber;

    if (!std.math.isFinite(d)) return error.InvalidNumber;

    return d;
}

inline fn significantDigits(start_digits: [*]const u8, digit_count: usize) usize {
    var p = start_digits;

    while (p[0] == '0' or p[0] == '.') {
        p += 1;
    }

    return digit_count - (@intFromPtr(p) - @intFromPtr(start_digits));
}

pub inline fn parseNumberWithEnd(src: [*]const u8) NumberError!struct { value: NumberValue, end: [*]const u8 } {
    const negative = src[0] == '-';
    var p = src + @intFromBool(negative);
    const start_digits = p;
    var i: u64 = 0;

    while (parseDigit(p[0], &i)) {
        p += 1;
    }

    var digit_count: usize = @intFromPtr(p) - @intFromPtr(start_digits);

    if (digit_count == 0 or (start_digits[0] == '0' and digit_count > 1)) {
        return error.InvalidNumber;
    }

    var exponent: i64 = 0;
    var is_float = false;

    if (p[0] == '.') {
        is_float = true;
        p += 1;
        const first_after_period = p;

        parseFractionDigits(&p, &i);

        const frac_len = @as(i64, @intCast(@intFromPtr(p) - @intFromPtr(first_after_period)));

        if (frac_len == 0) return error.InvalidNumber;

        exponent = -frac_len;
        digit_count = @intFromPtr(p) - @intFromPtr(start_digits);
    }

    if (p[0] == 'e' or p[0] == 'E') {
        is_float = true;
        p += 1;
        const neg_exp = p[0] == '-';

        if (neg_exp or p[0] == '+') {
            p += 1;
        }

        const start_exp = p;
        var exp_number: u64 = 0;

        while (parseDigit(p[0], &exp_number)) {
            p += 1;
        }

        if (p == start_exp) return error.InvalidNumber;

        if (@intFromPtr(p) - @intFromPtr(start_exp) > 18) {
            var se = start_exp;

            while (se[0] == '0') se += 1;

            if (@intFromPtr(p) - @intFromPtr(se) > 18) {
                exp_number = 999_999_999_999_999_999;
            }
        }

        exponent += if (neg_exp) -@as(i64, @intCast(exp_number)) else @as(i64, @intCast(exp_number));
    }

    if (!is_structural_or_whitespace[p[0]]) {
        return error.InvalidNumber;
    }

    if (is_float) {
        const total_len = @intFromPtr(p) - @intFromPtr(src);

        if (digit_count > 19 and significantDigits(start_digits, digit_count) > 19) {
            @branchHint(.unlikely);

            const d = try parseFloatFallbackSlice(src[0..total_len]);

            return .{ .value = .{ .double = d }, .end = p };
        }

        if (exponent < tables.smallest_power or exponent > tables.largest_power) {
            @branchHint(.unlikely);

            if (exponent < tables.smallest_power or i == 0) {
                return .{ .value = .{ .double = if (negative) -0.0 else 0.0 }, .end = p };
            }

            return error.InvalidNumber;
        }

        if (computeFloat64(exponent, i, negative)) |d| {
            return .{ .value = .{ .double = d }, .end = p };
        }

        const d = try parseFloatFallbackSlice(src[0..total_len]);

        return .{ .value = .{ .double = d }, .end = p };
    }

    const longest_digit_count: usize = if (negative) 19 else 20;

    if (digit_count > longest_digit_count) return error.BigIntOverflow;

    if (digit_count == longest_digit_count) {
        if (negative) {
            if (i > @as(u64, std.math.maxInt(i64)) + 1) return error.BigIntOverflow;

            return .{ .value = .{ .signed = @bitCast(~i +% 1) }, .end = p };
        } else if (src[0] != '1' or i <= @as(u64, std.math.maxInt(i64))) {
            return error.BigIntOverflow;
        }
    }

    if (i > @as(u64, std.math.maxInt(i64))) {
        return .{ .value = .{ .unsigned = i }, .end = p };
    }

    if (i == 0 and negative) {
        return .{ .value = .{ .double = -0.0 }, .end = p };
    }

    const signed_val: i64 = @bitCast(if (negative) (~i +% 1) else i);

    return .{ .value = .{ .signed = signed_val }, .end = p };
}

pub inline fn parseNumber(src: [*]const u8) NumberError!NumberValue {
    return (try parseNumberWithEnd(src)).value;
}

pub inline fn parseInt64(src: [*]const u8) NumberError!i64 {
    const negative = src[0] == '-';
    var p = src + @intFromBool(negative);
    const start_digits = p;
    const i = parseIntegerDigitsFast(&p);
    const digit_count = @intFromPtr(p) - @intFromPtr(start_digits);

    if (digit_count == 0 or digit_count > 19) return error.IncorrectType;
    if (start_digits[0] == '0' and digit_count > 1) return error.InvalidNumber;

    const fin = integer_string_finisher[p[0]];

    if (fin != .success) return if (fin == .incorrect_type) error.IncorrectType else error.InvalidNumber;
    if (i > @as(u64, std.math.maxInt(i64)) + @intFromBool(negative)) return error.IncorrectType;

    return @bitCast(if (negative) (~i +% 1) else i);
}

pub inline fn parseUint64(src: [*]const u8) NumberError!u64 {
    var p = src;
    const start_digits = p;
    const i = parseIntegerDigitsFast(&p);
    const digit_count = @intFromPtr(p) - @intFromPtr(start_digits);

    if (digit_count == 0 or digit_count > 20) return error.IncorrectType;
    if (start_digits[0] == '0' and digit_count > 1) return error.InvalidNumber;

    const fin = integer_string_finisher[p[0]];

    if (fin != .success) return if (fin == .incorrect_type) error.IncorrectType else error.InvalidNumber;

    if (digit_count == 20 and (src[0] != '1' or i <= @as(u64, std.math.maxInt(i64)))) {
        return error.IncorrectType;
    }

    return i;
}

pub inline fn parseDoubleWithEnd(src: [*]const u8) NumberError!struct { value: f64, end: [*]const u8 } {
    const negative = src[0] == '-';
    const start = src + @intFromBool(negative);
    var p = start;
    var i: u64 = 0;
    const ok_first = parseDigit(p[0], &i);

    if (!ok_first) return error.IncorrectType;

    p += 1;
    const leading_zero = (i == 0);

    while (parseDigit(p[0], &i)) {
        p += 1;
    }

    if (leading_zero and p != start + 1) return error.InvalidNumber;

    var exponent: i64 = 0;
    var overflow: bool = false;

    if (p[0] == '.') {
        @branchHint(.likely);

        p += 1;

        const start_dec = p;

        parseFractionDigits(&p, &i);

        if (p == start_dec) return error.InvalidNumber;

        exponent = -@as(i64, @intCast(@intFromPtr(p) - @intFromPtr(start_dec)));
        overflow = (@intFromPtr(p) - @intFromPtr(start) - 1) > 19;

        if (overflow and leading_zero) {
            @branchHint(.unlikely);

            var sd = start + 2;

            while (sd[0] == '0') sd += 1;

            overflow = (@intFromPtr(p) - @intFromPtr(sd)) > 19;
        }
    } else {
        overflow = (@intFromPtr(p) - @intFromPtr(start)) > 19;
    }

    if (p[0] == 'e' or p[0] == 'E') {
        p += 1;
        const exp_neg = p[0] == '-';

        if (exp_neg or p[0] == '+') p += 1;

        var exp_val: u64 = 0;
        const start_exp = p;

        while (parseDigit(p[0], &exp_val)) {
            p += 1;
        }

        if (p == start_exp) return error.InvalidNumber;

        overflow = overflow or ((@intFromPtr(p) - @intFromPtr(start_exp)) > 19);
        exponent +%= if (exp_neg) (0 -% @as(i64, @bitCast(exp_val))) else @as(i64, @bitCast(exp_val));
    }

    if (!is_structural_or_whitespace[p[0]]) return error.InvalidNumber;

    overflow = overflow or exponent < tables.smallest_power or exponent > tables.largest_power;

    if (!overflow) {
        @branchHint(.likely);

        if (computeFloat64(exponent, i, negative)) |d| {
            return .{ .value = d, .end = p };
        }
    }

    const d = try parseFloatFallbackSlice(src[0 .. @intFromPtr(p) - @intFromPtr(src)]);

    return .{ .value = d, .end = p };
}

pub inline fn parseDouble(src: [*]const u8) NumberError!f64 {
    return (try parseDoubleWithEnd(src)).value;
}

/// Bounds-safe float parser for unpadded slices (used by `value_dom` and `ondemand` near EOF).
pub fn parseF64Slice(input: []const u8, start: usize) NumberError!struct { value: f64, next: usize } {
    if (start >= input.len) return error.InvalidNumber;

    const rem = input.len - start;

    if (rem > 64) {
        const res = parseDoubleWithEnd(input.ptr + start) catch return error.InvalidNumber;

        return .{ .value = res.value, .next = @intFromPtr(res.end) - @intFromPtr(input.ptr) };
    }

    var buf: [128]u8 = @splat(' ');

    @memcpy(buf[0..rem], input[start..]);

    const res = parseDoubleWithEnd(&buf) catch return error.InvalidNumber;
    const consumed = @intFromPtr(res.end) - @intFromPtr(&buf);

    return .{ .value = res.value, .next = start + consumed };
}

/// Bounds-safe general number parser for unpadded slices.
pub fn parseNumberSlice(input: []const u8, start: usize) NumberError!struct { value: NumberValue, next: usize } {
    if (start >= input.len) return error.InvalidNumber;

    const rem = input.len - start;

    if (rem > 64) {
        const res = try parseNumberWithEnd(input.ptr + start);

        return .{ .value = res.value, .next = @intFromPtr(res.end) - @intFromPtr(input.ptr) };
    }

    var buf: [128]u8 = @splat(' ');

    @memcpy(buf[0..rem], input[start..]);

    const res = try parseNumberWithEnd(&buf);
    const consumed = @intFromPtr(res.end) - @intFromPtr(&buf);

    return .{ .value = res.value, .next = start + consumed };
}
