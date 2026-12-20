const builtin = @import("builtin");
const std = @import("std");
const grace_period_ms: u64 = 200;

pub fn run(allocator: std.mem.Allocator, io: std.Io, options: std.process.RunOptions, input: []const u8) !std.process.RunResult {
    var child = try std.process.spawn(io, .{
        .argv = options.argv,
        .cwd = options.cwd,
        .environ_map = options.environ_map,
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .pipe,
    });

    defer child.kill(io);

    return collectWithInput(allocator, io, &child, options, input);
}

pub fn runWithTimeout(
    allocator: std.mem.Allocator,
    io: std.Io,
    options: std.process.RunOptions,
    input: ?[]const u8,
    timeout_ms: u64,
) !std.process.RunResult {
    var child = try std.process.spawn(io, .{
        .argv = options.argv,
        .cwd = options.cwd,
        .environ_map = options.environ_map,
        .stdin = if (input != null) .pipe else .ignore,
        .stdout = .pipe,
        .stderr = .pipe,
    });

    defer child.kill(io);

    const child_id = child.id;

    const Completion = union(enum) {
        child_done: @typeInfo(@TypeOf(collectAndWait)).@"fn".return_type.?,
        timeout: std.Io.Cancelable!void,
        grace: std.Io.Cancelable!void,
    };

    var completions: [3]Completion = undefined;
    var tasks = std.Io.Select(Completion).init(io, &completions);

    defer tasks.cancelDiscard();

    try tasks.concurrent(.child_done, collectAndWait, .{ allocator, io, &child, options, input });
    try tasks.concurrent(.timeout, sleepMs, .{ io, timeout_ms });

    switch (try tasks.await()) {
        .child_done => |res| return res,
        .timeout => |timer_res| {
            try timer_res;

            if (builtin.os.tag != .windows and builtin.os.tag != .wasi) {
                if (child_id) |pid| {
                    std.posix.kill(pid, .TERM) catch {};
                }

                const grace_started = blk: {
                    tasks.concurrent(.grace, sleepMs, .{ io, grace_period_ms }) catch break :blk false;

                    break :blk true;
                };

                if (grace_started) {
                    switch (try tasks.await()) {
                        .child_done => |res| {
                            freeCaptured(allocator, res);

                            return error.Timeout;
                        },
                        .grace => {
                            if (child_id) |pid| {
                                std.posix.kill(pid, .KILL) catch {};
                            }
                        },
                        .timeout => unreachable,
                    }
                } else {
                    if (child_id) |pid| {
                        std.posix.kill(pid, .KILL) catch {};
                    }
                }
            }

            while (tasks.cancel()) |remaining| switch (remaining) {
                .child_done => |res| freeCaptured(allocator, res),
                .timeout, .grace => {},
            };

            return error.Timeout;
        },
        .grace => unreachable,
    }
}

fn freeCaptured(allocator: std.mem.Allocator, res: anytype) void {
    if (res) |captured| {
        allocator.free(captured.stdout);
        allocator.free(captured.stderr);
    } else |_| {}
}

fn sleepMs(io: std.Io, timeout_ms: u64) std.Io.Cancelable!void {
    const clamped: i64 = @intCast(@min(timeout_ms, @as(u64, std.math.maxInt(i64))));

    try io.sleep(std.Io.Duration.fromMilliseconds(clamped), .awake);
}

fn collectAndWait(
    allocator: std.mem.Allocator,
    io: std.Io,
    child: *std.process.Child,
    options: std.process.RunOptions,
    input: ?[]const u8,
) !std.process.RunResult {
    if (input) |bytes| {
        return collectWithInput(allocator, io, child, options, bytes);
    }

    var buffer: std.Io.File.MultiReader.Buffer(2) = undefined;
    var reader: std.Io.File.MultiReader = undefined;

    reader.init(allocator, io, buffer.toStreams(), &.{ child.stdout.?, child.stderr.? });
    defer reader.deinit();

    try collectOutput(&reader, options);

    const term = try child.wait(io);
    const stdout = try reader.toOwnedSlice(0);

    errdefer allocator.free(stdout);

    const stderr = try reader.toOwnedSlice(1);

    return .{ .term = term, .stdout = stdout, .stderr = stderr };
}

fn collectWithInput(
    allocator: std.mem.Allocator,
    io: std.Io,
    child: *std.process.Child,
    options: std.process.RunOptions,
    input: []const u8,
) !std.process.RunResult {
    var buffer: std.Io.File.MultiReader.Buffer(2) = undefined;
    var reader: std.Io.File.MultiReader = undefined;

    reader.init(allocator, io, buffer.toStreams(), &.{ child.stdout.?, child.stderr.? });
    defer reader.deinit();

    const Completion = union(enum) {
        written: @typeInfo(@TypeOf(writeInput)).@"fn".return_type.?,
        collected: @typeInfo(@TypeOf(collectOutput)).@"fn".return_type.?,
    };

    var completions: [2]Completion = undefined;
    var tasks = std.Io.Select(Completion).init(io, &completions);

    defer tasks.cancelDiscard();

    try tasks.concurrent(.written, writeInput, .{ io, child.stdin.?, input });

    child.stdin = null;

    try tasks.concurrent(.collected, collectOutput, .{ &reader, options });

    for (0..2) |_| {
        switch (try tasks.await()) {
            .written => |result| try result,
            .collected => |result| try result,
        }
    }

    const term = try child.wait(io);
    const stdout = try reader.toOwnedSlice(0);

    errdefer allocator.free(stdout);

    const stderr = try reader.toOwnedSlice(1);

    return .{ .term = term, .stdout = stdout, .stderr = stderr };
}

fn writeInput(io: std.Io, file: std.Io.File, input: []const u8) !void {
    defer file.close(io);

    try file.writeStreamingAll(io, input);
}

fn collectOutput(reader: *std.Io.File.MultiReader, options: std.process.RunOptions) !void {
    while (reader.fill(options.reserve_amount, options.timeout)) |_| {
        try checkLimits(reader, options);
    } else |err| switch (err) {
        error.EndOfStream => {},
        else => |failure| return failure,
    }

    try reader.checkAnyError();
    try checkLimits(reader, options);
}

fn checkLimits(reader: *std.Io.File.MultiReader, options: std.process.RunOptions) !void {
    if (options.stdout_limit.toInt()) |limit| {
        if (reader.reader(0).buffered().len > limit) return error.StreamTooLong;
    }

    if (options.stderr_limit.toInt()) |limit| {
        if (reader.reader(1).buffered().len > limit) return error.StreamTooLong;
    }
}
