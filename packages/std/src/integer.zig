const std = @import("std");

pub inline fn mulWide64(a: u64, b: u64) @import("zxc_abi").native.@"std:integer".Wide64 {
    const product: u128 = @as(u128, a) * @as(u128, b);

    return .{
        .hi = @truncate(product >> 64),
        .lo = @truncate(product),
    };
}

pub fn narrow(value: u64) error{IntegerOverflow}!u32 {
    return std.math.cast(u32, value) orelse error.IntegerOverflow;
}

pub fn narrowShort(value: u64) error{IntegerOverflow}!u16 {
    return std.math.cast(u16, value) orelse error.IntegerOverflow;
}

pub fn narrowByte(value: u64) error{IntegerOverflow}!u8 {
    return std.math.cast(u8, value) orelse error.IntegerOverflow;
}

pub fn narrowSigned(value: i64) error{IntegerOverflow}!u32 {
    return std.math.cast(u32, value) orelse error.IntegerOverflow;
}

pub fn parseHex(value: []const u8) std.fmt.ParseIntError!u64 {
    return std.fmt.parseInt(u64, value, 16);
}

pub fn parseDecimalU32(value: []const u8) ?u32 {
    return std.fmt.parseInt(u32, value, 10) catch null;
}

pub fn bitMask(index: u64) error{IntegerOverflow}!u64 {
    if (index >= @bitSizeOf(u64)) return error.IntegerOverflow;

    return @as(u64, 1) << @as(u6, @intCast(index));
}

pub fn andBits(left: u64, right: u64) u64 {
    return left & right;
}

pub fn orBits(left: u64, right: u64) u64 {
    return left | right;
}

pub fn xorBits(left: u64, right: u64) u64 {
    return left ^ right;
}

pub fn shiftLeft(value: u64, amount: u64) error{IntegerOverflow}!u64 {
    if (amount >= @bitSizeOf(u64)) return error.IntegerOverflow;

    return value << @as(u6, @intCast(amount));
}

pub fn shiftRight(value: u64, amount: u8) u64 {
    if (amount >= @bitSizeOf(u64)) return 0;

    return value >> @as(u6, @intCast(amount));
}

pub fn mix64(value: u64) u64 {
    var x = value;
    x ^= x >> 30;
    x *%= 0xbf58476d1ce4e5b9;
    x ^= x >> 27;
    x *%= 0x94d049bb133111eb;
    x ^= x >> 31;

    return x;
}

pub fn h2Tag(value: u64) u8 {
    return @intCast((value >> 57) | 0x80);
}

pub fn hash(value: u64) u64 {
    return std.hash.Wyhash.hash(0, std.mem.asBytes(&value));
}

pub fn hash32(value: u32) u64 {
    return std.hash.Wyhash.hash(0, std.mem.asBytes(&value));
}
