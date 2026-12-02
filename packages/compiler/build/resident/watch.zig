const std = @import("std");
const protocol = @import("compiler").resident_protocol;
const Resident = @import("state.zig");
const Self = @This();
const active = std.math.maxInt(u64);
const stopping = active - 1;

io: std.Io,
path: []const u8,
resident: *Resident,

socket_inode: ?std.Io.File.INode = null,
state: std.atomic.Value(u64) = .init(active),
/// Only the serving thread enters or finishes a request. The watcher may claim an unchanged idle state.
pub fn begin(self: *Self) bool {
    const last = self.state.load(.acquire);

    return last != stopping and self.state.cmpxchgStrong(last, active, .acq_rel, .acquire) == null;
}

pub fn finish(self: *Self) void {
    self.state.store(self.now(), .release);
}

pub fn startParentWatch(self: *Self) void {
    const stat = std.Io.File.stdin().stat(self.io) catch return;

    if (stat.kind != .named_pipe and stat.kind != .unix_domain_socket) return;

    const thread = std.Thread.spawn(.{}, watchStdin, .{self}) catch return;

    thread.detach();
}

pub fn run(self: *Self) void {
    while (true) {
        self.io.sleep(.fromSeconds(@intCast(protocol.settings.check_interval_seconds)), .awake) catch {};

        const last = self.state.load(.acquire);

        if (last == active) continue;

        const owned = self.ownsSocket();

        if (owned and !protocol.expired(last, self.now())) continue;
        if (self.state.cmpxchgStrong(last, stopping, .acq_rel, .acquire) != null) continue;

        self.shutdown(owned);
    }
}

fn watchStdin(self: *Self) void {
    var buffer: [64]u8 = undefined;

    while (true) {
        const count = std.Io.File.stdin().readStreaming(self.io, &.{&buffer}) catch break;

        if (count == 0) break;
    }

    var attempts: usize = 0;

    while (attempts < 20) : (attempts += 1) {
        const last = self.state.load(.acquire);

        if (last == stopping) return;

        if (last != active) {
            if (self.state.cmpxchgStrong(last, stopping, .acq_rel, .acquire) == null) break;

            continue;
        }

        self.io.sleep(.fromMilliseconds(50), .awake) catch {};
    } else if (self.state.swap(stopping, .acq_rel) == stopping) return;

    self.shutdown(true);
}

fn ownsSocket(self: *const Self) bool {
    const expected = self.socket_inode orelse return true;
    const stat = std.Io.Dir.cwd().statFile(self.io, self.path, .{}) catch return false;

    return stat.inode == expected;
}

fn shutdown(self: *Self, unlink_own: bool) noreturn {
    if (unlink_own and self.ownsSocket()) std.Io.Dir.cwd().deleteFile(self.io, self.path) catch {};

    self.resident.persist();
    std.process.exit(0);
}

fn now(self: *const Self) u64 {
    return @intCast(std.Io.Timestamp.now(self.io, .awake).nanoseconds);
}
