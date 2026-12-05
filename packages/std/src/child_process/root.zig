const std = @import("std");
const api = @import("zxc_abi").native.@"std:child_process";
const Arguments = @import("options.zig");
pub const TerminationKind = api.TerminationKind;
pub const EnvironmentEntry = api.EnvironmentEntry;
pub const Options = api.Options;
pub const InputOptions = api.InputOptions;
pub const Result = api.Result;
pub const spawnBatchSync = @import("batch.zig").spawnBatchSync;

pub fn spawnSync(allocator: std.mem.Allocator, io: std.Io, input: Options) !Result {
    return execute(allocator, io, input, null);
}

pub fn spawnSyncWithInput(allocator: std.mem.Allocator, io: std.Io, input: InputOptions) !Result {
    return execute(allocator, io, input.options, input.input);
}

fn execute(allocator: std.mem.Allocator, io: std.Io, input: Options, bytes: ?[]const u8) !Result {
    var arguments = try Arguments.init(allocator, input);

    defer arguments.deinit();

    const options: std.process.RunOptions = .{
        .argv = arguments.argv,
        .cwd = if (input.cwd) |cwd| .{ .path = cwd } else .inherit,
        .environ_map = if (arguments.environment) |*environment| environment else null,
        .stdout_limit = .limited64(input.max_stdout_bytes),
        .stderr_limit = .limited64(input.max_stderr_bytes),
    };

    return capture(allocator, io, options, bytes, optionalTimeoutMs(input));
}

pub fn spawnSyncBytes(allocator: std.mem.Allocator, io: std.Io, input: api.ByteArguments) !Result {
    try Arguments.validateArgv(input.argv);

    return capture(allocator, io, .{
        .argv = input.argv,
        .stdout_limit = .limited64(input.max_stdout_bytes),
        .stderr_limit = .limited64(input.max_stderr_bytes),
    }, null, optionalTimeoutMs(input));
}

fn optionalTimeoutMs(input: anytype) ?u64 {
    const Target = switch (@typeInfo(@TypeOf(input))) {
        .pointer => |ptr| ptr.child,
        else => @TypeOf(input),
    };

    // An older pinned stage0 generator may still emit the ABI without `timeout_ms`.
    return if (comptime @hasField(Target, "timeout_ms")) input.timeout_ms else null;
}

fn capture(allocator: std.mem.Allocator, io: std.Io, options: std.process.RunOptions, bytes: ?[]const u8, timeout_ms: ?u64) !Result {
    const result = try allocator.create(api.spawnSync.OutputValue);

    errdefer allocator.destroy(result);

    const captured = if (timeout_ms) |limit_ms|
        try @import("run.zig").runWithTimeout(allocator, io, options, bytes, limit_ms)
    else if (bytes) |data|
        try @import("run.zig").run(allocator, io, options, data)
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

    result.* = .{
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

    return result;
}
