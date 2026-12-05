const std = @import("std");
const time = @import("standard").time;

test "time.monotonicNs is non-decreasing and advances across sleepMs" {
    const start = time.monotonicNs(std.testing.io);

    try time.sleepMs(std.testing.io, 0);

    const mid = time.monotonicNs(std.testing.io);

    try std.testing.expect(mid >= start);
    try time.sleepMs(std.testing.io, 5);

    const end = time.monotonicNs(std.testing.io);

    try std.testing.expect(end >= mid);
    try std.testing.expect(end > start);
}

test "time.nowUnixNs returns a plausible positive Unix epoch timestamp" {
    const now = time.nowUnixNs(std.testing.io);

    // 2023-11-14T22:13:20Z in nanoseconds
    try std.testing.expect(now > 1_700_000_000_000_000_000);
}
