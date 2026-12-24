const std = @import("std");
const Compile = @import("../../compilation/state.zig");
const channel = @import("channel.zig");

pub fn shouldRun(options: Compile.Options, env: *const std.process.Environ.Map) bool {
    return channel.isEnabled(env, "ZXC_BACKEND_DIFF_RUN") and options.mode == .app and options.host == .process and options.target == null;
}

pub fn compare(context: *const Compile.Context, primary_out: []const u8, alt_out: []const u8) !Compile.Status {
    var arena = std.heap.ArenaAllocator.init(context.allocator);

    defer arena.deinit();

    const allocator = arena.allocator();
    var empty_env: std.process.Environ.Map = .init(allocator);

    defer empty_env.deinit();

    const primary = try runBinary(allocator, context.io, primary_out, &empty_env);
    const shadow = try runBinary(allocator, context.io, alt_out, &empty_env);

    if (std.meta.eql(primary.term, shadow.term) and std.mem.eql(u8, primary.stdout, shadow.stdout) and std.mem.eql(u8, primary.stderr, shadow.stderr)) return .success;
    try context.stderr.print("error[backend-diff]: runtime output/exit mismatch primary=({f}, stdout={d}B '{s}', stderr={d}B '{s}') shadow=({f}, stdout={d}B '{s}', stderr={d}B '{s}')\n", .{ primary.term, primary.stdout.len, preview(primary.stdout), primary.stderr.len, preview(primary.stderr), shadow.term, shadow.stdout.len, preview(shadow.stdout), shadow.stderr.len, preview(shadow.stderr) });

    return .failed;
}

fn preview(bytes: []const u8) []const u8 {
    return bytes[0..@min(bytes.len, 128)];
}

fn runBinary(allocator: std.mem.Allocator, io: std.Io, path: []const u8, env: *const std.process.Environ.Map) !std.process.RunResult {
    return std.process.run(allocator, io, .{
        .exe = .{ .path = .cwd() },
        .argv = &.{path},
        .environ_map = env,
        .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
    });
}
