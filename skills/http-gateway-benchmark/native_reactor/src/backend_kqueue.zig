const std = @import("std");
const c = std.c;
const posix = std.posix;
const core = @import("http_core.zig");
const MAX_FD: usize = 65536;

const Worker = struct {
    kq: c_int,
    allocator: std.mem.Allocator,
    pool: core.ChunkedConnPool,
    scratch: core.WorkerScratch,
    fd_to_slot: []u16,
    fn init(allocator: std.mem.Allocator) !Worker {
        const kq = c.kqueue();

        if (kq < 0) return error.KqueueFailed;

        errdefer _ = c.close(kq);
        var pool = try core.ChunkedConnPool.init(allocator);

        errdefer pool.deinit();

        const fd_to_slot = try allocator.alloc(u16, MAX_FD);

        errdefer allocator.free(fd_to_slot);
        @memset(fd_to_slot, core.INVALID_SLOT);

        return .{
            .kq = kq,
            .allocator = allocator,
            .pool = pool,
            .scratch = core.WorkerScratch.init(allocator),
            .fd_to_slot = fd_to_slot,
        };
    }
    fn getExistingSlot(self: *Worker, fd: c_int) ?*core.Conn {
        if (fd < 0 or fd >= @as(c_int, @intCast(MAX_FD))) return null;

        const idx = self.fd_to_slot[@intCast(fd)];

        return self.pool.get(idx);
    }

    fn getOrAllocSlot(self: *Worker, fd: c_int) ?*core.Conn {
        if (fd < 0 or fd >= @as(c_int, @intCast(MAX_FD))) return null;

        const ufd: usize = @intCast(fd);

        if (self.fd_to_slot[ufd] != core.INVALID_SLOT) {
            return self.pool.get(self.fd_to_slot[ufd]);
        }

        const slot = self.pool.alloc() orelse return null;

        slot.os_handle = ufd;
        self.fd_to_slot[ufd] = slot.slot_idx;

        return slot;
    }

    fn closeFd(self: *Worker, fd: c_int) void {
        if (fd >= 0 and fd < @as(c_int, @intCast(MAX_FD))) {
            const ufd: usize = @intCast(fd);
            const idx = self.fd_to_slot[ufd];

            if (idx != core.INVALID_SLOT) {
                if (self.pool.get(idx)) |slot| {
                    self.pool.release(slot);
                }

                self.fd_to_slot[ufd] = core.INVALID_SLOT;
            }
        }

        _ = c.close(fd);
    }

    fn armWrite(self: *Worker, conn: *core.Conn) void {
        if (conn.write_armed) return;

        const fd: c_int = @intCast(conn.os_handle);

        const ev = [1]c.Kevent{.{
            .ident = @intCast(fd),
            .filter = c.EVFILT.WRITE,
            .flags = c.EV.ADD | c.EV.ONESHOT,
            .fflags = 0,
            .data = 0,
            .udata = 0,
        }};

        var empty: [0]c.Kevent = undefined;
        _ = c.kevent(self.kq, &ev, 1, &empty, 0, null);
        conn.write_armed = true;
    }
    fn flushWrite(self: *Worker, conn: *core.Conn) bool {
        const fd: c_int = @intCast(conn.os_handle);

        while (conn.hasPendingWrite()) {
            const rem = conn.pendingWriteSlice();
            const rc = c.send(fd, rem.ptr, rem.len, 0);

            if (rc > 0) {
                const wact = core.commitWrite(self.allocator, conn, @intCast(rc), &self.scratch);

                switch (wact) {
                    .continue_write, .send_ready => continue,
                    .need_read => return true,
                    .close_now => {
                        self.closeFd(fd);

                        return false;
                    },
                }
            }

            if (rc == 0) {
                self.closeFd(fd);

                return false;
            }

            const err = posix.errno(rc);

            if (err == .INTR) continue;

            if (err == .AGAIN) {
                self.armWrite(conn);

                return true;
            }

            self.closeFd(fd);

            return false;
        }

        if (conn.close_after_write or conn.peer_eof) {
            self.closeFd(fd);

            return false;
        }

        return true;
    }
    fn handleRead(self: *Worker, conn: *core.Conn, peer_eof: bool) void {
        if (peer_eof) conn.peer_eof = true;

        const fd: c_int = @intCast(conn.os_handle);

        while (true) {
            const avail = conn.prepareReadSlice();

            if (avail.len == 0) {
                self.closeFd(fd);

                return;
            }

            const rc = c.recv(fd, avail.ptr, avail.len, 0);

            if (rc > 0) {
                const ract = core.commitRead(self.allocator, conn, @intCast(rc), &self.scratch);

                switch (ract) {
                    .need_more_read => continue,
                    .send_ready => {
                        if (!self.flushWrite(conn)) return;

                        continue;
                    },
                    .close_now => {
                        self.closeFd(fd);

                        return;
                    },
                }
            }

            if (rc == 0) {
                conn.peer_eof = true;

                break;
            }

            const err = posix.errno(rc);

            if (err == .INTR) continue;
            if (err == .AGAIN) break;

            self.closeFd(fd);

            return;
        }

        if (conn.hasPendingWrite()) {
            _ = self.flushWrite(conn);
        } else if (conn.peer_eof or conn.close_after_write) {
            self.closeFd(fd);
        }
    }
    fn run(self: *Worker) void {
        var events: [256]c.Kevent = undefined;
        var empty: [0]c.Kevent = undefined;

        while (true) {
            const n = c.kevent(self.kq, &empty, 0, &events, events.len, null);

            if (n <= 0) continue;

            const count: usize = @intCast(n);

            for (events[0..count]) |ev| {
                const fd: c_int = @intCast(ev.ident);

                if (ev.filter == c.EVFILT.READ) {
                    const conn = self.getOrAllocSlot(fd) orelse {
                        _ = c.close(fd);

                        continue;
                    };

                    if ((ev.flags & c.EV.ERROR) != 0) {
                        self.closeFd(fd);

                        continue;
                    }

                    const eof = (ev.flags & c.EV.EOF) != 0;

                    self.handleRead(conn, eof);
                } else if (ev.filter == c.EVFILT.WRITE) {
                    const conn = self.getExistingSlot(fd) orelse continue;

                    if ((ev.flags & c.EV.ERROR) != 0) {
                        self.closeFd(fd);

                        continue;
                    }

                    conn.write_armed = false;
                    _ = self.flushWrite(conn);
                }
            }
        }
    }
};

