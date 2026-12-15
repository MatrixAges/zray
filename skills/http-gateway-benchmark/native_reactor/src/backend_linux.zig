const std = @import("std");
const linux = std.os.linux;
const core = @import("http_core.zig");

pub const Mode = enum {
    auto,
    io_uring,
    epoll,
};

const MAX_FD: usize = 65536;
const LISTEN_TAG: u64 = 0xFFFF_FFFF_0000_0001;
const OP_ACCEPT: u32 = 1;
const OP_RECV: u32 = 2;
const OP_SEND: u32 = 3;

inline fn encodeUserData(op: u32, slot_idx: u16) u64 {
    return (@as(u64, op) << 32) | @as(u64, slot_idx);
}

inline fn decodeOp(ud: u64) u32 {
    return @intCast(ud >> 32);
}

inline fn decodeSlot(ud: u64) u16 {
    return @intCast(ud & 0xFFFF);
}

fn checkLinux(rc: usize) !usize {
    const err = linux.errno(rc);

    if (err == .SUCCESS) return rc;

    return error.LinuxSyscallFailed;
}

fn ignoreSigpipe() void {
    const sa = linux.Sigaction{
        .handler = .{ .handler = linux.SIG.IGN },
        .mask = linux.sigemptyset(),
        .flags = 0,
    };

    _ = linux.sigaction(linux.SIG.PIPE, &sa, null);
}

fn setTcpNoDelay(fd: linux.fd_t) void {
    const one: i32 = 1;

    _ = linux.setsockopt(fd, linux.IPPROTO.TCP, linux.TCP.NODELAY, std.mem.asBytes(&one), @sizeOf(i32));
}

fn createReusePortListenSocket(port: u16) !linux.fd_t {
    const rc = linux.socket(linux.AF.INET, linux.SOCK.STREAM | linux.SOCK.NONBLOCK | linux.SOCK.CLOEXEC, 0);

    if (linux.errno(rc) != .SUCCESS) return error.SocketFailed;

    const fd: linux.fd_t = @intCast(rc);
    errdefer _ = linux.close(fd);
    const one: i32 = 1;

    _ = linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.REUSEADDR, std.mem.asBytes(&one), @sizeOf(i32));
    _ = try checkLinux(linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.REUSEPORT, std.mem.asBytes(&one), @sizeOf(i32)));

    const addr: linux.sockaddr.in = .{
        .family = linux.AF.INET,
        .port = std.mem.nativeToBig(u16, port),
        .addr = std.mem.nativeToBig(u32, 0x7f000001),
        .zero = .{ 0, 0, 0, 0, 0, 0, 0, 0 },
    };

    _ = try checkLinux(linux.bind(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.in)));
    _ = try checkLinux(linux.listen(fd, 4096));

    return fd;
}

fn probeIoUring() bool {
    var ring = linux.IoUring.init(64, 0) catch return false;

    ring.deinit();

    return true;
}

fn initWorkerRing() !linux.IoUring {
    return linux.IoUring.init(2048, 0) catch |err| switch (err) {
        error.SystemResources => return try linux.IoUring.init(512, 0),
        else => return err,
    };
}

const Barrier = struct {
    ready_count: std.atomic.Value(usize) = .init(0),
    failed: std.atomic.Value(bool) = .init(false),
};

const IoUringWorkerCtx = struct {
    gpa: std.mem.Allocator,
    port: u16,
    barrier: *Barrier,
};

fn closeAndRelease(pool: *core.ChunkedConnPool, conn: *core.Conn) void {
    const fd: linux.fd_t = @intCast(conn.os_handle);

    if (fd >= 0) _ = linux.close(fd);

    pool.release(conn);
}

fn ensureSqSpace(ring: *linux.IoUring) void {
    if (ring.sq_ready() >= ring.sq.sqes.len - 8) {
        _ = ring.submit() catch {};
    }
}

fn queueRecv(ring: *linux.IoUring, pool: *core.ChunkedConnPool, conn: *core.Conn) void {
    ensureSqSpace(ring);

    const fd: linux.fd_t = @intCast(conn.os_handle);
    const slice = conn.prepareReadSlice();

    if (slice.len == 0) {
        closeAndRelease(pool, conn);

        return;
    }

    _ = ring.recv(encodeUserData(OP_RECV, conn.slot_idx), fd, .{ .buffer = slice }, 0) catch {
        closeAndRelease(pool, conn);

        return;
    };

    conn.in_flight += 1;
}

