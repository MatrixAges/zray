const std = @import("std");
const builtin = @import("builtin");
const http_api = @import("zxc_abi").native.@"std:http";
var process_aborted: std.atomic.Value(bool) = .init(false);
var signal_handler_state: std.atomic.Value(u8) = .init(0);

pub fn hasProcessSignalHandler() bool {
    return signal_handler_state.load(.acquire) == 2;
}

pub fn resetProcessAbortForTest() void {
    process_aborted.store(false, .release);
}

fn ensureProcessSignalHandler() void {
    if (builtin.os.tag == .windows) return;
    if (signal_handler_state.load(.acquire) == 2) return;

    if (signal_handler_state.cmpxchgStrong(0, 1, .acq_rel, .acquire) == null) {
        const action: std.posix.Sigaction = .{
            .handler = .{ .handler = onProcessSignal },
            .mask = std.posix.sigemptyset(),
            .flags = 0,
        };

        std.posix.sigaction(.INT, &action, null);
        std.posix.sigaction(.TERM, &action, null);
        signal_handler_state.store(2, .release);
    } else {
        while (signal_handler_state.load(.acquire) == 1) std.atomic.spinLoopHint();
    }
}

fn onProcessSignal(_: std.posix.SIG) callconv(.c) void {
    process_aborted.store(true, .release);
}

pub fn nowNs(inner_io: std.Io) u64 {
    if (inner_io.vtable == std.Io.failing.vtable) return 0;

    const ns: i96 = std.Io.Clock.awake.now(inner_io).nanoseconds;

    if (ns <= 0) return 0;
    if (ns >= std.math.maxInt(u64)) return std.math.maxInt(u64);

    return @intCast(ns);
}

pub const Scope = struct {
    inner_io: std.Io,
    method: []const u8,
    path: []const u8,
    query: []const u8,
    raw_head: []const u8,
    socket_fd: ?std.Io.net.Socket.Handle,
    canceled: std.atomic.Value(bool),
    deadline_ns: ?u64,
    pub fn init(
        allocator: std.mem.Allocator,
        inner_io: std.Io,
        request: *const std.http.Server.Request,
        socket_fd: ?std.Io.net.Socket.Handle,
        timeout_ms: u64,
    ) std.mem.Allocator.Error!Scope {
        const target_copy = try allocator.dupe(u8, request.head.target);
        const head_copy = try allocator.dupe(u8, request.head_buffer);

        return initBorrowed(inner_io, @tagName(request.head.method), target_copy, head_copy, socket_fd, timeout_ms);
    }
    pub fn initBorrowed(
        inner_io: std.Io,
        method_name: []const u8,
        target: []const u8,
        raw_head: []const u8,
        socket_fd: ?std.Io.net.Socket.Handle,
        timeout_ms: u64,
    ) Scope {
        const q_idx = std.mem.indexOfScalar(u8, target, '?');
        const path_part = if (q_idx) |q| target[0..q] else target;
        const query_part = if (q_idx) |q| target[q + 1 ..] else "";
        const dl: ?u64 = if (timeout_ms > 0) nowNs(inner_io) +| (timeout_ms *| std.time.ns_per_ms) else null;

        return .{
            .inner_io = inner_io,
            .method = method_name,
            .path = path_part,
            .query = query_part,
            .raw_head = raw_head,
            .socket_fd = socket_fd,
            .canceled = .init(false),
            .deadline_ns = dl,
        };
    }

    pub fn io(self: *Scope) std.Io {
        return .{
            .userdata = self,
            .vtable = &request_io_vtable,
        };
    }
};

fn scopeFromUd(ud: ?*anyopaque) *Scope {
    return @ptrCast(@alignCast(ud.?));
}

fn makeForwarder(comptime name: [:0]const u8, comptime PtrFn: type) PtrFn {
    const Fn = @typeInfo(PtrFn).pointer.child;
    const info = @typeInfo(Fn).@"fn";
    const Ret = info.return_type.?;
    const P = info.param_types;

    return switch (P.len) {
        1 => &struct {
            fn call(a0: P[0].?) Ret {
                const s = scopeFromUd(a0);

                return @field(s.inner_io.vtable, name)(s.inner_io.userdata);
            }
        }.call,
        2 => &struct {
            fn call(a0: P[0].?, a1: P[1].?) Ret {
                const s = scopeFromUd(a0);

                return @field(s.inner_io.vtable, name)(s.inner_io.userdata, a1);
            }
        }.call,
        3 => &struct {
            fn call(a0: P[0].?, a1: P[1].?, a2: P[2].?) Ret {
                const s = scopeFromUd(a0);

                return @field(s.inner_io.vtable, name)(s.inner_io.userdata, a1, a2);
            }
        }.call,
        4 => &struct {
            fn call(a0: P[0].?, a1: P[1].?, a2: P[2].?, a3: P[3].?) Ret {
                const s = scopeFromUd(a0);

                return @field(s.inner_io.vtable, name)(s.inner_io.userdata, a1, a2, a3);
            }
        }.call,
        5 => &struct {
            fn call(a0: P[0].?, a1: P[1].?, a2: P[2].?, a3: P[3].?, a4: P[4].?) Ret {
                const s = scopeFromUd(a0);

                return @field(s.inner_io.vtable, name)(s.inner_io.userdata, a1, a2, a3, a4);
            }
        }.call,
        6 => &struct {
            fn call(a0: P[0].?, a1: P[1].?, a2: P[2].?, a3: P[3].?, a4: P[4].?, a5: P[5].?) Ret {
                const s = scopeFromUd(a0);

                return @field(s.inner_io.vtable, name)(s.inner_io.userdata, a1, a2, a3, a4, a5);
            }
        }.call,
        7 => &struct {
            fn call(a0: P[0].?, a1: P[1].?, a2: P[2].?, a3: P[3].?, a4: P[4].?, a5: P[5].?, a6: P[6].?) Ret {
                const s = scopeFromUd(a0);

                return @field(s.inner_io.vtable, name)(s.inner_io.userdata, a1, a2, a3, a4, a5, a6);
            }
        }.call,
        else => @compileError("unsupported std.Io.VTable arity"),
    };
}

