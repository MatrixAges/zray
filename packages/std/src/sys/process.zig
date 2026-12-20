const builtin = @import("builtin");
const std = @import("std");
const base_process = @import("../process.zig");
const child_run = @import("../child_process/run.zig");
const fs_path = @import("../fs/path.zig");
const Allocator = std.mem.Allocator;

pub const CwdError = error{
    AccessDenied,
    Canceled,
    FileNotFound,
    InputOutput,
    InvalidUtf8,
    NameTooLong,
    OutOfMemory,
    Unexpected,
};

pub const ExecStatusError = error{
    AccessDenied,
    BadPathName,
    Canceled,
    FileNotFound,
    InputOutput,
    InvalidPath,
    InvalidUtf8,
    NameTooLong,
    OutOfMemory,
    PermissionDenied,
    SystemResources,
    Timeout,
    Unexpected,
};

pub const ExecStdoutError = error{
    AccessDenied,
    BadPathName,
    Canceled,
    ChildFailed,
    FileNotFound,
    InputOutput,
    InvalidPath,
    InvalidUtf8,
    NameTooLong,
    OutOfMemory,
    PermissionDenied,
    StreamTooLong,
    SystemResources,
    Timeout,
    Unexpected,
};

const grace_period_ms: u64 = 200;
const max_exec_stderr_bytes: u64 = 1024 * 1024;

pub const ArgvError = error{
    InvalidUtf8,
    OutOfMemory,
};

pub const GetEnvError = error{
    InvalidEnvironmentKey,
    InvalidUtf8,
    OutOfMemory,
};

fn mapArgvError(err: anyerror) ArgvError {
    return switch (err) {
        error.InvalidUtf8 => error.InvalidUtf8,
        else => error.OutOfMemory,
    };
}

fn mapGetEnvError(err: anyerror) GetEnvError {
    return switch (err) {
        error.InvalidEnvironmentKey => error.InvalidEnvironmentKey,
        error.OutOfMemory => error.OutOfMemory,
        else => error.InvalidUtf8,
    };
}

pub fn argv(allocator: Allocator, process: std.process.Init.Minimal) ArgvError![]const []const u8 {
    return base_process.argv(allocator, process) catch |err| return mapArgvError(err);
}

pub fn getEnv(allocator: Allocator, process: std.process.Init.Minimal, key: []const u8) GetEnvError!?[]const u8 {
    return base_process.getEnv(allocator, process, key) catch |err| return mapGetEnvError(err);
}

fn mapCwdError(err: anyerror) CwdError {
    return switch (err) {
        error.AccessDenied => error.AccessDenied,
        error.Canceled => error.Canceled,
        error.FileNotFound, error.CurrentDirUnlinked => error.FileNotFound,
        error.InputOutput => error.InputOutput,
        error.InvalidUtf8 => error.InvalidUtf8,
        error.NameTooLong, error.PathExceedsLimit => error.NameTooLong,
        error.OutOfMemory => error.OutOfMemory,
        else => error.Unexpected,
    };
}

fn mapExecStatusError(err: anyerror) ExecStatusError {
    return switch (err) {
        error.AccessDenied => error.AccessDenied,
        error.BadPathName => error.BadPathName,
        error.Canceled => error.Canceled,
        error.FileNotFound => error.FileNotFound,
        error.InputOutput, error.WriteFailed, error.ReadFailed, error.BrokenPipe, error.FileSystem => error.InputOutput,
        error.InvalidPath => error.InvalidPath,
        error.InvalidUtf8 => error.InvalidUtf8,
        error.NameTooLong => error.NameTooLong,
        error.OutOfMemory => error.OutOfMemory,
        error.PermissionDenied => error.PermissionDenied,
        error.SystemResources, error.ProcessFdQuotaExceeded, error.SystemFdQuotaExceeded, error.ResourceLimitReached, error.NoDevice => error.SystemResources,
        error.Timeout => error.Timeout,
        else => error.Unexpected,
    };
}

fn mapExecStdoutError(err: anyerror) ExecStdoutError {
    return switch (err) {
        error.ChildFailed => error.ChildFailed,
        error.StreamTooLong => error.StreamTooLong,
        else => switch (mapExecStatusError(err)) {
            error.AccessDenied => error.AccessDenied,
            error.BadPathName => error.BadPathName,
            error.Canceled => error.Canceled,
            error.FileNotFound => error.FileNotFound,
            error.InputOutput => error.InputOutput,
            error.InvalidPath => error.InvalidPath,
            error.InvalidUtf8 => error.InvalidUtf8,
            error.NameTooLong => error.NameTooLong,
            error.OutOfMemory => error.OutOfMemory,
            error.PermissionDenied => error.PermissionDenied,
            error.SystemResources => error.SystemResources,
            error.Timeout => error.Timeout,
            error.Unexpected => error.Unexpected,
        },
    };
}

pub fn cwd(allocator: Allocator, io: std.Io) CwdError![]const u8 {
    return base_process.cwd(allocator, io) catch |err| return mapCwdError(err);
}

pub fn cpuCount() u32 {
    const count = std.Thread.getCpuCount() catch return 1;

    return std.math.cast(u32, count) orelse std.math.maxInt(u32);
}

