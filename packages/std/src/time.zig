const std = @import("std");

pub fn monotonicNs(io: std.Io) u64 {
    const ns: i96 = std.Io.Clock.awake.now(io).nanoseconds;

    if (ns <= 0) return 0;
    if (ns >= std.math.maxInt(u64)) return std.math.maxInt(u64);

    return @intCast(ns);
}

pub fn nowUnixNs(io: std.Io) i64 {
    const ns: i96 = std.Io.Clock.real.now(io).nanoseconds;

    if (ns <= std.math.minInt(i64)) return std.math.minInt(i64);
    if (ns >= std.math.maxInt(i64)) return std.math.maxInt(i64);

    return @intCast(ns);
}

pub fn sleepMs(io: std.Io, ms: u64) std.Io.Cancelable!void {
    try std.Io.sleep(io, .fromNanoseconds(@as(i96, ms) * std.time.ns_per_ms), .awake);
}
