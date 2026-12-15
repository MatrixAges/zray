const std = @import("std");
const request_context = @import("request_context.zig");

pub fn monotonicNs(io: std.Io) u64 {
    const inner_io = request_context.unwrapIo(io);
    const ns: i96 = std.Io.Clock.awake.now(inner_io).nanoseconds;

    if (ns <= 0) return 0;
    if (ns >= std.math.maxInt(u64)) return std.math.maxInt(u64);

    return @intCast(ns);
}

pub fn nowUnixNs(io: std.Io) i64 {
    const inner_io = request_context.unwrapIo(io);
    const ns: i96 = std.Io.Clock.real.now(inner_io).nanoseconds;

    if (ns <= std.math.minInt(i64)) return std.math.minInt(i64);
    if (ns >= std.math.maxInt(i64)) return std.math.maxInt(i64);

    return @intCast(ns);
}

pub fn remainingMs(io: std.Io) ?u64 {
    return request_context.remainingMs(io);
}

pub fn isExpired(io: std.Io) bool {
    return request_context.isExpired(io);
}

pub fn deadlineNs(io: std.Io) ?u64 {
    return request_context.deadlineNs(io);
}

pub fn check(io: std.Io) error{Timeout}!void {
    return request_context.checkDeadline(io);
}

pub fn sleepMs(io: std.Io, ms: u64) error{ Canceled, Timeout }!void {
    if (request_context.fromIo(io) == null and !request_context.hasProcessSignalHandler()) {
        std.Io.sleep(io, .fromNanoseconds(@as(i96, ms) * std.time.ns_per_ms), .awake) catch return error.Canceled;

        return;
    }

    const inner_io = request_context.unwrapIo(io);
    const start_ns = request_context.nowNs(inner_io);
    const target_ns = start_ns +| (ms *| std.time.ns_per_ms);

    while (true) {
        if (request_context.isAborted(io)) return error.Canceled;

        const cur_ns = request_context.nowNs(inner_io);

        if (request_context.deadlineNs(io)) |dl_ns| {
            if (cur_ns >= dl_ns) return error.Timeout;

            if (dl_ns < target_ns) {
                const step_ns = @min(dl_ns - cur_ns, 25 * std.time.ns_per_ms);

                std.Io.sleep(inner_io, .fromNanoseconds(@intCast(@max(step_ns, 1))), .awake) catch return error.Canceled;

                continue;
            }
        }

        if (cur_ns >= target_ns) return;

        const step_ns = @min(target_ns - cur_ns, 25 * std.time.ns_per_ms);

        std.Io.sleep(inner_io, .fromNanoseconds(@intCast(step_ns)), .awake) catch return error.Canceled;
    }
}
