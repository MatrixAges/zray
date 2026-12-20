const std = @import("std");
const child_options = @import("child_options.zig");
const Allocator = std.mem.Allocator;

fn abi() type {
    return @import("zxc_abi").native.@"std:sys/process";
}

pub const BatchError = error{
    Canceled,
    OutOfMemory,
};

const batch_scratch = std.heap.smp_allocator;

const BatchOutcome = union(enum) {
    spawn_error: []const u8,
    terminated: struct { term: std.process.Child.Term, stderr: []u8 },
};

pub fn spawnBatchSync(allocator: Allocator, io: std.Io, commands: []const []const []const u8) BatchError![]const ?abi().BatchFailure {
    if (commands.len == 0) return &.{};

    const failures = try batch_scratch.alloc(?BatchOutcome, commands.len);

    defer batch_scratch.free(failures);
    @memset(failures, null);

    defer for (failures) |outcome| {
        if (outcome) |failure| {
            if (failure == .terminated) batch_scratch.free(failure.terminated.stderr);
        }
    };

    var work: BatchWork = .{ .io = io, .commands = commands, .failures = failures };
    var group: std.Io.Group = .init;

    defer group.cancel(io);

    const pool_size = @min(commands.len, std.Thread.getCpuCount() catch 1);

    for (1..pool_size) |_| {
        group.concurrent(io, BatchWork.run, .{&work}) catch break;
    }

    work.run();

    try group.await(io);

    const results = try allocator.alloc(?abi().BatchFailure, commands.len);
    var written: usize = 0;

    errdefer {
        for (results[0..written]) |result| {
            if (result) |failure| {
                if (failure.spawn_error) |name| allocator.free(name);
                if (failure.termination) |termination| allocator.free(termination);

                allocator.free(failure.stderr);
            }
        }

        allocator.free(results);
    }

    for (results, failures) |*result, outcome| {
        result.* = if (outcome) |failure| try materializeBatchFailure(allocator, failure) else null;
        written += 1;
    }

    return results;
}

const BatchWork = struct {
    io: std.Io,
    commands: []const []const []const u8,
    failures: []?BatchOutcome,
    next: usize = 0,
    mutex: std.Io.Mutex = .init,
    fn claim(self: *BatchWork) ?usize {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        if (self.next == self.commands.len) return null;

        const position = self.next;

        self.next += 1;

        return position;
    }
    fn run(self: *BatchWork) void {
        while (self.claim()) |position| {
            self.failures[position] = captureBatch(self.io, self.commands[position]) catch |err|
                .{ .spawn_error = @errorName(err) };
        }
    }
};

fn captureBatch(io: std.Io, cmd_argv: []const []const u8) !?BatchOutcome {
    try child_options.validateArgvBytes(cmd_argv);

    var child = try std.process.spawn(io, .{
        .argv = cmd_argv,
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .pipe,
        .create_no_window = true,
    });

    errdefer child.kill(io);

    const stderr = captured: {
        const pipe = child.stderr.?;

        defer {
            pipe.close(io);

            child.stderr = null;
        }

        var buffer: [4096]u8 = undefined;
        var reader = pipe.readerStreaming(io, &buffer);

        break :captured reader.interface.allocRemaining(batch_scratch, .limited(16 * 1024 * 1024)) catch |err| switch (err) {
            error.ReadFailed => return reader.err.?,
            else => |failure| return failure,
        };
    };

    errdefer batch_scratch.free(stderr);

    const term = try child.wait(io);

    if (term.success()) {
        batch_scratch.free(stderr);

        return null;
    }

    return .{ .terminated = .{ .term = term, .stderr = stderr } };
}

fn materializeBatchFailure(allocator: Allocator, failure: BatchOutcome) Allocator.Error!abi().BatchFailure {
    return switch (failure) {
        .spawn_error => |name| .{
            .spawn_error = try allocator.dupe(u8, name),
            .termination = null,
            .stderr = &.{},
        },
        .terminated => |terminated| blk: {
            const stderr = try allocator.dupe(u8, terminated.stderr);

            errdefer allocator.free(stderr);

            break :blk .{
                .spawn_error = null,
                .termination = try std.fmt.allocPrint(allocator, "{any}", .{terminated.term}),
                .stderr = stderr,
            };
        },
    };
}
