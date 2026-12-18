const std = @import("std");

pub inline fn bits(value: f64) u64 {
    return @bitCast(value);
}

pub inline fn fromBits(value: u64) f64 {
    return @bitCast(value);
}

pub inline fn bits32(value: f32) u32 {
    return @bitCast(value);
}

pub inline fn fromBits32(value: u32) f32 {
    return @bitCast(value);
}

pub inline fn narrow(value: f64) f32 {
    return @floatCast(value);
}

pub inline fn widen(value: f32) f64 {
    return value;
}

pub inline fn isFinite(value: f64) bool {
    return std.math.isFinite(value);
}

pub noinline fn parse32(bytes: []const u8) ?f32 {
    @branchHint(.cold);

    return std.fmt.parseFloat(f32, bytes) catch null;
}

pub noinline fn parse64(bytes: []const u8) ?f64 {
    @branchHint(.cold);

    return std.fmt.parseFloat(f64, bytes) catch null;
}
