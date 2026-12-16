const std = @import("std");
const builtin = @import("builtin");
const types = @import("types.zig");
const pool = @import("pool.zig");
pub const BATCH_SLOTS: usize = 32;
pub const MAX_DGRAM_BUF: usize = 8192;

pub const PeerAddr = union(enum) {
    v4: struct {
        addr: [4]u8,
        port: u16,
    },
    v6: struct {
        addr: [16]u8,
        port: u16,
        scope_id: u32 = 0,
    },
    pub fn eql(a: PeerAddr, b: PeerAddr) bool {
        return switch (a) {
            .v4 => |va| switch (b) {
                .v4 => |vb| va.port == vb.port and std.mem.eql(u8, &va.addr, &vb.addr),
                .v6 => false,
            },
            .v6 => |va| switch (b) {
                .v6 => |vb| va.port == vb.port and va.scope_id == vb.scope_id and std.mem.eql(u8, &va.addr, &vb.addr),
                .v4 => false,
            },
        };
    }
    pub fn hash(self: PeerAddr) u64 {
        var h = std.hash.Wyhash.init(0);

        switch (self) {
            .v4 => |v| {
                h.update(&.{4});
                h.update(&v.addr);
                h.update(std.mem.asBytes(&v.port));
            },
            .v6 => |v| {
                h.update(&.{6});
                h.update(&v.addr);
                h.update(std.mem.asBytes(&v.port));
                h.update(std.mem.asBytes(&v.scope_id));
            },
        }

        return h.final();
    }
};

pub const PeerAddrContext = struct {
    pub fn hash(_: PeerAddrContext, key: PeerAddr) u64 {
        return key.hash();
    }
    pub fn eql(_: PeerAddrContext, a: PeerAddr, b: PeerAddr) bool {
        return a.eql(b);
    }
};

pub const UdpTx = struct {
    ctx: ?*anyopaque,
    sendFn: *const fn (ctx: ?*anyopaque, peer: PeerAddr, payload: []const u8) anyerror!void,
    pub inline fn send(self: *UdpTx, peer: PeerAddr, payload: []const u8) !void {
        return self.sendFn(self.ctx, peer, payload);
    }
};

fn monotonicMs() u64 {
    const ts = std.Io.Timestamp.now(std.Options.debug_io, .awake);

    if (ts.nanoseconds <= 0) return 0;

    return @intCast(@divFloor(ts.nanoseconds, 1_000_000));
}

pub fn UdpReactor(comptime Handler: type) type {
    return struct {
        pub fn serve(gpa: std.mem.Allocator, listen_cfg: types.ListenConfig, ctx: Handler.Context) !void {
            const parsed = try types.ListenAddr.parse(listen_cfg.listen);

            return switch (comptime builtin.os.tag) {
                .macos => MacosUdp(Handler).serve(gpa, listen_cfg, parsed, ctx),
                .linux => LinuxUdp(Handler).serve(gpa, listen_cfg, parsed, ctx),
                .windows => WindowsUdp(Handler).serve(gpa, listen_cfg, parsed, ctx),
                else => @compileError("Unsupported OS for UdpReactor"),
            };
        }
    };
}

