const std = @import("std");
const builtin = @import("builtin");
const Snapshot = @import("watch_inputs").Snapshot;
const max_watched_entries: usize = 128;
const debounce_ms: i64 = 30;
const max_debounce_rounds: usize = 4;

const is_kqueue_os = switch (builtin.os.tag) {
    .macos, .ios, .tvos, .watchos, .visionos, .freebsd, .openbsd, .netbsd, .dragonfly => true,
    else => false,
};

const is_inotify_os = builtin.os.tag == .linux;

pub const EventWatcher = struct {
    allocator: std.mem.Allocator,
    backend: Backend = .{},
    const Backend = if (is_kqueue_os) KqueueBackend else if (is_inotify_os) InotifyBackend else FallbackBackend;

    pub fn init(allocator: std.mem.Allocator) EventWatcher {
        return .{
            .allocator = allocator,
            .backend = Backend.init(allocator),
        };
    }

    pub fn deinit(self: *EventWatcher) void {
        self.backend.deinit(self.allocator);
    }

    pub fn syncFromSnapshots(self: *EventWatcher, success: ?Snapshot, failure: ?Snapshot) void {
        self.backend.syncFromSnapshots(self.allocator, success, failure);
    }
    pub fn wait(self: *EventWatcher, io: std.Io, timeout_ms: i64) !void {
        if (timeout_ms <= 0) return;
        try self.backend.wait(io, timeout_ms);
    }
};

const FallbackBackend = struct {
    fn init(_: std.mem.Allocator) FallbackBackend {
        return .{};
    }

    fn deinit(_: *FallbackBackend, _: std.mem.Allocator) void {}
    fn syncFromSnapshots(_: *FallbackBackend, _: std.mem.Allocator, _: ?Snapshot, _: ?Snapshot) void {}

    fn wait(_: *FallbackBackend, io: std.Io, timeout_ms: i64) !void {
        try std.Io.sleep(io, .fromMilliseconds(timeout_ms), .awake);
    }
};