fn queueSend(ring: *linux.IoUring, pool: *core.ChunkedConnPool, conn: *core.Conn) void {
    ensureSqSpace(ring);

    const fd: linux.fd_t = @intCast(conn.os_handle);
    const slice = conn.pendingWriteSlice();

    if (slice.len == 0) {
        if (conn.close_after_write or conn.peer_eof) {
            closeAndRelease(pool, conn);
        } else {
            queueRecv(ring, pool, conn);
        }

        return;
    }

    _ = ring.send(encodeUserData(OP_SEND, conn.slot_idx), fd, slice, linux.MSG.NOSIGNAL) catch {
        closeAndRelease(pool, conn);

        return;
    };

    conn.in_flight += 1;
}

fn runIoUringWorker(ctx: IoUringWorkerCtx) void {
    const listen_fd = createReusePortListenSocket(ctx.port) catch {
        ctx.barrier.failed.store(true, .release);

        return;
    };

    defer _ = linux.close(listen_fd);

    var ring = initWorkerRing() catch {
        ctx.barrier.failed.store(true, .release);

        return;
    };

    defer ring.deinit();

    var pool = core.ChunkedConnPool.init(ctx.gpa) catch {
        ctx.barrier.failed.store(true, .release);

        return;
    };

    defer pool.deinit();

    var scratch = core.WorkerScratch.init(ctx.gpa);

    defer scratch.deinit();

    _ = ring.accept(encodeUserData(OP_ACCEPT, 0), listen_fd, null, null, linux.SOCK.NONBLOCK | linux.SOCK.CLOEXEC) catch {
        ctx.barrier.failed.store(true, .release);

        return;
    };

    _ = ctx.barrier.ready_count.fetchAdd(1, .release);

    var cqes: [256]linux.io_uring_cqe = undefined;

    while (true) {
        _ = ring.submit_and_wait(1) catch |err| switch (err) {
            error.SignalInterrupt => continue,
            else => break,
        };

        const count = ring.copy_cqes(&cqes, 0) catch |err| switch (err) {
            error.SignalInterrupt => continue,
            else => break,
        };

        for (cqes[0..count]) |cqe| {
            const op = decodeOp(cqe.user_data);

            if (op == OP_ACCEPT) {
                ensureSqSpace(&ring);

                _ = ring.accept(encodeUserData(OP_ACCEPT, 0), listen_fd, null, null, linux.SOCK.NONBLOCK | linux.SOCK.CLOEXEC) catch {};

                if (cqe.res < 0) continue;

                const client_fd: linux.fd_t = @intCast(cqe.res);

                setTcpNoDelay(client_fd);

                const conn = pool.alloc() orelse {
                    _ = linux.close(client_fd);

                    continue;
                };

                conn.os_handle = @intCast(client_fd);

                queueRecv(&ring, &pool, conn);

                continue;
            }

            const slot_idx = decodeSlot(cqe.user_data);
            const conn = pool.get(slot_idx) orelse continue;

            if (!conn.active) continue;
            if (conn.in_flight > 0) conn.in_flight -= 1;

            if (cqe.res < 0) {
                const errno_val: linux.E = @enumFromInt(@as(u16, @intCast(-cqe.res)));

                if (errno_val == .INTR or errno_val == .AGAIN) {
                    if (op == OP_RECV) {
                        queueRecv(&ring, &pool, conn);
                    } else {
                        queueSend(&ring, &pool, conn);
                    }

                    continue;
                }

                closeAndRelease(&pool, conn);

                continue;
            }

            if (op == OP_RECV) {
                const n: usize = @intCast(cqe.res);

                switch (core.commitRead(ctx.gpa, conn, n, &scratch)) {
                    .need_more_read => queueRecv(&ring, &pool, conn),
                    .send_ready => queueSend(&ring, &pool, conn),
                    .close_now => closeAndRelease(&pool, conn),
                }
            } else if (op == OP_SEND) {
                const n: usize = @intCast(cqe.res);

                switch (core.commitWrite(ctx.gpa, conn, n, &scratch)) {
                    .continue_write, .send_ready => queueSend(&ring, &pool, conn),
                    .need_read => queueRecv(&ring, &pool, conn),
                    .close_now => closeAndRelease(&pool, conn),
                }
            }
        }
    }
}

const EpollWorkerCtx = struct {
    gpa: std.mem.Allocator,
    port: u16,
    barrier: *Barrier,
};