fn MacosUdp(comptime Handler: type) type {
    return struct {
        const c = std.c;
        const posix = std.posix;

        const TxCtx = struct {
            fd: c_int,
        };
        const Barrier = struct {
            ready_count: std.atomic.Value(usize) = .init(0),
            failed: std.atomic.Value(bool) = .init(false),
        };
        fn sendViaFd(raw_ctx: ?*anyopaque, peer: PeerAddr, payload: []const u8) !void {
            const tx: *TxCtx = @ptrCast(@alignCast(raw_ctx.?));
            var storage: posix.sockaddr.storage = undefined;
            const addr_len = encodePosixSockaddr(&storage, peer);

            while (true) {
                const n = c.sendto(
                    tx.fd,
                    payload.ptr,
                    payload.len,
                    0,
                    @ptrCast(&storage),
                    addr_len,
                );

                if (n >= 0) return;

                const err = posix.errno(n);

                if (err == .INTR) continue;
                if (err == .AGAIN) return error.WouldBlock;

                return error.SendFailed;
            }
        }
        fn createSocket(addr: types.ListenAddr, port_override: u16) !struct { fd: c_int, port: u16 } {
            const af: c_uint = switch (addr) {
                .v4 => c.AF.INET,
                .v6 => c.AF.INET6,
            };

            const fd = c.socket(af, c.SOCK.DGRAM, 0);

            if (fd < 0) return error.SocketFailed;

            errdefer _ = c.close(fd);
            const flags = c.fcntl(fd, c.F.GETFL, @as(c_int, 0));

            if (flags >= 0) {
                const nb: c_int = @bitCast(c.O{ .NONBLOCK = true });

                _ = c.fcntl(fd, c.F.SETFL, flags | nb);
            }

            _ = c.fcntl(fd, c.F.SETFD, @as(c_int, c.FD_CLOEXEC));

            const one: c_int = 1;
            _ = c.setsockopt(fd, c.SOL.SOCKET, c.SO.REUSEADDR, std.mem.asBytes(&one), @sizeOf(c_int));
            _ = c.setsockopt(fd, c.SOL.SOCKET, c.SO.REUSEPORT, std.mem.asBytes(&one), @sizeOf(c_int));

            switch (addr) {
                .v4 => |v4| {
                    const port = if (port_override != 0) port_override else v4.port;

                    var sin = posix.sockaddr.in{
                        .family = c.AF.INET,
                        .port = std.mem.nativeToBig(u16, port),
                        .addr = @bitCast(v4.addr),
                        .zero = .{ 0, 0, 0, 0, 0, 0, 0, 0 },
                    };

                    if (c.bind(fd, @ptrCast(&sin), @sizeOf(posix.sockaddr.in)) != 0) {
                        return error.BindFailed;
                    }

                    var out_sin: posix.sockaddr.in = undefined;
                    var out_len: posix.socklen_t = @sizeOf(posix.sockaddr.in);

                    if (c.getsockname(fd, @ptrCast(&out_sin), &out_len) != 0) return error.BindFailed;

                    return .{ .fd = fd, .port = std.mem.bigToNative(u16, out_sin.port) };
                },
                .v6 => |v6| {
                    const port = if (port_override != 0) port_override else v6.port;

                    var sin6 = posix.sockaddr.in6{
                        .family = c.AF.INET6,
                        .port = std.mem.nativeToBig(u16, port),
                        .flowinfo = 0,
                        .addr = v6.addr,
                        .scope_id = 0,
                    };

                    if (c.bind(fd, @ptrCast(&sin6), @sizeOf(posix.sockaddr.in6)) != 0) {
                        return error.BindFailed;
                    }

                    var out_sin6: posix.sockaddr.in6 = undefined;
                    var out_len: posix.socklen_t = @sizeOf(posix.sockaddr.in6);

                    if (c.getsockname(fd, @ptrCast(&out_sin6), &out_len) != 0) return error.BindFailed;

                    return .{ .fd = fd, .port = std.mem.bigToNative(u16, out_sin6.port) };
                },
            }
        }
        const WorkerArgs = struct {
            gpa: std.mem.Allocator,
            ctx: Handler.Context,
            fd: c_int,
            control: ?*types.ServerControl,
            barrier: *Barrier,
            total_workers: usize,
        };
        fn runWorker(args: WorkerArgs) void {
            const kq = c.kqueue();

            if (kq < 0) {
                args.barrier.failed.store(true, .release);

                _ = args.barrier.ready_count.fetchAdd(1, .acq_rel);

                return;
            }

            defer {
                _ = c.close(kq);
                _ = c.close(args.fd);
            }

            var changelist = [_]c.Kevent{.{
                .ident = @intCast(args.fd),
                .filter = c.EVFILT.READ,
                .flags = c.EV.ADD | c.EV.ENABLE,
                .fflags = 0,
                .data = 0,
                .udata = 0,
            }};

            if (c.kevent(kq, &changelist, 1, &.{}, 0, null) < 0) {
                args.barrier.failed.store(true, .release);

                _ = args.barrier.ready_count.fetchAdd(1, .acq_rel);

                return;
            }

            var state = Handler.init(args.ctx, args.gpa);

            defer Handler.deinit(args.ctx, args.gpa, &state);

            var scratch = pool.WorkerScratch.init(args.gpa);

            defer scratch.deinit();

            var tx_ctx = TxCtx{ .fd = args.fd };
            var tx = UdpTx{ .ctx = &tx_ctx, .sendFn = sendViaFd };
            _ = args.barrier.ready_count.fetchAdd(1, .acq_rel);

            var events: [16]c.Kevent = undefined;
            var rx_buf: [MAX_DGRAM_BUF]u8 = undefined;
            const timeout = c.timespec{ .sec = 0, .nsec = 10_000_000 };

            while (true) {
                if (args.control) |ctrl| {
                    if (ctrl.isStopped()) break;
                }

                const nev = c.kevent(kq, &.{}, 0, &events, events.len, &timeout);

                if (nev < 0) {
                    if (posix.errno(nev) == .INTR) continue;

                    break;
                }

                const now = monotonicMs();

                if (nev > 0) {
                    var drained: usize = 0;

                    while (drained < 64) : (drained += 1) {
                        var storage: posix.sockaddr.storage = undefined;
                        var addr_len: posix.socklen_t = @sizeOf(posix.sockaddr.storage);
                        const n = c.recvfrom(args.fd, &rx_buf, rx_buf.len, 0, @ptrCast(&storage), &addr_len);

                        if (n >= 0) {
                            const peer = decodePosixSockaddr(&storage) orelse continue;

                            Handler.onDatagram(
                                args.ctx,
                                args.gpa,
                                &state,
                                peer,
                                rx_buf[0..@intCast(n)],
                                now,
                                &tx,
                                &scratch,
                            );

                            scratch.resetRequest();

                            continue;
                        }

                        const err = posix.errno(n);

                        if (err == .INTR) continue;

                        break;
                    }
                }

                Handler.onTick(args.ctx, args.gpa, &state, now, &tx, &scratch);
                scratch.resetRequest();
            }
        }
        fn serve(
            gpa: std.mem.Allocator,
            listen_cfg: types.ListenConfig,
            addr: types.ListenAddr,
            ctx: Handler.Context,
        ) !void {
            const workers = listen_cfg.resolveWorkerCount();
            const sockets = try gpa.alloc(c_int, workers);

            defer gpa.free(sockets);

            var opened: usize = 0;

            errdefer {
                for (sockets[0..opened]) |fd| _ = c.close(fd);
            }

            const first = try createSocket(addr, 0);

            sockets[0] = first.fd;
            opened = 1;

            for (1..workers) |i| {
                const s = try createSocket(addr, first.port);

                sockets[i] = s.fd;
                opened += 1;
            }

            const threads = try gpa.alloc(std.Thread, workers - 1);

            defer gpa.free(threads);

            var barrier = Barrier{};
            var spawned: usize = 0;

            for (1..workers) |i| {
                threads[i - 1] = std.Thread.spawn(.{}, runWorker, .{WorkerArgs{
                    .gpa = gpa,
                    .ctx = ctx,
                    .fd = sockets[i],
                    .control = listen_cfg.control,
                    .barrier = &barrier,
                    .total_workers = workers,
                }}) catch {
                    while (barrier.ready_count.load(.acquire) < spawned) std.atomic.spinLoopHint();
                    if (listen_cfg.control) |ctrl| ctrl.requestStop();
                    for (threads[0..spawned]) |th| th.join();

                    return error.ThreadSpawnFailed;
                };

                spawned += 1;
            }

            opened = 1;

            while (barrier.ready_count.load(.acquire) < spawned) std.atomic.spinLoopHint();
            if (listen_cfg.control) |ctrl| ctrl.setPort(first.port);

            if (listen_cfg.ready_cb) |cb| {
                cb(listen_cfg.ready_ctx, first.port, "kqueue", workers);
            }

            opened = 0;

            runWorker(.{
                .gpa = gpa,
                .ctx = ctx,
                .fd = sockets[0],
                .control = listen_cfg.control,
                .barrier = &barrier,
                .total_workers = workers,
            });

            for (threads[0..spawned]) |th| th.join();

            if (barrier.failed.load(.acquire)) return error.WorkerInitFailed;
        }
    };
}