const KqueueBackend = struct {
    kq: c_int = -1,
    fds: std.ArrayList(c_int) = .empty,
    paths: std.StringHashMapUnmanaged(void) = .empty,
    overflowed: bool = false,
    fn init(_: std.mem.Allocator) KqueueBackend {
        const kq = std.c.kqueue();

        return .{ .kq = kq };
    }
    fn deinit(self: *KqueueBackend, allocator: std.mem.Allocator) void {
        self.clearWatches(allocator);
        self.fds.deinit(allocator);
        self.paths.deinit(allocator);

        if (self.kq >= 0) {
            _ = std.c.close(self.kq);
            self.kq = -1;
        }
    }
    fn clearWatches(self: *KqueueBackend, allocator: std.mem.Allocator) void {
        for (self.fds.items) |fd| {
            _ = std.c.close(fd);
        }

        self.fds.clearRetainingCapacity();

        var it = self.paths.keyIterator();

        while (it.next()) |key| allocator.free(key.*);

        self.paths.clearRetainingCapacity();

        self.overflowed = false;
    }
    fn addPath(self: *KqueueBackend, allocator: std.mem.Allocator, path: []const u8) void {
        if (self.kq < 0 or self.overflowed or path.len == 0) return;

        if (self.fds.items.len >= max_watched_entries) {
            self.overflowed = true;

            return;
        }

        if (self.paths.contains(path)) return;

        const path_z = allocator.dupeSentinel(u8, path, 0) catch return;

        defer allocator.free(path_z);

        var flags: std.c.O = .{ .ACCMODE = .RDONLY, .CLOEXEC = true };

        if (@hasField(std.c.O, "EVTONLY")) {
            flags.EVTONLY = true;
        }

        const fd = std.c.open(path_z.ptr, flags);

        if (fd < 0) return;

        const changelist = [1]std.c.Kevent{.{
            .ident = @intCast(fd),
            .filter = std.c.EVFILT.VNODE,
            .flags = std.c.EV.ADD | std.c.EV.CLEAR,
            .fflags = std.c.NOTE.WRITE | std.c.NOTE.DELETE | std.c.NOTE.RENAME | std.c.NOTE.EXTEND | std.c.NOTE.ATTRIB,
            .data = 0,
            .udata = 0,
        }};

        var empty_events: [0]std.c.Kevent = .{};
        const rc = std.c.kevent(self.kq, &changelist, 1, &empty_events, 0, null);

        if (rc < 0) {
            _ = std.c.close(fd);

            return;
        }

        const owned = allocator.dupe(u8, path) catch {
            _ = std.c.close(fd);

            return;
        };

        self.paths.put(allocator, owned, {}) catch {
            allocator.free(owned);

            _ = std.c.close(fd);

            return;
        };

        self.fds.append(allocator, fd) catch {
            _ = std.c.close(fd);

            return;
        };
    }
    fn syncFromSnapshots(self: *KqueueBackend, allocator: std.mem.Allocator, success: ?Snapshot, failure: ?Snapshot) void {
        if (self.kq < 0) return;

        self.clearWatches(allocator);

        if (success) |snap| {
            for (snap.entries) |entry| {
                self.addPath(allocator, entry.path);

                if (std.fs.path.dirname(entry.path)) |parent| {
                    self.addPath(allocator, parent);
                }
            }
        }

        if (failure) |snap| {
            for (snap.entries) |entry| {
                self.addPath(allocator, entry.path);

                if (std.fs.path.dirname(entry.path)) |parent| {
                    self.addPath(allocator, parent);
                }
            }
        }
    }
    fn wait(self: *KqueueBackend, io: std.Io, timeout_ms: i64) !void {
        if (self.kq < 0 or self.fds.items.len == 0 or self.overflowed) {
            try std.Io.sleep(io, .fromMilliseconds(timeout_ms), .awake);

            return;
        }

        var events: [16]std.c.Kevent = undefined;
        var ts = makeTimespec(timeout_ms);
        const n = std.c.kevent(self.kq, &events, 0, &events, events.len, &ts);

        if (n <= 0) return;

        // Event received: coalesce rapid bursts over a 30ms debounce window.
        var round: usize = 0;

        while (round < max_debounce_rounds) : (round += 1) {
            var debounce_ts = makeTimespec(debounce_ms);
            const more = std.c.kevent(self.kq, &events, 0, &events, events.len, &debounce_ts);

            if (more <= 0) break;
        }
    }
    fn makeTimespec(ms: i64) std.c.timespec {
        const clamped: i64 = if (ms < 0) 0 else ms;

        return .{
            .sec = @intCast(@divTrunc(clamped, 1000)),
            .nsec = @intCast(@rem(clamped, 1000) * 1_000_000),
        };
    }
};