fn epollCloseConn(epfd: linux.fd_t, pool: *core.ChunkedConnPool, conn: *core.Conn) void {
    const fd: linux.fd_t = @intCast(conn.os_handle);

    if (fd >= 0) {
        _ = linux.epoll_ctl(epfd, linux.EPOLL.CTL_DEL, fd, null);
        _ = linux.close(fd);
    }

    pool.release(conn);
}

fn epollSetOut(epfd: linux.fd_t, conn: *core.Conn, enable: bool) void {
    if (conn.write_armed == enable) return;

    const fd: linux.fd_t = @intCast(conn.os_handle);

    var ev = linux.epoll_event{
        .events = @as(u32, linux.EPOLL.IN | linux.EPOLL.ET | linux.EPOLL.RDHUP) | (if (enable) @as(u32, linux.EPOLL.OUT) else 0),
        .data = .{ .u64 = conn.slot_idx },
    };

    _ = linux.epoll_ctl(epfd, linux.EPOLL.CTL_MOD, fd, &ev);
    conn.write_armed = enable;
}

fn epollFlushWrite(epfd: linux.fd_t, gpa: std.mem.Allocator, pool: *core.ChunkedConnPool, conn: *core.Conn, scratch: *core.WorkerScratch) bool {
    const fd: linux.fd_t = @intCast(conn.os_handle);

    while (conn.hasPendingWrite()) {
        const rem = conn.pendingWriteSlice();
        const rc = linux.sendto(fd, rem.ptr, rem.len, linux.MSG.NOSIGNAL, null, 0);
        const err = linux.errno(rc);

        if (err == .SUCCESS) {
            if (rc == 0) {
                epollCloseConn(epfd, pool, conn);

                return false;
            }

            switch (core.commitWrite(gpa, conn, rc, scratch)) {
                .continue_write, .send_ready => continue,
                .need_read => {
                    epollSetOut(epfd, conn, false);

                    return true;
                },
                .close_now => {
                    epollCloseConn(epfd, pool, conn);

                    return false;
                },
            }
        }

        if (err == .INTR) continue;

        if (err == .AGAIN) {
            epollSetOut(epfd, conn, true);

            return true;
        }

        epollCloseConn(epfd, pool, conn);

        return false;
    }

    if (conn.close_after_write or conn.peer_eof) {
        epollCloseConn(epfd, pool, conn);

        return false;
    }

    epollSetOut(epfd, conn, false);

    return true;
}

fn epollHandleRead(epfd: linux.fd_t, gpa: std.mem.Allocator, pool: *core.ChunkedConnPool, conn: *core.Conn, scratch: *core.WorkerScratch, peer_eof: bool) void {
    if (peer_eof) conn.peer_eof = true;

    const fd: linux.fd_t = @intCast(conn.os_handle);

    while (true) {
        const avail = conn.prepareReadSlice();

        if (avail.len == 0) {
            epollCloseConn(epfd, pool, conn);

            return;
        }

        const rc = linux.recvfrom(fd, avail.ptr, avail.len, 0, null, null);
        const err = linux.errno(rc);

        if (err == .SUCCESS) {
            if (rc == 0) {
                conn.peer_eof = true;

                break;
            }

            switch (core.commitRead(gpa, conn, rc, scratch)) {
                .need_more_read => continue,
                .send_ready => {
                    if (!epollFlushWrite(epfd, gpa, pool, conn, scratch)) return;

                    continue;
                },
                .close_now => {
                    epollCloseConn(epfd, pool, conn);

                    return;
                },
            }
        }

        if (err == .INTR) continue;
        if (err == .AGAIN) break;

        epollCloseConn(epfd, pool, conn);

        return;
    }

    if (conn.hasPendingWrite()) {
        _ = epollFlushWrite(epfd, gpa, pool, conn, scratch);
    } else if (conn.peer_eof or conn.close_after_write) {
        epollCloseConn(epfd, pool, conn);
    }
}