fn LinuxUdp(comptime Handler: type) type {
    return struct {
        const linux = std.os.linux;
        const posix = std.posix;
        const TIMEOUT_UD: u64 = 0xFFFF_FFFF_0000_0001;

        const TxCtx = struct {
            fd: linux.fd_t,
        };
        const Barrier = struct {
            ready_count: std.atomic.Value(usize) = .init(0),
            failed: std.atomic.Value(bool) = .init(false),
        };
        fn sendViaFd(raw_ctx: ?*anyopaque, peer: PeerAddr, payload: []const u8) !void {
            const tx: *TxCtx = @ptrCast(@alignCast(raw_ctx.?));
            var storage: linux.sockaddr.storage = undefined;
            const addr_len = encodeLinuxSockaddr(&storage, peer);

            var iov = [_]posix.iovec_const{.{
                .base = payload.ptr,
                .len = payload.len,
            }};

            const msg = linux.msghdr_const{
                .name = @ptrCast(&storage),
                .namelen = addr_len,
                .iov = &iov,
                .iovlen = 1,
                .control = null,
                .controllen = 0,
                .flags = 0,
            };

            while (true) {
                const rc = linux.sendmsg(tx.fd, &msg, linux.MSG.NOSIGNAL | linux.MSG.DONTWAIT);
                const err = linux.errno(rc);

                if (err == .SUCCESS) return;
                if (err == .INTR) continue;
                if (err == .AGAIN) return error.WouldBlock;

                return error.SendFailed;
            }
        }
        fn createSocket(addr: types.ListenAddr, port_override: u16) !struct { fd: linux.fd_t, port: u16 } {
            const af: u32 = switch (addr) {
                .v4 => linux.AF.INET,
                .v6 => linux.AF.INET6,
            };

            const rc = linux.socket(af, linux.SOCK.DGRAM | linux.SOCK.NONBLOCK | linux.SOCK.CLOEXEC, 0);

            if (linux.errno(rc) != .SUCCESS) return error.SocketFailed;

            const fd: linux.fd_t = @intCast(rc);
            errdefer _ = linux.close(fd);
            const one: i32 = 1;

            _ = linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.REUSEADDR, std.mem.asBytes(&one), @sizeOf(i32));
            _ = linux.setsockopt(fd, linux.SOL.SOCKET, linux.SO.REUSEPORT, std.mem.asBytes(&one), @sizeOf(i32));

            switch (addr) {
                .v4 => |v4| {
                    const port = if (port_override != 0) port_override else v4.port;

                    var sin = linux.sockaddr.in{
                        .family = linux.AF.INET,
                        .port = std.mem.nativeToBig(u16, port),
                        .addr = @bitCast(v4.addr),
                        .zero = .{ 0, 0, 0, 0, 0, 0, 0, 0 },
                    };

                    if (linux.errno(linux.bind(fd, @ptrCast(&sin), @sizeOf(linux.sockaddr.in))) != .SUCCESS) {
                        return error.BindFailed;
                    }

                    var out_sin: linux.sockaddr.in = undefined;
                    var out_len: linux.socklen_t = @sizeOf(linux.sockaddr.in);

                    if (linux.errno(linux.getsockname(fd, @ptrCast(&out_sin), &out_len)) != .SUCCESS) {
                        return error.BindFailed;
                    }

                    return .{ .fd = fd, .port = std.mem.bigToNative(u16, out_sin.port) };
                },
                .v6 => |v6| {
                    const port = if (port_override != 0) port_override else v6.port;

                    var sin6 = linux.sockaddr.in6{
                        .family = linux.AF.INET6,
                        .port = std.mem.nativeToBig(u16, port),
                        .flowinfo = 0,
                        .addr = v6.addr,
                        .scope_id = 0,
                    };

                    if (linux.errno(linux.bind(fd, @ptrCast(&sin6), @sizeOf(linux.sockaddr.in6))) != .SUCCESS) {
                        return error.BindFailed;
                    }

                    var out_sin6: linux.sockaddr.in6 = undefined;
                    var out_len: linux.socklen_t = @sizeOf(linux.sockaddr.in6);

                    if (linux.errno(linux.getsockname(fd, @ptrCast(&out_sin6), &out_len)) != .SUCCESS) {
                        return error.BindFailed;
                    }

                    return .{ .fd = fd, .port = std.mem.bigToNative(u16, out_sin6.port) };
                },
            }
        }
        const UringSlot = struct {
            buf: [MAX_DGRAM_BUF]u8 = undefined,
            addr: linux.sockaddr.storage = undefined,
            iov: [1]posix.iovec = undefined,
            msg: linux.msghdr = undefined,
            armed: bool = false,
        };
        fn armSlot(ring: *linux.IoUring, fd: linux.fd_t, slots: *[BATCH_SLOTS]UringSlot, idx: usize) void {
            const s = &slots[idx];
            s.iov[0] = .{ .base = &s.buf, .len = s.buf.len };

            s.msg = .{
                .name = @ptrCast(&s.addr),
                .namelen = @sizeOf(linux.sockaddr.storage),
                .iov = &s.iov,
                .iovlen = 1,
                .control = null,
                .controllen = 0,
                .flags = 0,
            };

            if (ring.recvmsg(idx, fd, &s.msg, 0)) |_| {
                s.armed = true;
            } else |_| {
                s.armed = false;
            }
        }

        fn runUringWorker(
            gpa: std.mem.Allocator,
            ctx: Handler.Context,
            fd: linux.fd_t,
            control: ?*types.ServerControl,
            barrier: *Barrier,
        ) void {
            defer _ = linux.close(fd);

            var ring = linux.IoUring.init(256, 0) catch {
                runEpollWorker(gpa, ctx, fd, control, barrier, false);

                return;
            };

            defer ring.deinit();

            const slots = gpa.create([BATCH_SLOTS]UringSlot) catch {
                barrier.failed.store(true, .release);

                _ = barrier.ready_count.fetchAdd(1, .acq_rel);

                return;
            };

            defer gpa.destroy(slots);

            for (0..BATCH_SLOTS) |i| {
                slots[i].armed = false;

                armSlot(&ring, fd, slots, i);
            }

            var state = Handler.init(ctx, gpa);

            defer Handler.deinit(ctx, gpa, &state);

            var scratch = pool.WorkerScratch.init(gpa);

            defer scratch.deinit();

            var tx_ctx = TxCtx{ .fd = fd };
            var tx = UdpTx{ .ctx = &tx_ctx, .sendFn = sendViaFd };
            var tick_ts = linux.kernel_timespec{ .sec = 0, .nsec = 10_000_000 };
            var timeout_armed = false;
            var cqes: [64]linux.io_uring_cqe = undefined;
            _ = barrier.ready_count.fetchAdd(1, .acq_rel);

            while (true) {
                if (control) |ctrl| {
                    if (ctrl.isStopped()) break;
                }

                for (0..BATCH_SLOTS) |i| {
                    if (!slots[i].armed) armSlot(&ring, fd, slots, i);
                }

                if (!timeout_armed) {
                    if (ring.timeout(TIMEOUT_UD, &tick_ts, 0, 0)) |_| {
                        timeout_armed = true;
                    } else |_| {}
                }

                _ = ring.submit_and_wait(1) catch |err| switch (err) {
                    error.SignalInterrupt => continue,
                    else => break,
                };

                const count = ring.copy_cqes(&cqes, 0) catch 0;
                const now = monotonicMs();

                for (cqes[0..count]) |cqe| {
                    if (cqe.user_data == TIMEOUT_UD) {
                        timeout_armed = false;

                        continue;
                    }

                    const idx: usize = @intCast(cqe.user_data);

                    if (idx < BATCH_SLOTS) {
                        slots[idx].armed = false;

                        if (cqe.res >= 0) {
                            if (decodeLinuxSockaddr(&slots[idx].addr)) |peer| {
                                Handler.onDatagram(
                                    ctx,
                                    gpa,
                                    &state,
                                    peer,
                                    slots[idx].buf[0..@intCast(cqe.res)],
                                    now,
                                    &tx,
                                    &scratch,
                                );

                                scratch.resetRequest();
                            }
                        }

                        armSlot(&ring, fd, slots, idx);
                    }
                }

                Handler.onTick(ctx, gpa, &state, now, &tx, &scratch);
                scratch.resetRequest();
            }
        }

        fn runEpollWorker(
            gpa: std.mem.Allocator,
            ctx: Handler.Context,
            fd: linux.fd_t,
            control: ?*types.ServerControl,
            barrier: *Barrier,
            close_fd: bool,
        ) void {
            defer if (close_fd) {
                _ = linux.close(fd);
            };

            const ep_rc = linux.epoll_create1(linux.EPOLL.CLOEXEC);

            if (linux.errno(ep_rc) != .SUCCESS) {
                barrier.failed.store(true, .release);

                _ = barrier.ready_count.fetchAdd(1, .acq_rel);

                return;
            }

            const epfd: linux.fd_t = @intCast(ep_rc);
            defer _ = linux.close(epfd);

            var ev = linux.epoll_event{
                .events = linux.EPOLL.IN,
                .data = .{ .fd = fd },
            };

            if (linux.errno(linux.epoll_ctl(epfd, linux.EPOLL.CTL_ADD, fd, &ev)) != .SUCCESS) {
                barrier.failed.store(true, .release);

                _ = barrier.ready_count.fetchAdd(1, .acq_rel);

                return;
            }

            var state = Handler.init(ctx, gpa);

            defer Handler.deinit(ctx, gpa, &state);

            var scratch = pool.WorkerScratch.init(gpa);

            defer scratch.deinit();

            var tx_ctx = TxCtx{ .fd = fd };
            var tx = UdpTx{ .ctx = &tx_ctx, .sendFn = sendViaFd };

            const slots = gpa.create([BATCH_SLOTS]UringSlot) catch {
                barrier.failed.store(true, .release);

                _ = barrier.ready_count.fetchAdd(1, .acq_rel);

                return;
            };

            defer gpa.destroy(slots);

            var mmsgs: [BATCH_SLOTS]linux.mmsghdr = undefined;
            var events: [8]linux.epoll_event = undefined;

            _ = barrier.ready_count.fetchAdd(1, .acq_rel);

            while (true) {
                if (control) |ctrl| {
                    if (ctrl.isStopped()) break;
                }

                const n_ev = linux.epoll_wait(epfd, &events, events.len, 10);

                if (linux.errno(n_ev) == .INTR) continue;

                const now = monotonicMs();

                if (n_ev > 0) {
                    while (true) {
                        for (0..BATCH_SLOTS) |i| {
                            slots[i].iov[0] = .{ .base = &slots[i].buf, .len = slots[i].buf.len };

                            mmsgs[i] = .{
                                .hdr = .{
                                    .name = @ptrCast(&slots[i].addr),
                                    .namelen = @sizeOf(linux.sockaddr.storage),
                                    .iov = &slots[i].iov,
                                    .iovlen = 1,
                                    .control = null,
                                    .controllen = 0,
                                    .flags = 0,
                                },
                                .len = 0,
                            };
                        }

                        const rc = linux.recvmmsg(fd, &mmsgs, BATCH_SLOTS, linux.MSG.DONTWAIT, null);
                        const err = linux.errno(rc);

                        if (err != .SUCCESS or rc == 0) break;

                        const count: usize = @intCast(rc);

                        for (0..count) |i| {
                            if (decodeLinuxSockaddr(&slots[i].addr)) |peer| {
                                Handler.onDatagram(
                                    ctx,
                                    gpa,
                                    &state,
                                    peer,
                                    slots[i].buf[0..mmsgs[i].len],
                                    now,
                                    &tx,
                                    &scratch,
                                );

                                scratch.resetRequest();
                            }
                        }

                        if (count < BATCH_SLOTS) break;
                    }
                }

                Handler.onTick(ctx, gpa, &state, now, &tx, &scratch);
                scratch.resetRequest();
            }
        }

        const WorkerArgs = struct {
            gpa: std.mem.Allocator,
            ctx: Handler.Context,
            fd: linux.fd_t,
            control: ?*types.ServerControl,
            barrier: *Barrier,
            use_uring: bool,
        };
        fn workerMain(args: WorkerArgs) void {
            if (args.use_uring) {
                runUringWorker(args.gpa, args.ctx, args.fd, args.control, args.barrier);
            } else {
                runEpollWorker(args.gpa, args.ctx, args.fd, args.control, args.barrier, true);
            }
        }

        fn probeUring() bool {
            var ring = linux.IoUring.init(64, 0) catch return false;

            ring.deinit();

            return true;
        }
        fn serve(
            gpa: std.mem.Allocator,
            listen_cfg: types.ListenConfig,
            addr: types.ListenAddr,
            ctx: Handler.Context,
        ) !void {
            const use_uring = switch (listen_cfg.backend_mode) {
                .auto => probeUring(),
                .primary => if (probeUring()) true else return error.IoUringUnavailable,
                .fallback => false,
            };

            const workers = listen_cfg.resolveWorkerCount();
            const sockets = try gpa.alloc(linux.fd_t, workers);

            defer gpa.free(sockets);

            var opened: usize = 0;

            errdefer {
                for (sockets[0..opened]) |fd| _ = linux.close(fd);
            }

            const first = try createSocket(addr, 0);

            sockets[0] = first.fd;
            opened = 1;

            for (1..workers) |i| {
                const s = try createSocket(addr, first.port);

                sockets[i] = s.fd;
                opened += 1;
            }

            const threads = try gpa.alloc(std.Thread, workers - 1);

            defer gpa.free(threads);

            var barrier = Barrier{};
            var spawned: usize = 0;

            for (1..workers) |i| {
                threads[i - 1] = std.Thread.spawn(.{}, workerMain, .{WorkerArgs{
                    .gpa = gpa,
                    .ctx = ctx,
                    .fd = sockets[i],
                    .control = listen_cfg.control,
                    .barrier = &barrier,
                    .use_uring = use_uring,
                }}) catch {
                    while (barrier.ready_count.load(.acquire) < spawned) std.atomic.spinLoopHint();
                    if (listen_cfg.control) |ctrl| ctrl.requestStop();
                    for (threads[0..spawned]) |th| th.join();

                    return error.ThreadSpawnFailed;
                };

                spawned += 1;
            }

            opened = 1;

            while (barrier.ready_count.load(.acquire) < spawned) std.atomic.spinLoopHint();
            if (listen_cfg.control) |ctrl| ctrl.setPort(first.port);

            if (listen_cfg.ready_cb) |cb| {
                cb(listen_cfg.ready_ctx, first.port, if (use_uring) "io_uring" else "epoll", workers);
            }

            opened = 0;

            workerMain(.{
                .gpa = gpa,
                .ctx = ctx,
                .fd = sockets[0],
                .control = listen_cfg.control,
                .barrier = &barrier,
                .use_uring = use_uring,
            });

            for (threads[0..spawned]) |th| th.join();
            if (barrier.failed.load(.acquire)) return error.WorkerInitFailed;
        }
    };
}

