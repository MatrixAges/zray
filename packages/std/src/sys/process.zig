const builtin = @import("builtin");
const std = @import("std");
const fast = @import("bytes_backend");
const child_batch = @import("child_batch.zig");
const child_run = @import("child_run.zig");
const child_spawn = @import("child_spawn.zig");
const path_util = @import("path_util.zig");
const Allocator = std.mem.Allocator;
pub const BatchError = child_batch.BatchError;
pub const spawnSync = child_spawn.spawnSync;
pub const spawnSyncWithInput = child_spawn.spawnSyncWithInput;
pub const spawnSyncBytes = child_spawn.spawnSyncBytes;
pub const spawnBatchSync = child_batch.spawnBatchSync;

pub const ArgvError = error{
    InvalidUtf8,
    OutOfMemory,
};

pub const GetEnvError = error{
    InvalidEnvironmentKey,
    InvalidUtf8,
    OutOfMemory,
};

pub const CwdError = error{
    AccessDenied,
    Canceled,
    CurrentDirUnlinked,
    FileNotFound,
    InputOutput,
    InvalidUtf8,
    NameTooLong,
    OutOfMemory,
    PathExceedsLimit,
    Unexpected,
};

pub const ExecStatusError = error{
    AccessDenied,
    BrokenPipe,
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
    BrokenPipe,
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

fn hasError(comptime E: type, comptime name: []const u8) bool {
    inline for (@typeInfo(E).error_set.error_names.?) |entry| {
        if (std.mem.eql(u8, entry, name)) return true;
    }

    return false;
}

fn fallbackError(comptime E: type, comptime primary: [:0]const u8) E {
    if (comptime hasError(E, primary)) return @field(E, primary);

    return error.Unexpected;
}

fn narrowError(comptime E: type, err: anyerror) E {
    inline for (@typeInfo(E).error_set.error_names.?) |name| {
        if (err == @field(E, name)) return @field(E, name);
    }

    return switch (err) {
        error.BrokenPipe => fallbackError(E, "BrokenPipe"),
        error.WriteFailed, error.ReadFailed, error.FileSystem => fallbackError(E, "InputOutput"),
        error.ProcessFdQuotaExceeded, error.SystemFdQuotaExceeded, error.ResourceLimitReached, error.NoDevice => fallbackError(E, "SystemResources"),
        else => error.Unexpected,
    };
}

fn validateArgs(comptime E: type, args: []const []const u8, cwd_path: []const u8) E!void {
    if (args.len == 0 or args[0].len == 0) return error.InvalidPath;

    for (args) |arg| {
        path_util.validate(arg) catch |err| return narrowError(E, err);
    }

    if (cwd_path.len > 0) {
        path_util.validate(cwd_path) catch |err| return narrowError(E, err);
    }
}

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
    return argvImpl(allocator, process, true) catch |err| return mapArgvError(err);
}

pub fn argvBytes(allocator: Allocator, process: std.process.Init.Minimal) error{OutOfMemory}![]const []const u8 {
    return argvImpl(allocator, process, false) catch return error.OutOfMemory;
}

fn argvImpl(allocator: Allocator, process: std.process.Init.Minimal, comptime validate: bool) ![]const []const u8 {
    var iterator = try process.args.iterateAllocator(allocator);

    defer iterator.deinit();

    var values: std.ArrayList([]const u8) = .empty;

    errdefer {
        for (values.items) |value| allocator.free(value);

        values.deinit(allocator);
    }

    while (iterator.next()) |value| {
        if (validate and !fast.isValidUtf8(value)) return error.InvalidUtf8;

        const owned = try allocator.dupe(u8, value);

        errdefer allocator.free(owned);

        try values.append(allocator, owned);
    }

    return values.toOwnedSlice(allocator);
}

pub fn getEnv(allocator: Allocator, process: std.process.Init.Minimal, key: []const u8) GetEnvError!?[]const u8 {
    return getEnvImpl(allocator, process, key) catch |err| return mapGetEnvError(err);
}

fn getEnvImpl(allocator: Allocator, process: std.process.Init.Minimal, key: []const u8) !?[]const u8 {
    if (key.len == 0 or std.mem.indexOfAny(u8, key, "\x00=") != null) return error.InvalidEnvironmentKey;
    if (!fast.isValidUtf8(key)) return error.InvalidUtf8;

    const value = process.environ.getAlloc(allocator, key) catch |err| switch (err) {
        error.EnvironmentVariableMissing => return null,
        else => return err,
    };

    errdefer allocator.free(value);

    if (!fast.isValidUtf8(value)) return error.InvalidUtf8;

    return value;
}

pub fn cwd(allocator: Allocator, io: std.Io) CwdError![]const u8 {
    return cwdImpl(allocator, io) catch |err| return narrowError(CwdError, err);
}

fn cwdImpl(allocator: Allocator, io: std.Io) ![]const u8 {
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const length = try std.process.currentPath(io, &buffer);
    const value = buffer[0..length];

    if (!fast.isValidUtf8(value)) return error.InvalidUtf8;

    return allocator.dupe(u8, value);
}

pub fn cpuCount() u32 {
    const count = std.Thread.getCpuCount() catch return 1;

    return std.math.cast(u32, count) orelse std.math.maxInt(u32);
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

    try validateArgs(ExecStatusError, input.argv, input.cwd);

    var child = std.process.spawn(io, .{
        .argv = input.argv,
        .cwd = if (input.cwd.len > 0) .{ .path = input.cwd } else .inherit,
        .stdin = if (input.stdin.len > 0) .pipe else .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
    }) catch |err| return narrowError(ExecStatusError, err);

    defer child.kill(io);

    if (input.timeout_ms == 0) {
        const term = waitChildWithInput(io, &child, input.stdin) catch |err| return narrowError(ExecStatusError, err);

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
    tasks.concurrent(.child_done, waitChildWithInput, .{ io, &child, input.stdin }) catch |err| return narrowError(ExecStatusError, err);
    tasks.concurrent(.timeout, sleepMs, .{ io, input.timeout_ms }) catch |err| return narrowError(ExecStatusError, err);

    switch (tasks.await() catch |err| return narrowError(ExecStatusError, err)) {
        .child_done => |res| {
            const term = res catch |err| return narrowError(ExecStatusError, err);

            return termToStatus(term);
        },
        .timeout => |timer_res| {
            timer_res catch |err| return narrowError(ExecStatusError, err);

            if (comptime builtin.os.tag != .windows and builtin.os.tag != .wasi) {
                if (child_id) |pid| std.posix.kill(pid, .TERM) catch {};

                const grace_started = blk: {
                    tasks.concurrent(.grace, sleepMs, .{ io, grace_period_ms }) catch break :blk false;

                    break :blk true;
                };

                if (grace_started) {
                    switch (tasks.await() catch |err| return narrowError(ExecStatusError, err)) {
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
    try validateArgs(ExecStdoutError, input.argv, input.cwd);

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
        std.process.run(allocator, io, options)) catch |err| return narrowError(ExecStdoutError, err);

    defer allocator.free(captured.stderr);
    errdefer allocator.free(captured.stdout);

    if (captured.stdout.len > input.max_output_bytes) return error.StreamTooLong;

    switch (captured.term) {
        .exited => |code| if (code != 0) return error.ChildFailed,
        .signal, .stopped, .unknown => return error.ChildFailed,
    }

    return captured.stdout;
}
