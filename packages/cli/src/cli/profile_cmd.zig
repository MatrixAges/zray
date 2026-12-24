const std = @import("std");
const api = @import("cli_source").cli_exports;
const Profile = @import("zx").facade.DerefOne(@typeInfo(@TypeOf(api.format_self_profile)).@"fn".param_types[1].?);
pub const Phase = std.meta.Child(@FieldType(Profile, "phases"));

pub fn nowNs(io: std.Io) i96 {
    return std.Io.Timestamp.now(io, .awake).nanoseconds;
}

pub fn elapsedMs(start: i96, end: i96) u64 {
    return @intCast(@divTrunc(@max(@as(i96, 0), end - start), std.time.ns_per_ms));
}

pub fn peakRssKb() u64 {
    const os = @import("builtin").os.tag;

    if (!os.isDarwin() and os != .linux) return 0;

    const rss: u64 = @intCast(std.posix.getrusage(std.posix.rusage.SELF).maxrss);

    return if (os.isDarwin()) rss / 1024 else rss;
}

pub fn emitSelfProfile(allocator: std.mem.Allocator, stderr: *std.Io.Writer, command: []const u8, entry: []const u8, json_mode: bool, total_ms: u64, hits: u64, misses: u64, phases: []const Phase) !void {
    try stderr.writeAll(try api.format_self_profile(allocator, &.{
        .command = command, .entry = entry, .json_mode = json_mode, .total_ms = total_ms,
        .rss_kb = peakRssKb(), .cache_hits = hits, .cache_misses = misses, .phases = phases,
    }));
}

pub fn runStatic(io: std.Io, allocator: std.mem.Allocator, backing: std.mem.Allocator, opts: anytype, env: ?*const std.process.Environ.Map, stdout: *std.Io.Writer, stderr: *std.Io.Writer) !bool {
    const cwd = std.Io.Dir.cwd();
    const text = try @import("loop_copy.zig").emitForProfile(io, allocator, backing, opts, env, stderr) orelse return false;
    const baseline = if (opts.compare) |path| try cwd.readFileAlloc(io, path, allocator, .unlimited) else null;
    const res = try api.analyze_static_zig(allocator, &.{ .entry = opts.entry, .sources = &.{.{ .path = opts.entry, .text = text }}, .baseline_json = baseline });

    if (res.@"error") |message| {
        try stderr.print("{s}\n", .{message});

        return false;
    }

    if (opts.out_json) |path| try cwd.writeFile(io, .{ .sub_path = path, .data = res.json });
    try stdout.writeAll(if (opts.json_mode) res.json else res.text);

    return !res.regressed;
}