fn WindowsUdp(comptime Handler: type) type {
    return struct {
        const windows = std.os.windows;
        const HANDLE = windows.HANDLE;
        const DWORD = windows.DWORD;
        const BOOL = windows.BOOL;
        const SOCKET = usize;
        const INVALID_SOCKET: SOCKET = ~@as(usize, 0);

        const WSABUF = extern struct {
            len: u32,
            buf: [*]u8,
        };
        const OVERLAPPED = extern struct {
            Internal: usize = 0,
            InternalHigh: usize = 0,
            Offset: u32 = 0,
            OffsetHigh: u32 = 0,
            hEvent: ?HANDLE = null,
        };
        const OVERLAPPED_ENTRY = extern struct {
            lpCompletionKey: usize,
            lpOverlapped: usize,
            Internal: usize,
            dwNumberOfBytesTransferred: u32,
        };
        const SOCKADDR_IN = extern struct {
            sin_family: i16,
            sin_port: u16,
            sin_addr: u32,
            sin_zero: [8]u8 = @splat(0),
        };
        const SOCKADDR_IN6 = extern struct {
            sin6_family: i16,
            sin6_port: u16,
            sin6_flowinfo: u32 = 0,
            sin6_addr: [16]u8,
            sin6_scope_id: u32 = 0,
        };
        const SOCKADDR_INET = extern union {
            Ipv4: SOCKADDR_IN,
            Ipv6: SOCKADDR_IN6,
            si_family: u16,
        };

        const RIO_BUFFERID = *anyopaque;
        const RIO_CQ = *anyopaque;
        const RIO_RQ = *anyopaque;

        const RIO_BUF = extern struct {
            BufferId: RIO_BUFFERID,
            Offset: u32,
            Length: u32,
        };
        const RIORESULT = extern struct {
            Status: i32,
            BytesTransferred: u32,
            SocketContext: u64,
            RequestContext: u64,
        };
        const RIO_NOTIFICATION_COMPLETION = extern struct {
            Type: u32,
            u: extern union {
                Event: extern struct {
                    EventHandle: ?HANDLE,
                    NotifyReset: BOOL,
                },
                Iocp: extern struct {
                    IocpHandle: ?HANDLE,
                    CompletionKey: ?*anyopaque,
                    Overlapped: ?*OVERLAPPED,
                },
            },
        };

        const RIO_EXTENSION_FUNCTION_TABLE = extern struct {
            cbSize: u32,
            RIOReceive: ?*anyopaque,
            RIOReceiveEx: ?*const fn (RIO_RQ, ?*const RIO_BUF, u32, ?*const RIO_BUF, ?*const RIO_BUF, ?*const RIO_BUF, ?*const RIO_BUF, u32, usize) callconv(.winapi) BOOL,
            RIOSend: ?*anyopaque,
            RIOSendEx: ?*const fn (RIO_RQ, ?*const RIO_BUF, u32, ?*const RIO_BUF, ?*const RIO_BUF, ?*const RIO_BUF, ?*const RIO_BUF, u32, usize) callconv(.winapi) BOOL,
            RIOCloseCompletionQueue: ?*const fn (RIO_CQ) callconv(.winapi) void,
            RIOCreateCompletionQueue: ?*const fn (u32, ?*const RIO_NOTIFICATION_COMPLETION) callconv(.winapi) ?RIO_CQ,
            RIOCreateRequestQueue: ?*const fn (SOCKET, u32, u32, u32, u32, RIO_CQ, RIO_CQ, usize) callconv(.winapi) ?RIO_RQ,
            RIODequeueCompletion: ?*const fn (RIO_CQ, [*]RIORESULT, u32) callconv(.winapi) u32,
            RIODeregisterBuffer: ?*const fn (RIO_BUFFERID) callconv(.winapi) void,
            RIONotify: ?*const fn (RIO_CQ) callconv(.winapi) i32,
            RIORegisterBuffer: ?*const fn ([*]u8, u32) callconv(.winapi) ?RIO_BUFFERID,
            RIOResizeCompletionQueue: ?*anyopaque,
            RIOResizeRequestQueue: ?*anyopaque,
        };
        const WSAID_MULTIPLE_RIO: windows.GUID = .{
            .Data1 = 0x8509e081,
            .Data2 = 0x96dd,
            .Data3 = 0x4005,
            .Data4 = .{ 0xb1, 0x65, 0x9e, 0x2e, 0xe8, 0xc7, 0x9e, 0x3f },
        };

        extern "ws2_32" fn WSAStartup(u16, *anyopaque) callconv(.winapi) i32;
        extern "ws2_32" fn WSACleanup() callconv(.winapi) i32;
        extern "ws2_32" fn WSASocketW(i32, i32, i32, ?*anyopaque, u32, u32) callconv(.winapi) SOCKET;
        extern "ws2_32" fn closesocket(SOCKET) callconv(.winapi) i32;
        extern "ws2_32" fn bind(SOCKET, *const anyopaque, i32) callconv(.winapi) i32;
        extern "ws2_32" fn getsockname(SOCKET, *anyopaque, *i32) callconv(.winapi) i32;
        extern "ws2_32" fn ioctlsocket(SOCKET, i32, *u32) callconv(.winapi) i32;
        extern "ws2_32" fn WSAIoctl(SOCKET, u32, ?*const anyopaque, u32, ?*anyopaque, u32, *u32, ?*anyopaque, ?*anyopaque) callconv(.winapi) i32;
        extern "ws2_32" fn recvfrom(SOCKET, [*]u8, i32, i32, *anyopaque, *i32) callconv(.winapi) i32;
        extern "ws2_32" fn sendto(SOCKET, [*]const u8, i32, i32, *const anyopaque, i32) callconv(.winapi) i32;
        extern "ws2_32" fn WSAGetLastError() callconv(.winapi) i32;
        extern "kernel32" fn CreateIoCompletionPort(HANDLE, ?HANDLE, usize, DWORD) callconv(.winapi) ?HANDLE;
        extern "kernel32" fn GetQueuedCompletionStatusEx(HANDLE, [*]OVERLAPPED_ENTRY, u32, *u32, DWORD, BOOL) callconv(.winapi) BOOL;
        extern "kernel32" fn Sleep(DWORD) callconv(.winapi) void;

        const FallbackTxCtx = struct {
            sock: SOCKET,
        };
        fn sendFallback(raw_ctx: ?*anyopaque, peer: PeerAddr, payload: []const u8) !void {
            const tx: *FallbackTxCtx = @ptrCast(@alignCast(raw_ctx.?));
            var sa: SOCKADDR_INET = undefined;
            const len = encodeWinSockaddr(&sa, peer);
            const rc = sendto(tx.sock, payload.ptr, @intCast(payload.len), 0, &sa, len);

            if (rc < 0) return error.SendFailed;
        }

        const RioTxCtx = struct {
            rio: RIO_EXTENSION_FUNCTION_TABLE,
            rq: RIO_RQ,
            tx_data_id: RIO_BUFFERID,
            tx_addr_id: RIO_BUFFERID,
            tx_data: []u8,
            tx_addrs: []SOCKADDR_INET,
            next_slot: usize = 0,
        };

        const TX_SLOTS: usize = BATCH_SLOTS * 4;

        fn sendViaRio(raw_ctx: ?*anyopaque, peer: PeerAddr, payload: []const u8) !void {
            const tx: *RioTxCtx = @ptrCast(@alignCast(raw_ctx.?));

            if (payload.len > MAX_DGRAM_BUF) return error.PacketTooLarge;

            const idx = tx.next_slot % TX_SLOTS;
            tx.next_slot +%= 1;
            const data_off = idx * MAX_DGRAM_BUF;

            @memcpy(tx.tx_data[data_off..][0..payload.len], payload);

            _ = encodeWinSockaddr(&tx.tx_addrs[idx], peer);

            const data_buf = RIO_BUF{
                .BufferId = tx.tx_data_id,
                .Offset = @intCast(data_off),
                .Length = @intCast(payload.len),
            };

            const addr_buf = RIO_BUF{
                .BufferId = tx.tx_addr_id,
                .Offset = @intCast(idx * @sizeOf(SOCKADDR_INET)),
                .Length = @sizeOf(SOCKADDR_INET),
            };

            if (tx.rio.RIOSendEx.?(tx.rq, &data_buf, 1, null, &addr_buf, null, null, 0, BATCH_SLOTS + idx) == .FALSE) {
                return error.SendFailed;
            }
        }
        fn createWinSocket(addr: types.ListenAddr, flags: u32) !struct { sock: SOCKET, port: u16 } {
            const af: i32 = switch (addr) {
                .v4 => 2,
                .v6 => 23,
            };

            const sock = WSASocketW(af, 2, 17, null, 0, flags);

            if (sock == INVALID_SOCKET) return error.SocketFailed;

            errdefer _ = closesocket(sock);

            switch (addr) {
                .v4 => |v4| {
                    var sin = SOCKADDR_IN{
                        .sin_family = 2,
                        .sin_port = std.mem.nativeToBig(u16, v4.port),
                        .sin_addr = @bitCast(v4.addr),
                    };

                    if (bind(sock, &sin, @sizeOf(SOCKADDR_IN)) != 0) return error.BindFailed;

                    var out_len: i32 = @sizeOf(SOCKADDR_IN);

                    if (getsockname(sock, &sin, &out_len) != 0) return error.BindFailed;

                    return .{ .sock = sock, .port = std.mem.bigToNative(u16, sin.sin_port) };
                },
                .v6 => |v6| {
                    var sin6 = SOCKADDR_IN6{
                        .sin6_family = 23,
                        .sin6_port = std.mem.nativeToBig(u16, v6.port),
                        .sin6_addr = v6.addr,
                        .sin6_scope_id = 0,
                    };

                    if (bind(sock, &sin6, @sizeOf(SOCKADDR_IN6)) != 0) return error.BindFailed;

                    var out_len: i32 = @sizeOf(SOCKADDR_IN6);

                    if (getsockname(sock, &sin6, &out_len) != 0) return error.BindFailed;

                    return .{ .sock = sock, .port = std.mem.bigToNative(u16, sin6.sin6_port) };
                },
            }
        }
        fn loadRio(sock: SOCKET) ?RIO_EXTENSION_FUNCTION_TABLE {
            var table: RIO_EXTENSION_FUNCTION_TABLE = std.mem.zeroes(RIO_EXTENSION_FUNCTION_TABLE);
            var returned: u32 = 0;

            if (WSAIoctl(
                sock,
                0xC8000024,
                &WSAID_MULTIPLE_RIO,
                @sizeOf(windows.GUID),
                &table,
                @sizeOf(RIO_EXTENSION_FUNCTION_TABLE),
                &returned,
                null,
                null,
            ) != 0) return null;

            if (table.RIOCreateCompletionQueue == null or
                table.RIOCreateRequestQueue == null or
                table.RIORegisterBuffer == null or
                table.RIODeregisterBuffer == null or
                table.RIOCloseCompletionQueue == null or
                table.RIODequeueCompletion == null or
                table.RIONotify == null or
                table.RIOReceiveEx == null or
                table.RIOSendEx == null) return null;

            return table;
        }
        fn serve(
            gpa: std.mem.Allocator,
            listen_cfg: types.ListenConfig,
            addr: types.ListenAddr,
            ctx: Handler.Context,
        ) !void {
            var wsa_data: [512]u8 align(8) = undefined;

            if (WSAStartup(0x0202, &wsa_data) != 0) return error.WsaStartupFailed;

            defer _ = WSACleanup();

            if (listen_cfg.backend_mode != .fallback) {
                if (createWinSocket(addr, 0x101)) |s| {
                    if (loadRio(s.sock)) |rio| {
                        return serveRio(gpa, listen_cfg, s.sock, s.port, rio, ctx);
                    }

                    _ = closesocket(s.sock);
                } else |_| {}

                if (listen_cfg.backend_mode == .primary) return error.RioUnavailable;
            }

            const s = try createWinSocket(addr, 0x01);
            defer _ = closesocket(s.sock);
            var nonblock: u32 = 1;
            _ = ioctlsocket(s.sock, @bitCast(@as(u32, 0x8004667E)), &nonblock);

            var state = Handler.init(ctx, gpa);

            defer Handler.deinit(ctx, gpa, &state);

            var scratch = pool.WorkerScratch.init(gpa);

            defer scratch.deinit();

            var tx_ctx = FallbackTxCtx{ .sock = s.sock };
            var tx = UdpTx{ .ctx = &tx_ctx, .sendFn = sendFallback };

            if (listen_cfg.control) |ctrl| ctrl.setPort(s.port);
            if (listen_cfg.ready_cb) |cb| cb(listen_cfg.ready_ctx, s.port, "iocp", 1);

            var buf: [MAX_DGRAM_BUF]u8 = undefined;

            while (true) {
                if (listen_cfg.control) |ctrl| {
                    if (ctrl.isStopped()) break;
                }

                const now = monotonicMs();
                var drained: usize = 0;

                while (drained < 64) : (drained += 1) {
                    var sa: SOCKADDR_INET = undefined;
                    var salen: i32 = @sizeOf(SOCKADDR_INET);
                    const n = recvfrom(s.sock, &buf, buf.len, 0, &sa, &salen);

                    if (n >= 0) {
                        if (decodeWinSockaddr(&sa)) |peer| {
                            Handler.onDatagram(ctx, gpa, &state, peer, buf[0..@intCast(n)], now, &tx, &scratch);
                            scratch.resetRequest();
                        }

                        continue;
                    }

                    if (WSAGetLastError() == 10035) break;

                    break;
                }

                Handler.onTick(ctx, gpa, &state, now, &tx, &scratch);
                scratch.resetRequest();

                if (drained == 0) Sleep(10);
            }
        }
        fn serveRio(
            gpa: std.mem.Allocator,
            listen_cfg: types.ListenConfig,
            sock: SOCKET,
            port: u16,
            rio: RIO_EXTENSION_FUNCTION_TABLE,
            ctx: Handler.Context,
        ) !void {
            var sock_closed = false;

            defer if (!sock_closed) {
                _ = closesocket(sock);
            };

            const iocp = CreateIoCompletionPort(windows.INVALID_HANDLE_VALUE, null, 0, 1) orelse return error.IocpCreateFailed;

            defer windows.CloseHandle(iocp);

            var ov = OVERLAPPED{};

            var notif = RIO_NOTIFICATION_COMPLETION{
                .Type = 2,
                .u = .{ .Iocp = .{ .IocpHandle = iocp, .CompletionKey = null, .Overlapped = &ov } },
            };

            const cq = rio.RIOCreateCompletionQueue.?(BATCH_SLOTS + TX_SLOTS, &notif) orelse return error.RioFailed;
            var cq_closed = false;

            defer if (!cq_closed) rio.RIOCloseCompletionQueue.?(cq);

            const rq = rio.RIOCreateRequestQueue.?(sock, BATCH_SLOTS, 1, TX_SLOTS, 1, cq, cq, 0) orelse return error.RioFailed;
            const rx_data = try gpa.alloc(u8, BATCH_SLOTS * MAX_DGRAM_BUF);

            defer gpa.free(rx_data);

            const tx_data = try gpa.alloc(u8, TX_SLOTS * MAX_DGRAM_BUF);

            defer gpa.free(tx_data);

            const rx_addrs = try gpa.alloc(SOCKADDR_INET, BATCH_SLOTS);

            defer gpa.free(rx_addrs);

            const tx_addrs = try gpa.alloc(SOCKADDR_INET, TX_SLOTS);

            defer gpa.free(tx_addrs);

            const rx_data_id = rio.RIORegisterBuffer.?(rx_data.ptr, @intCast(rx_data.len)) orelse return error.RioFailed;

            defer rio.RIODeregisterBuffer.?(rx_data_id);

            const tx_data_id = rio.RIORegisterBuffer.?(tx_data.ptr, @intCast(tx_data.len)) orelse return error.RioFailed;

            defer rio.RIODeregisterBuffer.?(tx_data_id);

            const rx_addr_id = rio.RIORegisterBuffer.?(@ptrCast(rx_addrs.ptr), @intCast(rx_addrs.len * @sizeOf(SOCKADDR_INET))) orelse return error.RioFailed;

            defer rio.RIODeregisterBuffer.?(rx_addr_id);

            const tx_addr_id = rio.RIORegisterBuffer.?(@ptrCast(tx_addrs.ptr), @intCast(tx_addrs.len * @sizeOf(SOCKADDR_INET))) orelse return error.RioFailed;

            defer rio.RIODeregisterBuffer.?(tx_addr_id);

            defer {
                _ = closesocket(sock);
                sock_closed = true;

                rio.RIOCloseCompletionQueue.?(cq);

                cq_closed = true;
            }

            for (0..BATCH_SLOTS) |i| {
                const db = RIO_BUF{ .BufferId = rx_data_id, .Offset = @intCast(i * MAX_DGRAM_BUF), .Length = MAX_DGRAM_BUF };
                const ab = RIO_BUF{ .BufferId = rx_addr_id, .Offset = @intCast(i * @sizeOf(SOCKADDR_INET)), .Length = @sizeOf(SOCKADDR_INET) };
                _ = rio.RIOReceiveEx.?(rq, &db, 1, null, &ab, null, null, 0, i);
            }

            var state = Handler.init(ctx, gpa);

            defer Handler.deinit(ctx, gpa, &state);

            var scratch = pool.WorkerScratch.init(gpa);

            defer scratch.deinit();

            var tx_ctx = RioTxCtx{
                .rio = rio,
                .rq = rq,
                .tx_data_id = tx_data_id,
                .tx_addr_id = tx_addr_id,
                .tx_data = tx_data,
                .tx_addrs = tx_addrs,
            };

            var tx = UdpTx{ .ctx = &tx_ctx, .sendFn = sendViaRio };

            if (listen_cfg.control) |ctrl| ctrl.setPort(port);
            if (listen_cfg.ready_cb) |cb| cb(listen_cfg.ready_ctx, port, "rio", 1);

            _ = rio.RIONotify.?(cq);

            var entries: [8]OVERLAPPED_ENTRY = undefined;
            var results: [BATCH_SLOTS * 8]RIORESULT = undefined;

            while (true) {
                if (listen_cfg.control) |ctrl| {
                    if (ctrl.isStopped()) break;
                }

                var popped: u32 = 0;
                _ = GetQueuedCompletionStatusEx(iocp, &entries, entries.len, &popped, 10, .FALSE);

                const now = monotonicMs();

                if (popped > 0) {
                    while (true) {
                        const got = rio.RIODequeueCompletion.?(cq, &results, results.len);

                        if (got == 0 or got == 0xFFFFFFFF) break;

                        for (results[0..got]) |res| {
                            if (res.RequestContext < BATCH_SLOTS) {
                                const idx: usize = @intCast(res.RequestContext);

                                if (res.Status == 0 and res.BytesTransferred <= MAX_DGRAM_BUF) {
                                    if (decodeWinSockaddr(&rx_addrs[idx])) |peer| {
                                        Handler.onDatagram(
                                            ctx,
                                            gpa,
                                            &state,
                                            peer,
                                            rx_data[idx * MAX_DGRAM_BUF ..][0..res.BytesTransferred],
                                            now,
                                            &tx,
                                            &scratch,
                                        );

                                        scratch.resetRequest();
                                    }
                                }

                                const db = RIO_BUF{ .BufferId = rx_data_id, .Offset = @intCast(idx * MAX_DGRAM_BUF), .Length = MAX_DGRAM_BUF };
                                const ab = RIO_BUF{ .BufferId = rx_addr_id, .Offset = @intCast(idx * @sizeOf(SOCKADDR_INET)), .Length = @sizeOf(SOCKADDR_INET) };
                                _ = rio.RIOReceiveEx.?(rq, &db, 1, null, &ab, null, null, 0, idx);
                            }
                        }
                    }

                    _ = rio.RIONotify.?(cq);
                }

                Handler.onTick(ctx, gpa, &state, now, &tx, &scratch);
                scratch.resetRequest();
            }
        }

        fn encodeWinSockaddr(out: *SOCKADDR_INET, peer: PeerAddr) i32 {
            switch (peer) {
                .v4 => |v4| {
                    out.Ipv4 = .{
                        .sin_family = 2,
                        .sin_port = std.mem.nativeToBig(u16, v4.port),
                        .sin_addr = @bitCast(v4.addr),
                    };

                    return @sizeOf(SOCKADDR_IN);
                },
                .v6 => |v6| {
                    out.Ipv6 = .{
                        .sin6_family = 23,
                        .sin6_port = std.mem.nativeToBig(u16, v6.port),
                        .sin6_addr = v6.addr,
                        .sin6_scope_id = v6.scope_id,
                    };

                    return @sizeOf(SOCKADDR_IN6);
                },
            }
        }
        fn decodeWinSockaddr(sa: *const SOCKADDR_INET) ?PeerAddr {
            return switch (sa.si_family) {
                2 => .{ .v4 = .{ .addr = @bitCast(sa.Ipv4.sin_addr), .port = std.mem.bigToNative(u16, sa.Ipv4.sin_port) } },
                23 => .{ .v6 = .{ .addr = sa.Ipv6.sin6_addr, .port = std.mem.bigToNative(u16, sa.Ipv6.sin6_port), .scope_id = sa.Ipv6.sin6_scope_id } },
                else => null,
            };
        }
    };
}

