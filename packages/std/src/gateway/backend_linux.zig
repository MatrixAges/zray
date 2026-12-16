const std = @import("std");
const posix = std.posix;
const linux = std.os.linux;
const types = @import("types.zig");
const pool = @import("pool.zig");
const MAX_FD: usize = 65536;
const LISTEN_TAG: u64 = 0xFFFF_FFFF_0000_0001;
const OP_ACCEPT: u32 = 1;
const OP_RECV: u32 = 2;
const OP_SEND: u32 = 3;
const OP_TIMEOUT: u32 = 4;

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

fn createReusePortListenSocket(listen_addr: types.ListenAddr, port_override: u16, backlog: i32) !struct { fd: linux.fd_t, port: u16 } {
    const af: u32 = switch (listen_addr) {
        .v4 => linux.AF.INET,
        .v6 => linux.AF.INET6,
    };

    const rc = linux.socket(af, linux.SOCK.STREAM | linux.SOCK.NONBLOCK | linux.SOCK.CLOEXEC, 0);

    if (linux.errno(rc) != .SUCCESS) return error.SocketFailed;

    const fd: linux.fd_t = @intCast(rc);
    errdefer _ = linux.close(fd);
    const one: i32 = 1;

    _ = linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.REUSEADDR, std.mem.asBytes(&one), @sizeOf(i32));
    _ = try checkLinux(linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.REUSEPORT, std.mem.asBytes(&one), @sizeOf(i32)));

    switch (listen_addr) {
        .v4 => |v4| {
            const port = if (port_override != 0) port_override else v4.port;

            const addr: linux.sockaddr.in = .{
                .family = linux.AF.INET,
                .port = std.mem.nativeToBig(u16, port),
                .addr = @bitCast(v4.addr),
                .zero = .{ 0, 0, 0, 0, 0, 0, 0, 0 },
            };

            _ = try checkLinux(linux.bind(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.in)));
            _ = try checkLinux(linux.listen(fd, @intCast(backlog)));

            var bound: linux.sockaddr.in = undefined;
            var slen: linux.socklen_t = @sizeOf(linux.sockaddr.in);
            _ = try checkLinux(linux.getsockname(fd, @ptrCast(&bound), &slen));

            return .{ .fd = fd, .port = std.mem.bigToNative(u16, bound.port) };
        },
        .v6 => |v6| {
            const port = if (port_override != 0) port_override else v6.port;

            const addr6: linux.sockaddr.in6 = .{
                .family = linux.AF.INET6,
                .port = std.mem.nativeToBig(u16, port),
                .flowinfo = 0,
                .addr = v6.addr,
                .scope_id = 0,
            };

            _ = try checkLinux(linux.bind(fd, @ptrCast(&addr6), @sizeOf(linux.sockaddr.in6)));
            _ = try checkLinux(linux.listen(fd, @intCast(backlog)));
            var bound6: linux.sockaddr.in6 = undefined;
            var slen: linux.socklen_t = @sizeOf(linux.sockaddr.in6);
            _ = try checkLinux(linux.getsockname(fd, @ptrCast(&bound6), &slen));

            return .{ .fd = fd, .port = std.mem.bigToNative(u16, bound6.port) };
        },
    }
}