const request_io_vtable: std.Io.VTable = blk: {
    @setEvalBranchQuota(10000);

    const st = @typeInfo(std.Io.VTable).@"struct";
    var vt: std.Io.VTable = undefined;

    for (st.field_names, st.field_types) |name, FType| {
        @field(vt, name) = makeForwarder(name, FType);
    }

    break :blk vt;
};

pub fn fromIo(io: std.Io) ?*Scope {
    if (io.vtable == &request_io_vtable) {
        return @ptrCast(@alignCast(io.userdata.?));
    }

    return null;
}

pub fn unwrapIo(io: std.Io) std.Io {
    if (fromIo(io)) |s| return s.inner_io;

    return io;
}

fn checkSocketClosed(fd: std.Io.net.Socket.Handle) bool {
    if (builtin.os.tag == .windows) return false;

    var fds = [_]std.posix.pollfd{
        .{ .fd = fd, .events = std.posix.POLL.IN | std.posix.POLL.HUP | std.posix.POLL.ERR, .revents = 0 },
    };

    const ready = std.posix.poll(&fds, 0) catch return false;

    if (ready == 0) return false;
    if ((fds[0].revents & (std.posix.POLL.HUP | std.posix.POLL.ERR | std.posix.POLL.NVAL)) != 0) return true;

    if ((fds[0].revents & std.posix.POLL.IN) != 0) {
        var byte: [1]u8 = undefined;
        const rc = std.c.recv(fd, &byte, 1, @intCast(std.posix.MSG.PEEK | std.posix.MSG.DONTWAIT));

        if (rc == 0) return true;

        if (rc < 0) {
            return switch (std.posix.errno(rc)) {
                .AGAIN, .INTR => false,
                else => true,
            };
        }
    }

    return false;
}

pub fn isAborted(io: std.Io) bool {
    if (fromIo(io)) |s| {
        if (s.canceled.load(.acquire)) return true;

        if (s.socket_fd) |fd| {
            if (checkSocketClosed(fd)) {
                s.canceled.store(true, .release);

                return true;
            }
        }

        return process_aborted.load(.acquire);
    }

    ensureProcessSignalHandler();

    return process_aborted.load(.acquire);
}

pub fn checkSignal(io: std.Io) error{Canceled}!void {
    if (isAborted(io)) return error.Canceled;
}

pub fn deadlineNs(io: std.Io) ?u64 {
    const s = fromIo(io) orelse return null;

    return s.deadline_ns;
}

pub fn remainingMs(io: std.Io) ?u64 {
    const s = fromIo(io) orelse return null;
    const dl = s.deadline_ns orelse return null;
    const now = nowNs(s.inner_io);

    if (now >= dl) return 0;

    return @max(@as(u64, 1), (dl - now) / std.time.ns_per_ms);
}

pub fn isExpired(io: std.Io) bool {
    const s = fromIo(io) orelse return false;
    const dl = s.deadline_ns orelse return false;

    return nowNs(s.inner_io) >= dl;
}

pub fn checkDeadline(io: std.Io) error{Timeout}!void {
    if (isExpired(io)) return error.Timeout;
}

pub fn requestMethod(allocator: std.mem.Allocator, io: std.Io) std.mem.Allocator.Error![]const u8 {
    const s = fromIo(io) orelse return allocator.dupe(u8, "");

    return allocator.dupe(u8, s.method);
}

pub fn requestPath(allocator: std.mem.Allocator, io: std.Io) std.mem.Allocator.Error![]const u8 {
    const s = fromIo(io) orelse return allocator.dupe(u8, "");

    return allocator.dupe(u8, s.path);
}

pub fn requestQuery(allocator: std.mem.Allocator, io: std.Io) std.mem.Allocator.Error![]const u8 {
    const s = fromIo(io) orelse return allocator.dupe(u8, "");

    return allocator.dupe(u8, s.query);
}

pub fn requestHeaders(allocator: std.mem.Allocator, io: std.Io) std.mem.Allocator.Error![]const http_api.Header {
    const s = fromIo(io) orelse return &.{};

    if (s.raw_head.len == 0 or std.mem.findPosLinear(u8, s.raw_head, 0, "\r\n") == null) return &.{};

    var out: std.ArrayList(http_api.Header) = .empty;

    errdefer {
        for (out.items) |h| {
            allocator.free(h.name);
            allocator.free(h.value);
        }

        out.deinit(allocator);
    }

    var it = std.http.HeaderIterator.init(s.raw_head);

    while (it.next()) |h| {
        const name = try allocator.dupe(u8, h.name);

        errdefer allocator.free(name);

        const value = try allocator.dupe(u8, h.value);

        errdefer allocator.free(value);

        try out.append(allocator, .{ .name = name, .value = value });
    }

    return out.toOwnedSlice(allocator);
}

pub fn requestHeader(allocator: std.mem.Allocator, io: std.Io, name: []const u8) std.mem.Allocator.Error!?[]const u8 {
    const s = fromIo(io) orelse return null;

    if (s.raw_head.len == 0 or std.mem.findPosLinear(u8, s.raw_head, 0, "\r\n") == null) return null;

    var it = std.http.HeaderIterator.init(s.raw_head);

    while (it.next()) |h| {
        if (std.ascii.eqlIgnoreCase(h.name, name)) {
            return try allocator.dupe(u8, h.value);
        }
    }

    return null;
}