fn encodePosixSockaddr(out: *std.posix.sockaddr.storage, peer: PeerAddr) std.posix.socklen_t {
    switch (peer) {
        .v4 => |v4| {
            const p: *std.posix.sockaddr.in = @ptrCast(@alignCast(out));

            p.* = .{
                .family = std.c.AF.INET,
                .port = std.mem.nativeToBig(u16, v4.port),
                .addr = @bitCast(v4.addr),
                .zero = .{ 0, 0, 0, 0, 0, 0, 0, 0 },
            };

            return @sizeOf(std.posix.sockaddr.in);
        },
        .v6 => |v6| {
            const p: *std.posix.sockaddr.in6 = @ptrCast(@alignCast(out));

            p.* = .{
                .family = std.c.AF.INET6,
                .port = std.mem.nativeToBig(u16, v6.port),
                .flowinfo = 0,
                .addr = v6.addr,
                .scope_id = v6.scope_id,
            };

            return @sizeOf(std.posix.sockaddr.in6);
        },
    }
}

fn decodePosixSockaddr(sa: *const std.posix.sockaddr.storage) ?PeerAddr {
    return switch (sa.family) {
        std.c.AF.INET => blk: {
            const p: *const std.posix.sockaddr.in = @ptrCast(@alignCast(sa));

            break :blk .{ .v4 = .{ .addr = @bitCast(p.addr), .port = std.mem.bigToNative(u16, p.port) } };
        },
        std.c.AF.INET6 => blk: {
            const p: *const std.posix.sockaddr.in6 = @ptrCast(@alignCast(sa));

            break :blk .{ .v6 = .{ .addr = p.addr, .port = std.mem.bigToNative(u16, p.port), .scope_id = p.scope_id } };
        },
        else => null,
    };
}

