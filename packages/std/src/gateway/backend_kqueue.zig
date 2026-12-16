const std = @import("std");
const posix = std.posix;
const c = std.c;
const types = @import("types.zig");
const pool = @import("pool.zig");
const MAX_FD: usize = 65536;
const ACCEPT_LISTEN_TAG: usize = 1;

pub fn KqueueReactor(comptime Handler: type) type {
    return struct {
        const Barrier = struct {
            ready_count: std.atomic.Value(usize) = .init(0),
            failed: std.atomic.Value(bool) = .init(false),
        };
        const Worker = struct {
            kq: c_int,
            allocator: std.mem.Allocator,
            ctx: Handler.Context,
            control: ?*types.ServerControl,
            stopped: std.atomic.Value(bool) = .init(false),
            pool: pool.ChunkedConnPool,
            states: []Handler.ConnState,
            scratch: pool.WorkerScratch,
            fd_to_slot: []u16,
            fn init(
                allocator: std.mem.Allocator,
                ctx: Handler.Context,
                control: ?*types.ServerControl,
            ) !Worker {
                const kq = c.kqueue();

                if (kq < 0) return error.KqueueFailed;

                errdefer _ = c.close(kq);
                var conn_pool = try pool.ChunkedConnPool.init(allocator);

                errdefer conn_pool.deinit();

                const states = try allocator.alloc(Handler.ConnState, pool.MAX_SLOTS);

                errdefer allocator.free(states);

                const fd_to_slot = try allocator.alloc(u16, MAX_FD);

                errdefer allocator.free(fd_to_slot);
                @memset(fd_to_slot, pool.INVALID_SLOT);

                return .{
                    .kq = kq,
                    .allocator = allocator,
                    .ctx = ctx,
                    .control = control,
                    .pool = conn_pool,
                    .states = states,
                    .scratch = pool.WorkerScratch.init(allocator),
                    .fd_to_slot = fd_to_slot,
                };
            }
            fn deinit(self: *Worker) void {
                for (self.pool.chunks[0..self.pool.chunk_count]) |maybe_chunk| {
                    if (maybe_chunk) |chunk| {
                        for (&chunk.slots) |*slot| {
                            if (slot.active) {
                                const fd: c_int = @intCast(slot.os_handle);

                                Handler.onClose(self.ctx, self.allocator, slot, &self.states[slot.slot_idx]);

                                if (slot.os_handle < MAX_FD) {
                                    self.fd_to_slot[slot.os_handle] = pool.INVALID_SLOT;
                                }

                                if (fd >= 0) _ = c.close(fd);

                                self.pool.release(slot);
                            }
                        }
                    }
                }

                self.pool.deinit();
                self.scratch.deinit();
                self.allocator.free(self.states);
                self.allocator.free(self.fd_to_slot);

                _ = c.close(self.kq);
            }
            fn getExistingSlot(self: *Worker, fd: c_int) ?*pool.Conn {
                if (fd < 0 or fd >= @as(c_int, @intCast(MAX_FD))) return null;

                return self.pool.get(self.fd_to_slot[@intCast(fd)]);
            }
            fn getOrAllocSlot(self: *Worker, fd: c_int) ?*pool.Conn {
                if (fd < 0 or fd >= @as(c_int, @intCast(MAX_FD))) return null;

                const ufd: usize = @intCast(fd);

                if (self.fd_to_slot[ufd] != pool.INVALID_SLOT) {
                    return self.pool.get(self.fd_to_slot[ufd]);
                }

                const slot = self.pool.alloc() orelse return null;

                slot.os_handle = ufd;
                self.fd_to_slot[ufd] = slot.slot_idx;

                Handler.onAccept(self.ctx, slot, &self.states[slot.slot_idx]);

                return slot;
            }
            fn closeFd(self: *Worker, fd: c_int) void {
                if (fd >= 0 and fd < @as(c_int, @intCast(MAX_FD))) {
                    const ufd: usize = @intCast(fd);
                    const idx = self.fd_to_slot[ufd];

                    if (idx != pool.INVALID_SLOT) {
                        if (self.pool.get(idx)) |slot| {
                            Handler.onClose(self.ctx, self.allocator, slot, &self.states[slot.slot_idx]);
                            self.pool.release(slot);
                        }

                        self.fd_to_slot[ufd] = pool.INVALID_SLOT;
                    }
                }

                if (fd >= 0) _ = c.close(fd);
            }
            fn armWrite(self: *Worker, conn: *pool.Conn) void {
                if (conn.write_armed) return;

                if (conn.scatter_body != null) {
                    if (!conn.spillScatterToDyn(self.allocator)) {
                        self.closeFd(@intCast(conn.os_handle));

                        return;
                    }
                }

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
            fn rearmRead(self: *Worker, fd: c_int) void {
                const ev = [1]c.Kevent{.{
                    .ident = @intCast(fd),
                    .filter = c.EVFILT.READ,
                    .flags = c.EV.ADD | c.EV.CLEAR,
                    .fflags = 0,
                    .data = 0,
                    .udata = 0,
                }};

                var empty: [0]c.Kevent = undefined;

                _ = c.kevent(self.kq, &ev, 1, &empty, 0, null);
            }
            fn flushWrite(self: *Worker, conn: *pool.Conn) bool {
                const fd: c_int = @intCast(conn.os_handle);

                while (conn.hasPendingWrite()) {
                    const rc: isize = if (conn.scatter_body != null and conn.dyn_write == null) blk: {
                        var iov: [2]posix.iovec_const = undefined;
                        var iov_len: c_uint = 0;
                        const hdr = conn.pendingHeaderSlice();
                        const body = conn.pendingScatterSlice();

                        if (hdr.len > 0) {
                            iov[@intCast(iov_len)] = .{ .base = hdr.ptr, .len = hdr.len };

                            iov_len += 1;
                        }

                        if (body.len > 0) {
                            iov[@intCast(iov_len)] = .{ .base = body.ptr, .len = body.len };

                            iov_len += 1;
                        }

                        if (iov_len == 0) break :blk 0;

                        break :blk c.writev(fd, &iov, iov_len);
                    } else blk: {
                        const rem = conn.pendingWriteSlice();

                        break :blk c.send(fd, rem.ptr, rem.len, 0);
                    };

                    if (rc > 0) {
                        const wact = Handler.onWrite(
                            self.ctx,
                            self.allocator,
                            conn,
                            &self.states[conn.slot_idx],
                            @intCast(rc),
                            &self.scratch,
                        );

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
                        if (conn.scatter_body != null and !conn.spillScatterToDyn(self.allocator)) {
                            self.closeFd(fd);

                            return false;
                        }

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
            fn handleRead(self: *Worker, conn: *pool.Conn, peer_eof: bool) void {
                if (conn.write_armed) {
                    if (peer_eof) conn.peer_eof = true;

                    return;
                }

                const fd: c_int = @intCast(conn.os_handle);
                var flushed_count: u8 = 0;

                while (true) {
                    const avail = conn.prepareReadSlice();

                    if (avail.len == 0) {
                        self.closeFd(fd);

                        return;
                    }

                    const rc = c.recv(fd, avail.ptr, avail.len, 0);

                    if (rc > 0) {
                        const act = Handler.onRead(
                            self.ctx,
                            self.allocator,
                            conn,
                            &self.states[conn.slot_idx],
                            @intCast(rc),
                            &self.scratch,
                            false,
                        );

                        switch (act) {
                            .need_more_read => continue,
                            .send_ready => {
                                const flushed = self.flushWrite(conn);

                                self.scratch.resetRequest();

                                if (!flushed) return;
                                if (conn.write_armed) return;

                                flushed_count += 1;

                                if (flushed_count >= 4) {
                                    self.rearmRead(fd);

                                    return;
                                }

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

                if (peer_eof) conn.peer_eof = true;

                if (conn.peer_eof and !conn.hasPendingWrite() and !conn.close_after_write) {
                    switch (Handler.onRead(self.ctx, self.allocator, conn, &self.states[conn.slot_idx], 0, &self.scratch, false)) {
                        .send_ready => {
                            _ = self.flushWrite(conn);

                            self.scratch.resetRequest();

                            return;
                        },
                        .need_more_read, .close_now => {
                            self.closeFd(fd);

                            return;
                        },
                    }
                }

                if (conn.hasPendingWrite() and !conn.write_armed) {
                    _ = self.flushWrite(conn);

                    self.scratch.resetRequest();
                } else if (conn.peer_eof or conn.close_after_write) {
                    self.closeFd(fd);
                }
            }

            fn finishBatch(self: *Worker, events: []const c.Kevent) void {
                for (events) |ev| {
                    const fd: c_int = @intCast(ev.ident);
                    const conn = self.getExistingSlot(fd) orelse continue;

                    if (conn.scatter_body != null) {
                        if (!conn.spillScatterToDyn(self.allocator)) {
                            self.closeFd(fd);
                        }
                    }
                }

                self.scratch.resetRequest();
            }
            fn isStopping(self: *Worker) bool {
                if (self.stopped.load(.acquire)) return true;
                if (self.control) |ctrl| return ctrl.isStopped();

                return false;
            }
            fn run(self: *Worker, barrier: *Barrier) void {
                _ = barrier.ready_count.fetchAdd(1, .release);

                var events: [256]c.Kevent = undefined;
                const ts = c.timespec{ .sec = 0, .nsec = 50_000_000 };

                while (!self.isStopping()) {
                    const n = c.kevent(self.kq, &.{}, 0, &events, events.len, &ts);

                    if (n < 0) {
                        if (posix.errno(n) == .INTR) continue;

                        break;
                    }

                    if (n == 0) continue;

                    const batch = events[0..@intCast(n)];

                    for (batch) |ev| {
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

                            const ok = self.flushWrite(conn);

                            if (ok and !conn.write_armed) self.rearmRead(fd);
                        }
                    }

                    self.finishBatch(batch);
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

        fn openListenSocket(listen_addr: types.ListenAddr, backlog: c_uint) !struct { fd: c_int, port: u16 } {
            const af: c_uint = switch (listen_addr) {
                .v4 => c.AF.INET,
                .v6 => c.AF.INET6,
            };

            const listen_fd = c.socket(af, c.SOCK.STREAM, 0);

            if (listen_fd < 0) return error.SocketFailed;

            errdefer _ = c.close(listen_fd);
            const one: c_int = 1;

            _ = c.setsockopt(listen_fd, c.SOL.SOCKET, c.SO.REUSEADDR, &one, @sizeOf(c_int));

            switch (listen_addr) {
                .v4 => |v4| {
                    var addr = posix.sockaddr.in{
                        .family = c.AF.INET,
                        .port = std.mem.nativeToBig(u16, v4.port),
                        .addr = @bitCast(v4.addr),
                        .zero = .{ 0, 0, 0, 0, 0, 0, 0, 0 },
                    };

                    if (c.bind(listen_fd, @ptrCast(&addr), @sizeOf(posix.sockaddr.in)) < 0) {
                        return error.BindFailed;
                    }

                    if (c.listen(listen_fd, backlog) < 0) {
                        return error.ListenFailed;
                    }

                    var bound: posix.sockaddr.in = undefined;
                    var slen: posix.socklen_t = @sizeOf(posix.sockaddr.in);

                    if (posix.system.getsockname(listen_fd, @ptrCast(&bound), &slen) != 0) {
                        return error.BindFailed;
                    }

                    return .{ .fd = listen_fd, .port = std.mem.bigToNative(u16, bound.port) };
                },
                .v6 => |v6| {
                    var addr6 = posix.sockaddr.in6{
                        .family = c.AF.INET6,
                        .port = std.mem.nativeToBig(u16, v6.port),
                        .flowinfo = 0,
                        .addr = v6.addr,
                        .scope_id = 0,
                    };

                    if (c.bind(listen_fd, @ptrCast(&addr6), @sizeOf(posix.sockaddr.in6)) < 0) {
                        return error.BindFailed;
                    }

                    if (c.listen(listen_fd, backlog) < 0) {
                        return error.ListenFailed;
                    }

                    var bound6: posix.sockaddr.in6 = undefined;
                    var slen: posix.socklen_t = @sizeOf(posix.sockaddr.in6);

                    if (posix.system.getsockname(listen_fd, @ptrCast(&bound6), &slen) != 0) {
                        return error.BindFailed;
                    }

                    return .{ .fd = listen_fd, .port = std.mem.bigToNative(u16, bound6.port) };
                },
            }
        }
        pub fn serve(
            gpa: std.mem.Allocator,
            config: types.ListenConfig,
            handler_ctx: Handler.Context,
        ) !void {
            posix.sigaction(posix.SIG.PIPE, &.{
                .handler = .{ .handler = posix.SIG.IGN },
                .mask = posix.sigemptyset(),
                .flags = 0,
            }, null);

            const listen_addr = try types.ListenAddr.parse(config.listen);
            const backlog: c_uint = @intCast(@max(@as(usize, 128), @min(config.max_connections, 4096)));
            const bound = try openListenSocket(listen_addr, backlog);
            const listen_fd = bound.fd;
            defer _ = c.close(listen_fd);

            setNonBlock(listen_fd);

            if (config.control) |ctrl| ctrl.setPort(bound.port);

            const accept_kq = c.kqueue();

            if (accept_kq < 0) return error.KqueueFailed;

            defer _ = c.close(accept_kq);

            const listen_reg = [1]c.Kevent{.{
                .ident = @intCast(listen_fd),
                .filter = c.EVFILT.READ,
                .flags = c.EV.ADD | c.EV.CLEAR,
                .fflags = 0,
                .data = 0,
                .udata = ACCEPT_LISTEN_TAG,
            }};

            var empty: [0]c.Kevent = undefined;

            if (c.kevent(accept_kq, &listen_reg, 1, &empty, 0, null) < 0) {
                return error.KqueueFailed;
            }

            const worker_count = config.resolveWorkerCount();
            const workers = try gpa.alloc(Worker, worker_count);
            var initialized: usize = 0;

            errdefer {
                for (workers[0..initialized]) |*w| {
                    w.stopped.store(true, .release);
                    w.deinit();
                }

                gpa.free(workers);
            }

            for (workers) |*w| {
                w.* = try Worker.init(gpa, handler_ctx, config.control);
                initialized += 1;
            }

            const threads = try gpa.alloc(std.Thread, worker_count);
            var spawned: usize = 0;
            var barrier = Barrier{};

            errdefer {
                for (workers) |*w| w.stopped.store(true, .release);
                for (threads[0..spawned]) |t| t.join();

                gpa.free(threads);
            }

            for (workers, 0..) |*w, i| {
                threads[i] = try std.Thread.spawn(.{}, Worker.run, .{ w, &barrier });
                spawned += 1;
            }

            while (barrier.ready_count.load(.acquire) < worker_count) {
                std.atomic.spinLoopHint();
            }

            if (config.ready_cb) |cb| {
                cb(config.ready_ctx, bound.port, "kqueue", worker_count);
            }

            var rr: usize = 0;
            var accept_events: [8]c.Kevent = undefined;
            const ts = c.timespec{ .sec = 0, .nsec = 50_000_000 };
            const one: c_int = 1;

            while (config.control == null or !config.control.?.isStopped()) {
                const nev = c.kevent(accept_kq, &.{}, 0, &accept_events, accept_events.len, &ts);

                if (nev < 0) {
                    if (posix.errno(nev) == .INTR) continue;

                    break;
                }

                if (nev == 0) continue;

                while (true) {
                    const client_fd = c.accept(listen_fd, null, null);

                    if (client_fd < 0) {
                        const err = posix.errno(client_fd);

                        if (err == .INTR) continue;

                        break;
                    }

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

            for (workers) |*w| w.stopped.store(true, .release);
            for (threads) |t| t.join();

            gpa.free(threads);
            for (workers) |*w| w.deinit();

            gpa.free(workers);

            initialized = 0;
        }
    };
}