fn validateArgs(args: []const []const u8, cwd_path: []const u8) ExecStatusError!void {
    if (args.len == 0 or args[0].len == 0) return error.InvalidPath;

    for (args) |arg| {
        fs_path.validate(arg) catch |err| return mapExecStatusError(err);
    }

    if (cwd_path.len > 0) {
        fs_path.validate(cwd_path) catch |err| return mapExecStatusError(err);
    }
}

fn termToStatus(term: std.process.Child.Term) i32 {
    return switch (term) {
        .exited => |code| @intCast(code),
        .signal, .stopped => |sig| blk: {
            const raw = std.math.cast(i32, @backingInt(sig)) orelse 1;

            break :blk if (raw == 0) -1 else -raw;
        },
        .unknown => |code| blk: {
            const raw = std.math.cast(i32, code) orelse 1;

            break :blk if (raw == 0) -1 else -raw;
        },
    };
}

fn sleepMs(io: std.Io, timeout_ms: u64) std.Io.Cancelable!void {
    const clamped: i64 = @intCast(@min(timeout_ms, @as(u64, std.math.maxInt(i64))));

    try io.sleep(std.Io.Duration.fromMilliseconds(clamped), .awake);
}

fn waitChildWithInput(io: std.Io, child: *std.process.Child, stdin_bytes: []const u8) anyerror!std.process.Child.Term {
    if (stdin_bytes.len > 0) {
        const stdin_file = child.stdin.?;

        child.stdin = null;

        defer stdin_file.close(io);

        try stdin_file.writeStreamingAll(io, stdin_bytes);
    }

    return child.wait(io);
}

pub fn execStatus(allocator: Allocator, io: std.Io, input: anytype) ExecStatusError!i32 {
    _ = allocator;

    try validateArgs(input.argv, input.cwd);

    var child = std.process.spawn(io, .{
        .argv = input.argv,
        .cwd = if (input.cwd.len > 0) .{ .path = input.cwd } else .inherit,
        .stdin = if (input.stdin.len > 0) .pipe else .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
    }) catch |err| return mapExecStatusError(err);

    defer child.kill(io);

    if (input.timeout_ms == 0) {
        const term = waitChildWithInput(io, &child, input.stdin) catch |err| return mapExecStatusError(err);

        return termToStatus(term);
    }

    const child_id = child.id;

    const Completion = union(enum) {
        child_done: anyerror!std.process.Child.Term,
        timeout: std.Io.Cancelable!void,
        grace: std.Io.Cancelable!void,
    };

    var completions: [3]Completion = undefined;
    var tasks = std.Io.Select(Completion).init(io, &completions);

    defer tasks.cancelDiscard();
    tasks.concurrent(.child_done, waitChildWithInput, .{ io, &child, input.stdin }) catch |err| return mapExecStatusError(err);
    tasks.concurrent(.timeout, sleepMs, .{ io, input.timeout_ms }) catch |err| return mapExecStatusError(err);

    switch (tasks.await() catch |err| return mapExecStatusError(err)) {
        .child_done => |res| {
            const term = res catch |err| return mapExecStatusError(err);

            return termToStatus(term);
        },
        .timeout => |timer_res| {
            timer_res catch |err| return mapExecStatusError(err);

            if (comptime builtin.os.tag != .windows and builtin.os.tag != .wasi) {
                if (child_id) |pid| std.posix.kill(pid, .TERM) catch {};

                const grace_started = blk: {
                    tasks.concurrent(.grace, sleepMs, .{ io, grace_period_ms }) catch break :blk false;

                    break :blk true;
                };

                if (grace_started) {
                    switch (tasks.await() catch |err| return mapExecStatusError(err)) {
                        .child_done => return error.Timeout,
                        .grace => {
                            if (child_id) |pid| std.posix.kill(pid, .KILL) catch {};
                        },
                        .timeout => unreachable,
                    }
                } else {
                    if (child_id) |pid| std.posix.kill(pid, .KILL) catch {};
                }
            }

            while (tasks.cancel()) |_| {}

            return error.Timeout;
        },
        .grace => unreachable,
    }
}

pub fn execStdout(allocator: Allocator, io: std.Io, input: anytype) ExecStdoutError![]const u8 {
    validateArgs(input.argv, input.cwd) catch |err| return mapExecStdoutError(err);

    const options: std.process.RunOptions = .{
        .argv = input.argv,
        .cwd = if (input.cwd.len > 0) .{ .path = input.cwd } else .inherit,
        .stdout_limit = .limited64(input.max_output_bytes),
        .stderr_limit = .limited64(max_exec_stderr_bytes),
    };

    const captured = (if (input.timeout_ms > 0)
        child_run.runWithTimeout(allocator, io, options, if (input.stdin.len > 0) input.stdin else null, input.timeout_ms)
    else if (input.stdin.len > 0)
        child_run.run(allocator, io, options, input.stdin)
    else
        std.process.run(allocator, io, options)) catch |err| return mapExecStdoutError(err);

    defer allocator.free(captured.stderr);
    errdefer allocator.free(captured.stdout);

    if (captured.stdout.len > input.max_output_bytes) return error.StreamTooLong;

    switch (captured.term) {
        .exited => |code| if (code != 0) return error.ChildFailed,
        .signal, .stopped, .unknown => return error.ChildFailed,
    }

    return captured.stdout;
}