fn encodeLinuxSockaddr(out: *std.os.linux.sockaddr.storage, peer: PeerAddr) std.os.linux.socklen_t {
    switch (peer) {
        .v4 => |v4| {
            const p: *std.os.linux.sockaddr.in = @ptrCast(@alignCast(out));

            p.* = .{
                .family = std.os.linux.AF.INET,
                .port = std.mem.nativeToBig(u16, v4.port),
                .addr = @bitCast(v4.addr),
                .zero = .{ 0, 0, 0, 0, 0, 0, 0, 0 },
            };

            return @sizeOf(std.os.linux.sockaddr.in);
        },
        .v6 => |v6| {
            const p: *std.os.linux.sockaddr.in6 = @ptrCast(@alignCast(out));

            p.* = .{
                .family = std.os.linux.AF.INET6,
                .port = std.mem.nativeToBig(u16, v6.port),
                .flowinfo = 0,
                .addr = v6.addr,
                .scope_id = v6.scope_id,
            };

            return @sizeOf(std.os.linux.sockaddr.in6);
        },
    }
}

fn decodeLinuxSockaddr(sa: *const std.os.linux.sockaddr.storage) ?PeerAddr {
    return switch (sa.family) {
        std.os.linux.AF.INET => blk: {
            const p: *const std.os.linux.sockaddr.in = @ptrCast(@alignCast(sa));

            break :blk .{ .v4 = .{ .addr = @bitCast(p.addr), .port = std.mem.bigToNative(u16, p.port) } };
        },
        std.os.linux.AF.INET6 => blk: {
            const p: *const std.os.linux.sockaddr.in6 = @ptrCast(@alignCast(sa));

            break :blk .{ .v6 = .{ .addr = p.addr, .port = std.mem.bigToNative(u16, p.port), .scope_id = p.scope_id } };
        },
        else => null,
    };
}