fn setNonBlock(fd: c_int) void {
    const flags = c.fcntl(fd, c.F.GETFL, @as(c_int, 0));

    if (flags >= 0) {
        const nb: c_int = @bitCast(c.O{ .NONBLOCK = true });

        _ = c.fcntl(fd, c.F.SETFL, flags | nb);
    }
}

pub fn serve(
    io: std.Io,
    gpa: std.mem.Allocator,
    port: u16,
    worker_count: usize,
    ready_cb: *const fn (std.Io, []const u8, u16, usize) void,
) !void {
    posix.sigaction(posix.SIG.PIPE, &.{
        .handler = .{ .handler = posix.SIG.IGN },
        .mask = posix.sigemptyset(),
        .flags = 0,
    }, null);

    const listen_fd = c.socket(c.AF.INET, c.SOCK.STREAM, 0);

    if (listen_fd < 0) return error.SocketFailed;

    defer _ = c.close(listen_fd);
    const one: c_int = 1;

    _ = c.setsockopt(listen_fd, c.SOL.SOCKET, c.SO.REUSEADDR, &one, @sizeOf(c_int));

    var addr: posix.sockaddr.in = .{
        .family = c.AF.INET,
        .port = std.mem.nativeToBig(u16, port),
        .addr = std.mem.nativeToBig(u32, 0x7f000001),
        .zero = .{ 0, 0, 0, 0, 0, 0, 0, 0 },
    };

    if (c.bind(listen_fd, @ptrCast(&addr), @sizeOf(posix.sockaddr.in)) < 0) {
        return error.BindFailed;
    }

    if (c.listen(listen_fd, 4096) < 0) {
        return error.ListenFailed;
    }

    const workers = try gpa.alloc(Worker, worker_count);

    for (workers) |*w| {
        w.* = try Worker.init(gpa);

        const t = try std.Thread.spawn(.{}, Worker.run, .{w});

        t.detach();
    }

    ready_cb(io, "kqueue", port, worker_count);

    var rr: usize = 0;
    var empty: [0]c.Kevent = undefined;

    while (true) {
        const client_fd = c.accept(listen_fd, null, null);

        if (client_fd < 0) continue;

        setNonBlock(client_fd);

        _ = c.setsockopt(client_fd, c.IPPROTO.TCP, c.TCP.NODELAY, &one, @sizeOf(c_int));

        if (@hasDecl(c.SO, "NOSIGPIPE")) {
            _ = c.setsockopt(client_fd, c.SOL.SOCKET, c.SO.NOSIGPIPE, &one, @sizeOf(c_int));
        }

        const w = &workers[rr];

        rr = (rr + 1) % worker_count;

        const ev = [1]c.Kevent{.{
            .ident = @intCast(client_fd),
            .filter = c.EVFILT.READ,
            .flags = c.EV.ADD | c.EV.CLEAR,
            .fflags = 0,
            .data = 0,
            .udata = 0,
        }};

        if (c.kevent(w.kq, &ev, 1, &empty, 0, null) < 0) {
            _ = c.close(client_fd);
        }
    }
}
