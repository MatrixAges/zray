const std = @import("std");
const protocol = @import("compiler").resident_protocol;
const Self = @This();
const active_timeout = 2 * protocol.settings.idle_nanoseconds;

io: std.Io,
path: []const u8,
socket_inode: std.Io.File.INode,
wake: std.Io.File,
mutex: std.Io.Mutex = .init,
phase: enum { idle, active, stopping } = .active,
last: u64 = 0,
stream: ?std.Io.net.Stream = null,
pub fn begin(self: *Self, stream: std.Io.net.Stream) bool {
    self.mutex.lockUncancelable(self.io);
    defer self.mutex.unlock(self.io);

    if (self.phase == .stopping) return false;

    self.phase = .active;
    self.last = self.now();
    self.stream = stream;

    return true;
}

pub fn finish(self: *Self) void {
    self.mutex.lockUncancelable(self.io);

    defer self.mutex.unlock(self.io);

    self.stream = null;

    if (self.phase == .stopping) return;

    self.phase = .idle;
    self.last = self.now();
}

pub fn start(self: *Self, group: *std.Io.Group) !void {
    self.last = self.now();

    try group.concurrent(self.io, run, .{self});

    const stat = std.Io.File.stdin().stat(self.io) catch return;

    if (stat.kind == .named_pipe or stat.kind == .unix_domain_socket) {
        try group.concurrent(self.io, watchStdin, .{self});
    }
}

pub fn accept(self: *const Self, server: *std.Io.net.Server, wake: std.Io.File.Handle) !?std.Io.net.Stream {
    var fds = [_]std.posix.pollfd{
        .{ .fd = server.socket.handle, .events = std.posix.POLL.IN, .revents = 0 },
        .{ .fd = wake, .events = std.posix.POLL.IN, .revents = 0 },
    };

    while (true) {
        _ = try std.posix.poll(&fds, -1);

        if (fds[1].revents != 0) return null;

        return server.accept(self.io) catch |err| switch (err) {
            error.ConnectionAborted => continue,
            else => return err,
        };
    }
}

fn run(self: *Self) std.Io.Cancelable!void {
    while (true) {
        try self.io.sleep(.fromSeconds(@intCast(protocol.settings.check_interval_seconds)), .awake);

        const owned = self.ownsSocket();

        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);

        const now_ns = self.now();

        const expired = switch (self.phase) {
            .idle => protocol.expired(self.last, now_ns),
            .active => now_ns -| self.last >= active_timeout,
            .stopping => return,
        };

        if (!owned or expired) return self.stop();
    }
}

fn watchStdin(self: *Self) std.Io.Cancelable!void {
    var buffer: [64]u8 = undefined;

    while (true) {
        const count = std.Io.File.stdin().readStreaming(self.io, &.{&buffer}) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
            else => break,
        };

        if (count == 0) break;
    }

    self.mutex.lockUncancelable(self.io);
    defer self.mutex.unlock(self.io);
    self.stop();
}

pub fn ownsSocket(self: *const Self) bool {
    const stat = std.Io.Dir.cwd().statFile(self.io, self.path, .{ .follow_symlinks = false }) catch return false;

    return stat.kind == .unix_domain_socket and stat.inode == self.socket_inode;
}

/// Called with the mutex held so the serving thread cannot close a stream while it is interrupted.
fn stop(self: *Self) void {
    if (self.phase == .stopping) return;

    self.phase = .stopping;

    self.wake.writeStreamingAll(self.io, "x") catch {};

    if (self.stream) |stream| stream.shutdown(self.io, .both) catch {};
}

fn now(self: *const Self) u64 {
    return @intCast(std.Io.Timestamp.now(self.io, .awake).nanoseconds);
}
