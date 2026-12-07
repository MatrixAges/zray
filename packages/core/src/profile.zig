const std = @import("std");
const builtin = @import("builtin");
var checked: std.atomic.Value(u8) = .init(0);
var start_ns: std.atomic.Value(i64) = .init(0);
var prev_ns: std.atomic.Value(i64) = .init(0);

/// Returns true once `ZXC_PROFILE` is set to a non-empty, non-'0' value.
pub fn isEnabled() bool {
    const state = checked.load(.acquire);

    if (state != 0) return state == 2;

    const on = if (builtin.os.tag == .macos or builtin.link_libc) blk: {
        const val = std.c.getenv("ZXC_PROFILE") orelse break :blk false;

        break :blk val[0] != 0 and val[0] != '0';
    } else false;

    checked.store(if (on) 2 else 1, .release);

    return on;
}

fn currentRssMb() isize {
    if (builtin.os.tag != .macos) return 0;

    var info: std.c.mach_task_basic_info = undefined;
    var count: std.c.mach_msg_type_number_t = std.c.MACH.TASK.BASIC.INFO_COUNT;

    if (std.c.task_info(std.c.mach_task_self(), std.c.MACH.TASK.BASIC.INFO, @ptrCast(&info), &count) != 0) return 0;

    return @intCast(info.resident_size / (1024 * 1024));
}

fn sample(label: []const u8) ?struct { elapsed_ms: i64, delta_ms: i64, cur_rss_mb: isize, max_rss_mb: isize } {
    if (!isEnabled()) return null;

    _ = label;
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    const now_ns: i64 = @as(i64, ts.sec) * 1_000_000_000 + @as(i64, ts.nsec);
    var s = start_ns.load(.monotonic);

    if (s == 0) {
        if (start_ns.cmpxchgStrong(0, now_ns, .acq_rel, .monotonic) == null) {
            _ = prev_ns.cmpxchgStrong(0, now_ns, .acq_rel, .monotonic);
            s = now_ns;
        } else {
            s = start_ns.load(.monotonic);
        }
    }

    const p = prev_ns.swap(now_ns, .acq_rel);
    var ru: std.c.rusage = undefined;
    _ = std.c.getrusage(0, &ru);

    const rss_div: isize = if (builtin.os.tag == .macos) 1024 * 1024 else 1024;

    return .{
        .elapsed_ms = @divTrunc(now_ns - s, 1_000_000),
        .delta_ms = if (p == 0) @as(i64, 0) else @divTrunc(now_ns - p, 1_000_000),
        .cur_rss_mb = currentRssMb(),
        .max_rss_mb = @divTrunc(ru.maxrss, rss_div),
    };
}

/// Logs monotonic elapsed ms, delta ms, cur RSS MB, and max RSS MB when profiling is enabled.
pub fn mark(label: []const u8) void {
    const info = sample(label) orelse return;

    std.debug.print("[profile] {s:<22} t={d:6}ms dt={d:6}ms cur_rss={d:5}MB max_rss={d:5}MB\n", .{ label, info.elapsed_ms, info.delta_ms, info.cur_rss_mb, info.max_rss_mb });
}

/// Logs a checkpoint along with an auxiliary MB metric (for example cache capacity).
pub fn markNote(label: []const u8, note_mb: usize) void {
    const info = sample(label) orelse return;

    std.debug.print("[profile] {s:<22} t={d:6}ms dt={d:6}ms cur_rss={d:5}MB max_rss={d:5}MB note={d}MB\n", .{ label, info.elapsed_ms, info.delta_ms, info.cur_rss_mb, info.max_rss_mb, note_mb });
}