fn runEpollWorker(ctx: EpollWorkerCtx) void {
    const listen_fd = createReusePortListenSocket(ctx.port) catch {
        ctx.barrier.failed.store(true, .release);

        return;
    };

    defer _ = linux.close(listen_fd);
    const ep_rc = linux.epoll_create1(linux.EPOLL.CLOEXEC);

    if (linux.errno(ep_rc) != .SUCCESS) {
        ctx.barrier.failed.store(true, .release);

        return;
    }

    const epfd: linux.fd_t = @intCast(ep_rc);
    defer _ = linux.close(epfd);

    var listen_ev = linux.epoll_event{
        .events = linux.EPOLL.IN | linux.EPOLL.ET,
        .data = .{ .u64 = LISTEN_TAG },
    };

    _ = checkLinux(linux.epoll_ctl(epfd, linux.EPOLL.CTL_ADD, listen_fd, &listen_ev)) catch {
        ctx.barrier.failed.store(true, .release);

        return;
    };

    var pool = core.ChunkedConnPool.init(ctx.gpa) catch {
        ctx.barrier.failed.store(true, .release);

        return;
    };

    defer pool.deinit();

    var scratch = core.WorkerScratch.init(ctx.gpa);

    defer scratch.deinit();

    _ = ctx.barrier.ready_count.fetchAdd(1, .release);

    var events: [256]linux.epoll_event = undefined;

    while (true) {
        const wait_rc = linux.epoll_wait(epfd, &events, events.len, -1);
        const wait_err = linux.errno(wait_rc);

        if (wait_err == .INTR) continue;
        if (wait_err != .SUCCESS) break;

        for (events[0..wait_rc]) |ev| {
            if (ev.data.u64 == LISTEN_TAG) {
                while (true) {
                    const acc_rc = linux.accept4(listen_fd, null, null, linux.SOCK.NONBLOCK | linux.SOCK.CLOEXEC);
                    const acc_err = linux.errno(acc_rc);

                    if (acc_err == .AGAIN) break;
                    if (acc_err == .INTR) continue;
                    if (acc_err != .SUCCESS) break;

                    const client_fd: linux.fd_t = @intCast(acc_rc);

                    setTcpNoDelay(client_fd);

                    const conn = pool.alloc() orelse {
                        _ = linux.close(client_fd);

                        continue;
                    };

                    conn.os_handle = @intCast(client_fd);

                    var cev = linux.epoll_event{
                        .events = linux.EPOLL.IN | linux.EPOLL.ET | linux.EPOLL.RDHUP,
                        .data = .{ .u64 = conn.slot_idx },
                    };

                    if (linux.errno(linux.epoll_ctl(epfd, linux.EPOLL.CTL_ADD, client_fd, &cev)) != .SUCCESS) {
                        _ = linux.close(client_fd);

                        pool.release(conn);
                    }
                }

                continue;
            }

            const slot_idx: u16 = @intCast(ev.data.u64 & 0xFFFF);
            const conn = pool.get(slot_idx) orelse continue;

            if (!conn.active) continue;

            if ((ev.events & (linux.EPOLL.ERR | linux.EPOLL.HUP)) != 0 and (ev.events & linux.EPOLL.IN) == 0) {
                epollCloseConn(epfd, &pool, conn);

                continue;
            }

            if ((ev.events & linux.EPOLL.OUT) != 0) {
                if (!epollFlushWrite(epfd, ctx.gpa, &pool, conn, &scratch)) continue;
            }

            if ((ev.events & (linux.EPOLL.IN | linux.EPOLL.RDHUP)) != 0) {
                const peer_eof = (ev.events & linux.EPOLL.RDHUP) != 0;

                epollHandleRead(epfd, ctx.gpa, &pool, conn, &scratch, peer_eof);
            }
        }
    }
}

pub fn serve(
    io: std.Io,
    gpa: std.mem.Allocator,
    port: u16,
    worker_count: usize,
    mode: Mode,
    ready_cb: *const fn (std.Io, []const u8, u16, usize) void,
) !void {
    ignoreSigpipe();

    const use_io_uring = switch (mode) {
        .io_uring => true,
        .epoll => false,
        .auto => probeIoUring(),
    };

    var barrier = Barrier{};
    const threads = try gpa.alloc(std.Thread, worker_count);

    for (threads) |*t| {
        if (use_io_uring) {
            t.* = try std.Thread.spawn(.{}, runIoUringWorker, .{IoUringWorkerCtx{
                .gpa = gpa,
                .port = port,
                .barrier = &barrier,
            }});
        } else {
            t.* = try std.Thread.spawn(.{}, runEpollWorker, .{EpollWorkerCtx{
                .gpa = gpa,
                .port = port,
                .barrier = &barrier,
            }});
        }
    }

    while (barrier.ready_count.load(.acquire) < worker_count) {
        if (barrier.failed.load(.acquire)) return error.WorkerInitFailed;

        std.atomic.spinLoopHint();
    }

    ready_cb(io, if (use_io_uring) "io_uring" else "epoll", port, worker_count);

    for (threads) |t| t.join();
}