pub fn LinuxReactor(comptime Handler: type) type {
    return struct {
        const Barrier = struct {
            ready_count: std.atomic.Value(usize) = .init(0),
            failed: std.atomic.Value(bool) = .init(false),
            bound_ready: std.atomic.Value(bool) = .init(false),
            bound_port: std.atomic.Value(u16) = .init(0),
        };
        const WorkerCtx = struct {
            worker_index: usize,
            gpa: std.mem.Allocator,
            listen_addr: types.ListenAddr,
            backlog: i32,
            handler_ctx: Handler.Context,
            control: ?*types.ServerControl,
            barrier: *Barrier,
        };

        fn isStopping(ctrl: ?*types.ServerControl) bool {
            if (ctrl) |c| return c.isStopped();

            return false;
        }
        fn openWorkerSocket(ctx: WorkerCtx) !linux.fd_t {
            if (ctx.worker_index == 0) {
                const bound = try createReusePortListenSocket(ctx.listen_addr, 0, ctx.backlog);

                ctx.barrier.bound_port.store(bound.port, .release);
                ctx.barrier.bound_ready.store(true, .release);

                return bound.fd;
            }

            while (!ctx.barrier.bound_ready.load(.acquire)) {
                if (ctx.barrier.failed.load(.acquire)) return error.WorkerInitFailed;

                std.atomic.spinLoopHint();
            }

            const bound = try createReusePortListenSocket(ctx.listen_addr, ctx.barrier.bound_port.load(.acquire), ctx.backlog);

            return bound.fd;
        }
        fn closePoolConnections(
            ctx: Handler.Context,
            gpa: std.mem.Allocator,
            conn_pool: *pool.ChunkedConnPool,
            states: []Handler.ConnState,
            epfd: ?linux.fd_t,
        ) void {
            for (conn_pool.chunks[0..conn_pool.chunk_count]) |maybe_chunk| {
                if (maybe_chunk) |chunk| {
                    for (&chunk.slots) |*slot| {
                        if (slot.active) {
                            const fd: linux.fd_t = @intCast(slot.os_handle);

                            if (fd >= 0) {
                                if (epfd) |ep| {
                                    _ = linux.epoll_ctl(ep, linux.EPOLL.CTL_DEL, fd, null);
                                }

                                _ = linux.close(fd);
                            }

                            Handler.onClose(ctx, gpa, slot, &states[slot.slot_idx]);
                            conn_pool.release(slot);
                        }
                    }
                }
            }
        }
        fn closeAndRelease(
            ctx: Handler.Context,
            gpa: std.mem.Allocator,
            conn_pool: *pool.ChunkedConnPool,
            states: []Handler.ConnState,
            conn: *pool.Conn,
        ) void {
            const fd: linux.fd_t = @intCast(conn.os_handle);

            if (fd >= 0) _ = linux.close(fd);

            Handler.onClose(ctx, gpa, conn, &states[conn.slot_idx]);
            conn_pool.release(conn);
        }
        fn ensureSqSpace(ring: *linux.IoUring) void {
            if (ring.sq_ready() >= ring.sq.sqes.len - 8) {
                _ = ring.submit() catch {};
            }
        }
        fn armRingTimeout(ring: *linux.IoUring, ts: *const linux.kernel_timespec) void {
            ensureSqSpace(ring);

            _ = ring.timeout(encodeUserData(OP_TIMEOUT, 0), ts, 0, 0) catch {};
        }
        fn queueRecv(
            ctx: Handler.Context,
            gpa: std.mem.Allocator,
            ring: *linux.IoUring,
            conn_pool: *pool.ChunkedConnPool,
            states: []Handler.ConnState,
            conn: *pool.Conn,
        ) void {
            ensureSqSpace(ring);

            const fd: linux.fd_t = @intCast(conn.os_handle);
            const slice = conn.prepareReadSlice();

            if (slice.len == 0) {
                closeAndRelease(ctx, gpa, conn_pool, states, conn);

                return;
            }

            _ = ring.recv(encodeUserData(OP_RECV, conn.slot_idx), fd, .{ .buffer = slice }, 0) catch {
                closeAndRelease(ctx, gpa, conn_pool, states, conn);

                return;
            };

            conn.in_flight += 1;
        }
        fn queueSend(
            ctx: Handler.Context,
            gpa: std.mem.Allocator,
            ring: *linux.IoUring,
            conn_pool: *pool.ChunkedConnPool,
            states: []Handler.ConnState,
            conn: *pool.Conn,
            scratch: *pool.WorkerScratch,
        ) void {
            const fd: linux.fd_t = @intCast(conn.os_handle);

            while (conn.scatter_body != null and conn.dyn_write == null) {
                var iov: [2]posix.iovec_const = undefined;
                var iov_len: usize = 0;
                const hdr = conn.pendingHeaderSlice();
                const body = conn.pendingScatterSlice();

                if (hdr.len > 0) {
                    iov[iov_len] = .{ .base = hdr.ptr, .len = hdr.len };
                    iov_len += 1;
                }

                if (body.len > 0) {
                    iov[iov_len] = .{ .base = body.ptr, .len = body.len };
                    iov_len += 1;
                }

                if (iov_len == 0) break;

                const msg = linux.msghdr_const{
                    .name = null,
                    .namelen = 0,
                    .iov = &iov,
                    .iovlen = iov_len,
                    .control = null,
                    .controllen = 0,
                    .flags = 0,
                };

                const rc = linux.sendmsg(fd, &msg, linux.MSG.NOSIGNAL | linux.MSG.DONTWAIT);
                const err = linux.errno(rc);

                if (err == .SUCCESS) {
                    if (rc == 0) {
                        closeAndRelease(ctx, gpa, conn_pool, states, conn);

                        return;
                    }

                    switch (Handler.onWrite(ctx, gpa, conn, &states[conn.slot_idx], rc, scratch)) {
                        .continue_write, .send_ready => continue,
                        .need_read => {
                            queueRecv(ctx, gpa, ring, conn_pool, states, conn);

                            return;
                        },
                        .close_now => {
                            closeAndRelease(ctx, gpa, conn_pool, states, conn);

                            return;
                        },
                    }
                }

                if (err == .INTR) continue;

                if (err == .AGAIN) {
                    if (!conn.spillScatterToDyn(gpa)) {
                        closeAndRelease(ctx, gpa, conn_pool, states, conn);

                        return;
                    }

                    break;
                }

                closeAndRelease(ctx, gpa, conn_pool, states, conn);

                return;
            }

            ensureSqSpace(ring);

            const slice = conn.pendingWriteSlice();

            if (slice.len == 0) {
                if (conn.close_after_write or conn.peer_eof) {
                    closeAndRelease(ctx, gpa, conn_pool, states, conn);
                } else {
                    queueRecv(ctx, gpa, ring, conn_pool, states, conn);
                }

                return;
            }

            _ = ring.send(encodeUserData(OP_SEND, conn.slot_idx), fd, slice, linux.MSG.NOSIGNAL) catch {
                closeAndRelease(ctx, gpa, conn_pool, states, conn);

                return;
            };

            conn.in_flight += 1;
        }
        fn runIoUringWorker(ctx: WorkerCtx) void {
            const listen_fd = openWorkerSocket(ctx) catch {
                ctx.barrier.failed.store(true, .release);

                return;
            };

            defer _ = linux.close(listen_fd);

            var ring = initWorkerRing() catch {
                ctx.barrier.failed.store(true, .release);

                return;
            };

            defer ring.deinit();

            var conn_pool = pool.ChunkedConnPool.init(ctx.gpa) catch {
                ctx.barrier.failed.store(true, .release);

                return;
            };

            const states = ctx.gpa.alloc(Handler.ConnState, pool.MAX_SLOTS) catch {
                conn_pool.deinit();
                ctx.barrier.failed.store(true, .release);

                return;
            };

            defer ctx.gpa.free(states);

            defer {
                closePoolConnections(ctx.handler_ctx, ctx.gpa, &conn_pool, states, null);
                conn_pool.deinit();
            }

            var scratch = pool.WorkerScratch.init(ctx.gpa);

            defer scratch.deinit();

            _ = ring.accept(encodeUserData(OP_ACCEPT, 0), listen_fd, null, null, linux.SOCK.NONBLOCK | linux.SOCK.CLOEXEC) catch {
                ctx.barrier.failed.store(true, .release);

                return;
            };

            var timeout_ts = linux.kernel_timespec{ .sec = 0, .nsec = 50_000_000 };

            armRingTimeout(&ring, &timeout_ts);

            _ = ctx.barrier.ready_count.fetchAdd(1, .release);
            var cqes: [256]linux.io_uring_cqe = undefined;

            while (!isStopping(ctx.control)) {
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

                    if (op == OP_TIMEOUT) {
                        if (!isStopping(ctx.control)) armRingTimeout(&ring, &timeout_ts);

                        continue;
                    }

                    if (op == OP_ACCEPT) {
                        ensureSqSpace(&ring);

                        _ = ring.accept(encodeUserData(OP_ACCEPT, 0), listen_fd, null, null, linux.SOCK.NONBLOCK | linux.SOCK.CLOEXEC) catch {};

                        if (cqe.res < 0) continue;

                        const client_fd: linux.fd_t = @intCast(cqe.res);

                        setTcpNoDelay(client_fd);

                        const conn = conn_pool.alloc() orelse {
                            _ = linux.close(client_fd);

                            continue;
                        };

                        conn.os_handle = @intCast(client_fd);

                        Handler.onAccept(ctx.handler_ctx, conn, &states[conn.slot_idx]);
                        queueRecv(ctx.handler_ctx, ctx.gpa, &ring, &conn_pool, states, conn);

                        continue;
                    }

                    const slot_idx = decodeSlot(cqe.user_data);
                    const conn = conn_pool.get(slot_idx) orelse continue;

                    if (!conn.active) continue;
                    if (conn.in_flight > 0) conn.in_flight -= 1;

                    if (cqe.res < 0) {
                        const errno_val: linux.E = @fromBackingInt(@intCast(@as(u16, @intCast(-cqe.res))));

                        if (errno_val == .INTR or errno_val == .AGAIN) {
                            if (op == OP_RECV) {
                                queueRecv(ctx.handler_ctx, ctx.gpa, &ring, &conn_pool, states, conn);
                            } else {
                                queueSend(ctx.handler_ctx, ctx.gpa, &ring, &conn_pool, states, conn, &scratch);
                            }

                            continue;
                        }

                        closeAndRelease(ctx.handler_ctx, ctx.gpa, &conn_pool, states, conn);

                        continue;
                    }

                    if (op == OP_RECV) {
                        const n: usize = @intCast(cqe.res);

                        switch (Handler.onRead(ctx.handler_ctx, ctx.gpa, conn, &states[conn.slot_idx], n, &scratch, false)) {
                            .need_more_read => queueRecv(ctx.handler_ctx, ctx.gpa, &ring, &conn_pool, states, conn),
                            .send_ready => queueSend(ctx.handler_ctx, ctx.gpa, &ring, &conn_pool, states, conn, &scratch),
                            .close_now => closeAndRelease(ctx.handler_ctx, ctx.gpa, &conn_pool, states, conn),
                        }
                    } else if (op == OP_SEND) {
                        const n: usize = @intCast(cqe.res);

                        switch (Handler.onWrite(ctx.handler_ctx, ctx.gpa, conn, &states[conn.slot_idx], n, &scratch)) {
                            .continue_write, .send_ready => queueSend(ctx.handler_ctx, ctx.gpa, &ring, &conn_pool, states, conn, &scratch),
                            .need_read => queueRecv(ctx.handler_ctx, ctx.gpa, &ring, &conn_pool, states, conn),
                            .close_now => closeAndRelease(ctx.handler_ctx, ctx.gpa, &conn_pool, states, conn),
                        }
                    }
                }

                scratch.resetRequest();
            }
        }
        fn epollCloseConn(
            ctx: Handler.Context,
            gpa: std.mem.Allocator,
            epfd: linux.fd_t,
            conn_pool: *pool.ChunkedConnPool,
            states: []Handler.ConnState,
            conn: *pool.Conn,
        ) void {
            const fd: linux.fd_t = @intCast(conn.os_handle);

            if (fd >= 0) {
                _ = linux.epoll_ctl(epfd, linux.EPOLL.CTL_DEL, fd, null);
                _ = linux.close(fd);
            }

            Handler.onClose(ctx, gpa, conn, &states[conn.slot_idx]);
            conn_pool.release(conn);
        }

        fn epollSetOut(epfd: linux.fd_t, conn: *pool.Conn, enable: bool) void {
            if (conn.write_armed == enable) return;

            const fd: linux.fd_t = @intCast(conn.os_handle);

            var ev = linux.epoll_event{
                .events = @as(u32, linux.EPOLL.IN | linux.EPOLL.ET | linux.EPOLL.RDHUP) | (if (enable) @as(u32, linux.EPOLL.OUT) else 0),
                .data = .{ .u64 = conn.slot_idx },
            };

            _ = linux.epoll_ctl(epfd, linux.EPOLL.CTL_MOD, fd, &ev);
            conn.write_armed = enable;
        }
        fn epollRearmIn(epfd: linux.fd_t, conn: *pool.Conn) void {
            const fd: linux.fd_t = @intCast(conn.os_handle);

            var ev = linux.epoll_event{
                .events = linux.EPOLL.IN | linux.EPOLL.ET | linux.EPOLL.RDHUP,
                .data = .{ .u64 = conn.slot_idx },
            };

            _ = linux.epoll_ctl(epfd, linux.EPOLL.CTL_MOD, fd, &ev);
        }
        fn epollFlushWrite(
            ctx: Handler.Context,
            gpa: std.mem.Allocator,
            epfd: linux.fd_t,
            conn_pool: *pool.ChunkedConnPool,
            states: []Handler.ConnState,
            conn: *pool.Conn,
            scratch: *pool.WorkerScratch,
        ) bool {
            const fd: linux.fd_t = @intCast(conn.os_handle);

            while (conn.hasPendingWrite()) {
                const rc: usize = if (conn.scatter_body != null and conn.dyn_write == null) blk: {
                    var iov: [2]posix.iovec_const = undefined;
                    var iov_len: usize = 0;
                    const hdr = conn.pendingHeaderSlice();
                    const body = conn.pendingScatterSlice();

                    if (hdr.len > 0) {
                        iov[iov_len] = .{ .base = hdr.ptr, .len = hdr.len };
                        iov_len += 1;
                    }

                    if (body.len > 0) {
                        iov[iov_len] = .{ .base = body.ptr, .len = body.len };
                        iov_len += 1;
                    }

                    if (iov_len == 0) break :blk 0;

                    break :blk linux.writev(fd, &iov, iov_len);
                } else blk: {
                    const rem = conn.pendingWriteSlice();

                    break :blk linux.sendto(fd, rem.ptr, rem.len, linux.MSG.NOSIGNAL, null, 0);
                };

                const err = linux.errno(rc);

                if (err == .SUCCESS) {
                    if (rc == 0) {
                        epollCloseConn(ctx, gpa, epfd, conn_pool, states, conn);

                        return false;
                    }

                    switch (Handler.onWrite(ctx, gpa, conn, &states[conn.slot_idx], rc, scratch)) {
                        .continue_write, .send_ready => continue,
                        .need_read => {
                            epollSetOut(epfd, conn, false);

                            return true;
                        },
                        .close_now => {
                            epollCloseConn(ctx, gpa, epfd, conn_pool, states, conn);

                            return false;
                        },
                    }
                }

                if (err == .INTR) continue;

                if (err == .AGAIN) {
                    if (conn.scatter_body != null) {
                        if (!conn.spillScatterToDyn(gpa)) {
                            epollCloseConn(ctx, gpa, epfd, conn_pool, states, conn);

                            return false;
                        }
                    }

                    epollSetOut(epfd, conn, true);

                    return true;
                }

                epollCloseConn(ctx, gpa, epfd, conn_pool, states, conn);

                return false;
            }

            if (conn.close_after_write or conn.peer_eof) {
                epollCloseConn(ctx, gpa, epfd, conn_pool, states, conn);

                return false;
            }

            epollSetOut(epfd, conn, false);

            return true;
        }
        fn epollHandleRead(
            ctx: Handler.Context,
            gpa: std.mem.Allocator,
            epfd: linux.fd_t,
            conn_pool: *pool.ChunkedConnPool,
            states: []Handler.ConnState,
            conn: *pool.Conn,
            scratch: *pool.WorkerScratch,
            peer_eof: bool,
        ) void {
            if (conn.write_armed) {
                if (peer_eof) conn.peer_eof = true;

                return;
            }

            const fd: linux.fd_t = @intCast(conn.os_handle);
            var flushed_count: u8 = 0;

            while (true) {
                const avail = conn.prepareReadSlice();

                if (avail.len == 0) {
                    epollCloseConn(ctx, gpa, epfd, conn_pool, states, conn);

                    return;
                }

                const rc = linux.recvfrom(fd, avail.ptr, avail.len, 0, null, null);
                const err = linux.errno(rc);

                if (err == .SUCCESS) {
                    if (rc == 0) {
                        conn.peer_eof = true;

                        break;
                    }

                    switch (Handler.onRead(ctx, gpa, conn, &states[conn.slot_idx], rc, scratch, false)) {
                        .need_more_read => continue,
                        .send_ready => {
                            const flushed = epollFlushWrite(ctx, gpa, epfd, conn_pool, states, conn, scratch);

                            scratch.resetRequest();

                            if (!flushed) return;
                            if (conn.write_armed) return;

                            flushed_count += 1;

                            if (flushed_count >= 4) {
                                epollRearmIn(epfd, conn);

                                return;
                            }

                            continue;
                        },
                        .close_now => {
                            epollCloseConn(ctx, gpa, epfd, conn_pool, states, conn);

                            return;
                        },
                    }
                }

                if (err == .INTR) continue;
                if (err == .AGAIN) break;

                epollCloseConn(ctx, gpa, epfd, conn_pool, states, conn);

                return;
            }

            if (peer_eof) conn.peer_eof = true;

            if (conn.peer_eof and !conn.hasPendingWrite() and !conn.close_after_write) {
                switch (Handler.onRead(ctx, gpa, conn, &states[conn.slot_idx], 0, scratch, false)) {
                    .send_ready => {
                        _ = epollFlushWrite(ctx, gpa, epfd, conn_pool, states, conn, scratch);

                        scratch.resetRequest();

                        return;
                    },
                    .need_more_read, .close_now => {
                        epollCloseConn(ctx, gpa, epfd, conn_pool, states, conn);

                        return;
                    },
                }
            }

            if (conn.hasPendingWrite() and !conn.write_armed) {
                _ = epollFlushWrite(ctx, gpa, epfd, conn_pool, states, conn, scratch);

                scratch.resetRequest();
            } else if (conn.peer_eof or conn.close_after_write) {
                epollCloseConn(ctx, gpa, epfd, conn_pool, states, conn);
            }
        }
        fn runEpollWorker(ctx: WorkerCtx) void {
            const listen_fd = openWorkerSocket(ctx) catch {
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

            var conn_pool = pool.ChunkedConnPool.init(ctx.gpa) catch {
                ctx.barrier.failed.store(true, .release);

                return;
            };

            const states = ctx.gpa.alloc(Handler.ConnState, pool.MAX_SLOTS) catch {
                conn_pool.deinit();
                ctx.barrier.failed.store(true, .release);

                return;
            };

            defer ctx.gpa.free(states);

            defer {
                closePoolConnections(ctx.handler_ctx, ctx.gpa, &conn_pool, states, epfd);
                conn_pool.deinit();
            }

            var scratch = pool.WorkerScratch.init(ctx.gpa);

            defer scratch.deinit();

            _ = ctx.barrier.ready_count.fetchAdd(1, .release);

            var events: [256]linux.epoll_event = undefined;

            while (!isStopping(ctx.control)) {
                const wait_rc = linux.epoll_wait(epfd, &events, events.len, 50);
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

                            const conn = conn_pool.alloc() orelse {
                                _ = linux.close(client_fd);

                                continue;
                            };

                            conn.os_handle = @intCast(client_fd);

                            Handler.onAccept(ctx.handler_ctx, conn, &states[conn.slot_idx]);

                            var cev = linux.epoll_event{
                                .events = linux.EPOLL.IN | linux.EPOLL.ET | linux.EPOLL.RDHUP,
                                .data = .{ .u64 = conn.slot_idx },
                            };

                            if (linux.errno(linux.epoll_ctl(epfd, linux.EPOLL.CTL_ADD, client_fd, &cev)) != .SUCCESS) {
                                _ = linux.close(client_fd);

                                Handler.onClose(ctx.handler_ctx, ctx.gpa, conn, &states[conn.slot_idx]);
                                conn_pool.release(conn);
                            }
                        }

                        continue;
                    }

                    const slot_idx: u16 = @intCast(ev.data.u64 & 0xFFFF);
                    const conn = conn_pool.get(slot_idx) orelse continue;

                    if (!conn.active) continue;

                    if ((ev.events & (linux.EPOLL.ERR | linux.EPOLL.HUP)) != 0 and (ev.events & linux.EPOLL.IN) == 0) {
                        epollCloseConn(ctx.handler_ctx, ctx.gpa, epfd, &conn_pool, states, conn);

                        continue;
                    }

                    if ((ev.events & linux.EPOLL.OUT) != 0) {
                        if (!epollFlushWrite(ctx.handler_ctx, ctx.gpa, epfd, &conn_pool, states, conn, &scratch)) continue;
                        if (conn.write_armed) continue;
                    }

                    if ((ev.events & (linux.EPOLL.IN | linux.EPOLL.RDHUP)) != 0) {
                        const peer_eof = (ev.events & linux.EPOLL.RDHUP) != 0;

                        epollHandleRead(ctx.handler_ctx, ctx.gpa, epfd, &conn_pool, states, conn, &scratch, peer_eof);
                    }
                }

                for (events[0..wait_rc]) |ev| {
                    if (ev.data.u64 == LISTEN_TAG) continue;

                    const slot_idx: u16 = @intCast(ev.data.u64 & 0xFFFF);
                    const conn = conn_pool.get(slot_idx) orelse continue;

                    if (conn.active and conn.scatter_body != null) {
                        if (!conn.spillScatterToDyn(ctx.gpa)) {
                            epollCloseConn(ctx.handler_ctx, ctx.gpa, epfd, &conn_pool, states, conn);
                        }
                    }
                }

                scratch.resetRequest();
            }
        }
        pub fn serve(
            gpa: std.mem.Allocator,
            config: types.ListenConfig,
            handler_ctx: Handler.Context,
        ) !void {
            ignoreSigpipe();

            const listen_addr = try types.ListenAddr.parse(config.listen);
            const backlog: i32 = @intCast(@max(@as(usize, 128), @min(config.max_connections, 4096)));

            const use_io_uring = switch (config.backend_mode) {
                .primary => true,
                .fallback => false,
                .auto => probeIoUring(),
            };

            const worker_count = config.resolveWorkerCount();
            var barrier = Barrier{};
            const threads = try gpa.alloc(std.Thread, worker_count);
            var spawned: usize = 0;

            defer {
                for (threads[0..spawned]) |t| t.join();

                gpa.free(threads);
            }

            for (0..worker_count) |i| {
                const wctx = WorkerCtx{
                    .worker_index = i,
                    .gpa = gpa,
                    .listen_addr = listen_addr,
                    .backlog = backlog,
                    .handler_ctx = handler_ctx,
                    .control = config.control,
                    .barrier = &barrier,
                };

                threads[i] = if (use_io_uring)
                    try std.Thread.spawn(.{}, runIoUringWorker, .{wctx})

                else
                    try std.Thread.spawn(.{}, runEpollWorker, .{wctx});

                spawned += 1;
            }

            while (barrier.ready_count.load(.acquire) < worker_count) {
                if (barrier.failed.load(.acquire)) return error.WorkerInitFailed;

                std.atomic.spinLoopHint();
            }

            const bound_port = barrier.bound_port.load(.acquire);

            if (config.control) |ctrl| ctrl.setPort(bound_port);

            if (config.ready_cb) |cb| {
                cb(config.ready_ctx, bound_port, if (use_io_uring) "io_uring" else "epoll", worker_count);
            }
        }
    };
}