const InotifyBackend = struct {
    fd: i32 = -1,
    wds: std.ArrayList(i32) = .empty,
    paths: std.StringHashMapUnmanaged(void) = .empty,
    overflowed: bool = false,
    fn init(_: std.mem.Allocator) InotifyBackend {
        const rc = std.os.linux.inotify_init1(std.os.linux.IN.NONBLOCK | std.os.linux.IN.CLOEXEC);
        const signed: isize = @bitCast(rc);

        return .{ .fd = if (signed < 0) -1 else @intCast(signed) };
    }
    fn deinit(self: *InotifyBackend, allocator: std.mem.Allocator) void {
        self.clearWatches(allocator);
        self.wds.deinit(allocator);
        self.paths.deinit(allocator);

        if (self.fd >= 0) {
            _ = std.os.linux.close(self.fd);
            self.fd = -1;
        }
    }
    fn clearWatches(self: *InotifyBackend, allocator: std.mem.Allocator) void {
        if (self.fd >= 0) {
            for (self.wds.items) |wd| {
                _ = std.os.linux.inotify_rm_watch(self.fd, wd);
            }
        }

        self.wds.clearRetainingCapacity();

        var it = self.paths.keyIterator();

        while (it.next()) |key| allocator.free(key.*);

        self.paths.clearRetainingCapacity();

        self.overflowed = false;
    }
    fn addPath(self: *InotifyBackend, allocator: std.mem.Allocator, path: []const u8) void {
        if (self.fd < 0 or self.overflowed or path.len == 0) return;

        if (self.wds.items.len >= max_watched_entries) {
            self.overflowed = true;

            return;
        }

        if (self.paths.contains(path)) return;

        const path_z = allocator.dupeSentinel(u8, path, 0) catch return;

        defer allocator.free(path_z);

        const mask: u32 = std.os.linux.IN.MODIFY |
            std.os.linux.IN.CLOSE_WRITE |
            std.os.linux.IN.MOVED_TO |
            std.os.linux.IN.MOVED_FROM |
            std.os.linux.IN.CREATE |
            std.os.linux.IN.DELETE |
            std.os.linux.IN.DELETE_SELF |
            std.os.linux.IN.MOVE_SELF;

        const rc = std.os.linux.inotify_add_watch(self.fd, path_z.ptr, mask);
        const signed: isize = @bitCast(rc);

        if (signed < 0) return;

        const owned = allocator.dupe(u8, path) catch {
            _ = std.os.linux.inotify_rm_watch(self.fd, @intCast(signed));

            return;
        };

        self.paths.put(allocator, owned, {}) catch {
            allocator.free(owned);

            _ = std.os.linux.inotify_rm_watch(self.fd, @intCast(signed));

            return;
        };

        self.wds.append(allocator, @intCast(signed)) catch return;
    }
    fn syncFromSnapshots(self: *InotifyBackend, allocator: std.mem.Allocator, success: ?Snapshot, failure: ?Snapshot) void {
        if (self.fd < 0) return;

        self.clearWatches(allocator);

        if (success) |snap| {
            for (snap.entries) |entry| {
                const target = if (entry.directory_entries) entry.path else (std.fs.path.dirname(entry.path) orelse ".");

                self.addPath(allocator, target);
            }
        }

        if (failure) |snap| {
            for (snap.entries) |entry| {
                const target = if (entry.directory_entries) entry.path else (std.fs.path.dirname(entry.path) orelse ".");

                self.addPath(allocator, target);
            }
        }
    }
    fn drainEvents(self: *InotifyBackend) void {
        var buf: [4096]u8 align(@alignOf(std.os.linux.inotify_event)) = undefined;

        while (true) {
            const rc = std.os.linux.read(self.fd, &buf, buf.len);
            const signed: isize = @bitCast(rc);

            if (signed <= 0) break;
        }
    }
    fn wait(self: *InotifyBackend, io: std.Io, timeout_ms: i64) !void {
        if (self.fd < 0 or self.wds.items.len == 0 or self.overflowed) {
            try std.Io.sleep(io, .fromMilliseconds(timeout_ms), .awake);

            return;
        }

        var pfd = [_]std.os.linux.pollfd{.{
            .fd = self.fd,
            .events = std.os.linux.POLL.IN,
            .revents = 0,
        }};

        const rc = std.os.linux.poll(&pfd, 1, @intCast(@min(timeout_ms, std.math.maxInt(i32))));
        const signed: isize = @bitCast(rc);

        if (signed <= 0) return;

        self.drainEvents();

        // Coalesce rapid bursts over a 30ms debounce window.
        var round: usize = 0;

        while (round < max_debounce_rounds) : (round += 1) {
            pfd[0].revents = 0;

            const more = std.os.linux.poll(&pfd, 1, @intCast(debounce_ms));
            const more_signed: isize = @bitCast(more);

            if (more_signed <= 0) break;

            self.drainEvents();
        }
    }
};
