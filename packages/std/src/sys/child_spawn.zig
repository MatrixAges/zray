const std = @import("std");
const child_options = @import("child_options.zig");
const child_run = @import("child_run.zig");
const Allocator = std.mem.Allocator;

fn abi() type {
    return @import("zxc_abi").native.@"std:sys/process";
}

pub fn spawnSync(allocator: Allocator, io: std.Io, input: abi().Options) !abi().Result {
    return executeSpawn(allocator, io, input, null);
}

pub fn spawnSyncWithInput(allocator: Allocator, io: std.Io, input: abi().InputOptions) !abi().Result {
    return executeSpawn(allocator, io, input.options, input.input);
}

fn executeSpawn(allocator: Allocator, io: std.Io, input: abi().Options, bytes: ?[]const u8) !abi().Result {
    var arguments = try child_options.SpawnArgs.init(allocator, input);

    defer arguments.deinit();

    const options: std.process.RunOptions = .{
        .argv = arguments.argv,
        .cwd = if (input.cwd) |cwd_val| .{ .path = cwd_val } else .inherit,
        .environ_map = if (arguments.environment) |*environment| environment else null,
        .stdout_limit = .limited64(input.max_stdout_bytes),
        .stderr_limit = .limited64(input.max_stderr_bytes),
    };

    return captureResult(allocator, io, options, bytes, input.timeout_ms);
}

pub fn spawnSyncBytes(allocator: Allocator, io: std.Io, input: abi().ByteArguments) !abi().Result {
    try child_options.validateArgvBytes(input.argv);

    return captureResult(allocator, io, .{
        .argv = input.argv,
        .stdout_limit = .limited64(input.max_stdout_bytes),
        .stderr_limit = .limited64(input.max_stderr_bytes),
    }, null, input.timeout_ms);
}

fn captureResult(
    allocator: Allocator,
    io: std.Io,
    options: std.process.RunOptions,
    bytes: ?[]const u8,
    timeout_ms: ?u64,
) !abi().Result {
    const captured = if (timeout_ms) |limit_ms|
        try child_run.runWithTimeout(allocator, io, options, bytes, limit_ms)
    else if (bytes) |data|
        try child_run.run(allocator, io, options, data)
    else
        try std.process.run(allocator, io, options);

    errdefer allocator.free(captured.stdout);
    errdefer allocator.free(captured.stderr);

    if (options.stdout_limit.toInt()) |limit| {
        if (captured.stdout.len > limit) return error.StreamTooLong;
    }

    if (options.stderr_limit.toInt()) |limit| {
        if (captured.stderr.len > limit) return error.StreamTooLong;
    }

    return .{
        .stdout = captured.stdout,
        .stderr = captured.stderr,
        .kind = switch (captured.term) {
            .exited => .Exited,
            .signal => .Signal,
            .stopped => .Stopped,
            .unknown => .Unknown,
        },
        .code = switch (captured.term) {
            .exited => |code| code,
            .signal, .stopped => |signal| @backingInt(signal),
            .unknown => |code| code,
        },
    };
}
