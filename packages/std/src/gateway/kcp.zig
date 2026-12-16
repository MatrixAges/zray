const std = @import("std");
const types = @import("types.zig");
const pool = @import("pool.zig");
const http1 = @import("http1.zig");
const udp_reactor = @import("udp_reactor.zig");
const udp = @import("udp.zig");
pub const HEADER_LEN: usize = 24;
pub const CMD_PUSH: u8 = 81;
pub const CMD_ACK: u8 = 82;
pub const CMD_WASK: u8 = 83;
pub const CMD_WINS: u8 = 84;
pub const DEFAULT_MTU: usize = 1400;
pub const DEFAULT_MSS: usize = DEFAULT_MTU - HEADER_LEN;

pub const KcpHeader = struct {
    conv: u32,
    cmd: u8,
    frg: u8,
    wnd: u16,
    ts: u32,
    sn: u32,
    una: u32,
    len: u32,
};

pub fn parseHeader(buf: []const u8) !KcpHeader {
    if (buf.len < HEADER_LEN) return error.TruncatedKcpHeader;

    return .{
        .conv = std.mem.readInt(u32, buf[0..4], .little),
        .cmd = buf[4],
        .frg = buf[5],
        .wnd = std.mem.readInt(u16, buf[6..8], .little),
        .ts = std.mem.readInt(u32, buf[8..12], .little),
        .sn = std.mem.readInt(u32, buf[12..16], .little),
        .una = std.mem.readInt(u32, buf[16..20], .little),
        .len = std.mem.readInt(u32, buf[20..24], .little),
    };
}

pub fn writeHeader(out: *[HEADER_LEN]u8, hdr: KcpHeader) void {
    std.mem.writeInt(u32, out[0..4], hdr.conv, .little);

    out[4] = hdr.cmd;
    out[5] = hdr.frg;

    std.mem.writeInt(u16, out[6..8], hdr.wnd, .little);
    std.mem.writeInt(u32, out[8..12], hdr.ts, .little);
    std.mem.writeInt(u32, out[12..16], hdr.sn, .little);
    std.mem.writeInt(u32, out[16..20], hdr.una, .little);
    std.mem.writeInt(u32, out[20..24], hdr.len, .little);
}

pub const KcpMessage = struct {
    conv: u32,
    peer: udp_reactor.PeerAddr,
    payload: []const u8,
};

pub const KcpResponse = struct {
    gpa: std.mem.Allocator,
    session: *KcpSession,
    pub fn send(self: *KcpResponse, payload: []const u8) !void {
        return self.session.sendMsg(self.gpa, payload);
    }
};

pub const KcpDispatchFn = *const fn (
    user_ctx: ?*anyopaque,
    allocator: std.mem.Allocator,
    msg: *const KcpMessage,
    res: *KcpResponse,
) anyerror!void;

pub const KcpConfig = struct {
    mtu: usize = DEFAULT_MTU,
    snd_wnd: u32 = 128,
    rcv_wnd: u32 = 128,
    fast_resend: u32 = 2,
    rto_min_ms: u32 = 30,
    interval_ms: u32 = 10,
    idle_timeout_ms: u64 = 30_000,
    max_message_bytes: usize = 256 * 1024,
    dispatch: ?KcpDispatchFn = null,
    http_dispatch: ?http1.DispatchFn = null,
    user_ctx: ?*anyopaque = null,
};

const Segment = struct {
    conv: u32,
    cmd: u8,
    frg: u8,
    wnd: u16,
    ts: u32,
    sn: u32,
    una: u32,
    resendts: u64,
    rto: u32,
    fastack: u32,
    xmit: u32,
    data: []u8,
    fn deinit(self: *Segment, gpa: std.mem.Allocator) void {
        if (self.data.len > 0) gpa.free(self.data);
    }
};

const AckPair = struct {
    sn: u32,
    ts: u32,
};

pub const KcpSession = struct {
    conv: u32,
    mtu: usize,
    mss: usize,
    snd_una: u32 = 0,
    snd_nxt: u32 = 0,
    rcv_nxt: u32 = 0,
    rx_rttval: u32 = 0,
    rx_srtt: u32 = 0,
    rx_rto: u32 = 100,
    rx_minrto: u32,
    snd_wnd: u32,
    rcv_wnd: u32,
    rmt_wnd: u32 = 128,
    fast_resend: u32,
    next_flush_ms: u64 = 0,
    last_active_ms: u64,
    snd_queue: std.ArrayList(Segment) = .empty,
    snd_buf: std.ArrayList(Segment) = .empty,
    rcv_queue: std.ArrayList(Segment) = .empty,
    rcv_buf: std.ArrayList(Segment) = .empty,
    acklist: std.ArrayList(AckPair) = .empty,
    fn init(cfg: KcpConfig, conv: u32, now_ms: u64) KcpSession {
        const clamped_mtu = @max(cfg.mtu, HEADER_LEN + 64);

        return .{
            .conv = conv,
            .mtu = clamped_mtu,
            .mss = clamped_mtu - HEADER_LEN,
            .rx_rto = @max(cfg.rto_min_ms, 50),
            .rx_minrto = cfg.rto_min_ms,
            .snd_wnd = cfg.snd_wnd,
            .rcv_wnd = cfg.rcv_wnd,
            .fast_resend = cfg.fast_resend,
            .last_active_ms = now_ms,
        };
    }
    fn deinit(self: *KcpSession, gpa: std.mem.Allocator) void {
        for (self.snd_queue.items) |*s| s.deinit(gpa);
        for (self.snd_buf.items) |*s| s.deinit(gpa);
        for (self.rcv_queue.items) |*s| s.deinit(gpa);
        for (self.rcv_buf.items) |*s| s.deinit(gpa);

        self.snd_queue.deinit(gpa);
        self.snd_buf.deinit(gpa);
        self.rcv_queue.deinit(gpa);
        self.rcv_buf.deinit(gpa);
        self.acklist.deinit(gpa);

        self.* = undefined;
    }

    fn snBefore(a: u32, b: u32) bool {
        return @as(i32, @bitCast(a -% b)) < 0;
    }
    pub fn sendMsg(self: *KcpSession, gpa: std.mem.Allocator, payload: []const u8) !void {
        const count: usize = if (payload.len <= self.mss) 1 else (payload.len + self.mss - 1) / self.mss;

        if (count > 255) return error.KcpMessageTooLarge;

        var offset: usize = 0;
        var empty_data: [0]u8 = .{};

        for (0..count) |i| {
            const chunk_len = @min(payload.len - offset, self.mss);
            const dup: []u8 = if (chunk_len > 0) try gpa.dupe(u8, payload[offset .. offset + chunk_len]) else &empty_data;

            errdefer if (dup.len > 0) gpa.free(dup);

            try self.snd_queue.append(gpa, .{
                .conv = self.conv,
                .cmd = CMD_PUSH,
                .frg = @intCast(count - 1 - i),
                .wnd = 0,
                .ts = 0,
                .sn = 0,
                .una = 0,
                .resendts = 0,
                .rto = self.rx_rto,
                .fastack = 0,
                .xmit = 0,
                .data = dup,
            });

            offset += chunk_len;
        }
    }
    fn parseUna(self: *KcpSession, gpa: std.mem.Allocator, una: u32) void {
        while (self.snd_buf.items.len > 0) {
            if (!snBefore(self.snd_buf.items[0].sn, una)) break;

            var removed = self.snd_buf.orderedRemove(0);

            removed.deinit(gpa);
        }
    }
    fn shrinkBuf(self: *KcpSession) void {
        self.snd_una = if (self.snd_buf.items.len > 0) self.snd_buf.items[0].sn else self.snd_nxt;
    }

    fn updateAck(self: *KcpSession, rtt: u32) void {
        if (self.rx_srtt == 0) {
            self.rx_srtt = rtt;
            self.rx_rttval = @max(rtt / 2, 1);
        } else {
            const delta = if (rtt > self.rx_srtt) rtt - self.rx_srtt else self.rx_srtt - rtt;

            self.rx_rttval = (3 * self.rx_rttval + delta) / 4;
            self.rx_srtt = (7 * self.rx_srtt + rtt) / 8;

            if (self.rx_srtt < 1) self.rx_srtt = 1;
        }

        const rto = self.rx_srtt + @max(10, 4 * self.rx_rttval);

        self.rx_rto = std.math.clamp(rto, self.rx_minrto, 60_000);
    }
    fn parseAck(self: *KcpSession, gpa: std.mem.Allocator, sn: u32) void {
        if (snBefore(sn, self.snd_una) or !snBefore(sn, self.snd_nxt)) return;

        for (self.snd_buf.items, 0..) |seg, idx| {
            if (seg.sn == sn) {
                var removed = self.snd_buf.orderedRemove(idx);

                removed.deinit(gpa);

                break;
            }

            if (snBefore(sn, seg.sn)) break;
        }
    }
    fn parseFastAck(self: *KcpSession, sn: u32) void {
        if (snBefore(sn, self.snd_una) or !snBefore(sn, self.snd_nxt)) return;

        for (self.snd_buf.items) |*seg| {
            if (snBefore(seg.sn, sn)) {
                seg.fastack +|= 1;
            } else {
                break;
            }
        }
    }
    fn moveRcvBufToQueue(self: *KcpSession, gpa: std.mem.Allocator) !void {
        while (self.rcv_buf.items.len > 0) {
            const seg = self.rcv_buf.items[0];

            if (seg.sn != self.rcv_nxt or self.rcv_queue.items.len >= self.rcv_wnd) break;

            const moved = self.rcv_buf.orderedRemove(0);

            self.rcv_nxt +%= 1;

            try self.rcv_queue.append(gpa, moved);
        }
    }
    fn parseData(self: *KcpSession, gpa: std.mem.Allocator, hdr: KcpHeader, data: []const u8) !void {
        if (!snBefore(hdr.sn, self.rcv_nxt +% self.rcv_wnd) or snBefore(hdr.sn, self.rcv_nxt)) {
            return;
        }

        var insert_idx: usize = self.rcv_buf.items.len;

        for (self.rcv_buf.items, 0..) |seg, idx| {
            if (seg.sn == hdr.sn) return;

            if (snBefore(hdr.sn, seg.sn)) {
                insert_idx = idx;

                break;
            }
        }

        var empty_data: [0]u8 = .{};
        const dup: []u8 = if (data.len > 0) try gpa.dupe(u8, data) else &empty_data;

        errdefer if (dup.len > 0) gpa.free(dup);

        try self.rcv_buf.insert(gpa, insert_idx, .{
            .conv = hdr.conv,
            .cmd = hdr.cmd,
            .frg = hdr.frg,
            .wnd = hdr.wnd,
            .ts = hdr.ts,
            .sn = hdr.sn,
            .una = hdr.una,
            .resendts = 0,
            .rto = 0,
            .fastack = 0,
            .xmit = 0,
            .data = dup,
        });

        try self.moveRcvBufToQueue(gpa);
    }

    fn inputPacket(
        self: *KcpSession,
        gpa: std.mem.Allocator,
        pkt: []const u8,
        now_ms: u64,
        tx: *udp_reactor.UdpTx,
        peer: udp_reactor.PeerAddr,
    ) !void {
        self.last_active_ms = now_ms;

        var pos: usize = 0;
        var has_max_ack = false;
        var max_ack: u32 = 0;
        var send_wins = false;

        while (pos + HEADER_LEN <= pkt.len) {
            const hdr = try parseHeader(pkt[pos..]);
            pos += HEADER_LEN;

            if (hdr.conv != self.conv or pos + hdr.len > pkt.len) return error.InvalidKcpPacket;

            const seg_data = pkt[pos .. pos + hdr.len];

            pos += hdr.len;
            self.rmt_wnd = hdr.wnd;

            self.parseUna(gpa, hdr.una);
            self.shrinkBuf();

            switch (hdr.cmd) {
                CMD_ACK => {
                    const now32: u32 = @truncate(now_ms);

                    if (!snBefore(now32, hdr.ts)) {
                        self.updateAck(now32 -% hdr.ts);
                    }

                    self.parseAck(gpa, hdr.sn);
                    self.shrinkBuf();

                    if (!has_max_ack or snBefore(max_ack, hdr.sn)) {
                        max_ack = hdr.sn;
                        has_max_ack = true;
                    }
                },
                CMD_PUSH => {
                    if (snBefore(hdr.sn, self.rcv_nxt +% self.rcv_wnd)) {
                        try self.acklist.append(gpa, .{ .sn = hdr.sn, .ts = hdr.ts });

                        if (!snBefore(hdr.sn, self.rcv_nxt)) {
                            try self.parseData(gpa, hdr, seg_data);
                        }
                    }
                },
                CMD_WASK => {
                    send_wins = true;
                },
                CMD_WINS => {},
                else => return error.InvalidKcpCommand,
            }
        }

        if (has_max_ack) self.parseFastAck(max_ack);

        if (send_wins) {
            var wins_buf: [HEADER_LEN]u8 = undefined;
            const unused_wnd: u16 = @intCast(self.rcv_wnd -| self.rcv_queue.items.len);

            writeHeader(&wins_buf, .{
                .conv = self.conv,
                .cmd = CMD_WINS,
                .frg = 0,
                .wnd = unused_wnd,
                .ts = 0,
                .sn = 0,
                .una = self.rcv_nxt,
                .len = 0,
            });

            tx.send(peer, &wins_buf) catch {};
        }
    }
    fn recvNextMessage(self: *KcpSession, gpa: std.mem.Allocator, scratch: std.mem.Allocator, max_bytes: usize) !?[]const u8 {
        if (self.rcv_queue.items.len == 0) return null;

        var seg_count: usize = 0;
        var total_len: usize = 0;
        var found_end = false;

        for (self.rcv_queue.items) |seg| {
            seg_count += 1;
            total_len += seg.data.len;

            if (seg.frg == 0) {
                found_end = true;

                break;
            }
        }

        if (!found_end) return null;
        if (total_len > max_bytes) return error.KcpMessageTooLarge;

        const out = try scratch.alloc(u8, total_len);
        var pos: usize = 0;

        for (0..seg_count) |_| {
            var seg = self.rcv_queue.orderedRemove(0);

            defer seg.deinit(gpa);

            if (seg.data.len > 0) {
                @memcpy(out[pos..][0..seg.data.len], seg.data);

                pos += seg.data.len;
            }
        }

        try self.moveRcvBufToQueue(gpa);

        return out;
    }
    fn flush(
        self: *KcpSession,
        gpa: std.mem.Allocator,
        now_ms: u64,
        tx: *udp_reactor.UdpTx,
        peer: udp_reactor.PeerAddr,
        scratch: std.mem.Allocator,
    ) void {
        const unused_wnd: u16 = @intCast(self.rcv_wnd -| self.rcv_queue.items.len);
        const now32: u32 = @truncate(now_ms);
        const pkt_buf = scratch.alloc(u8, self.mtu) catch return;
        var pos: usize = 0;

        for (self.acklist.items) |ack| {
            if (pos + HEADER_LEN > self.mtu) {
                tx.send(peer, pkt_buf[0..pos]) catch {};

                pos = 0;
            }

            var hdr_buf: [HEADER_LEN]u8 = undefined;

            writeHeader(&hdr_buf, .{
                .conv = self.conv,
                .cmd = CMD_ACK,
                .frg = 0,
                .wnd = unused_wnd,
                .ts = ack.ts,
                .sn = ack.sn,
                .una = self.rcv_nxt,
                .len = 0,
            });

            @memcpy(pkt_buf[pos..][0..HEADER_LEN], &hdr_buf);

            pos += HEADER_LEN;
        }

        self.acklist.clearRetainingCapacity();

        const cwnd = @min(self.snd_wnd, @max(self.rmt_wnd, 1));

        while (snBefore(self.snd_nxt, self.snd_una +% cwnd) and self.snd_queue.items.len > 0) {
            var seg = self.snd_queue.orderedRemove(0);

            seg.conv = self.conv;
            seg.cmd = CMD_PUSH;
            seg.wnd = unused_wnd;
            seg.ts = now32;
            seg.sn = self.snd_nxt;
            seg.una = self.rcv_nxt;
            seg.resendts = now_ms;
            seg.rto = self.rx_rto;
            seg.fastack = 0;
            seg.xmit = 0;
            self.snd_nxt +%= 1;

            self.snd_buf.append(gpa, seg) catch {
                seg.deinit(gpa);

                break;
            };
        }

        for (self.snd_buf.items) |*seg| {
            var needs_send = false;

            if (seg.xmit == 0) {
                needs_send = true;
                seg.xmit = 1;
                seg.rto = self.rx_rto;
                seg.resendts = now_ms + seg.rto;
            } else if (now_ms >= seg.resendts) {
                needs_send = true;
                seg.xmit += 1;
                seg.rto += @max(seg.rto / 2, self.rx_minrto);
                seg.resendts = now_ms + seg.rto;
            } else if (self.fast_resend > 0 and seg.fastack >= self.fast_resend) {
                needs_send = true;
                seg.xmit += 1;
                seg.fastack = 0;
                seg.resendts = now_ms + seg.rto;
            }

            if (!needs_send) continue;

            seg.ts = now32;
            seg.wnd = unused_wnd;
            seg.una = self.rcv_nxt;
            const seg_total = HEADER_LEN + seg.data.len;

            if (pos + seg_total > self.mtu and pos > 0) {
                tx.send(peer, pkt_buf[0..pos]) catch {};

                pos = 0;
            }

            var hdr_buf: [HEADER_LEN]u8 = undefined;

            writeHeader(&hdr_buf, .{
                .conv = seg.conv,
                .cmd = seg.cmd,
                .frg = seg.frg,
                .wnd = seg.wnd,
                .ts = seg.ts,
                .sn = seg.sn,
                .una = seg.una,
                .len = @intCast(seg.data.len),
            });

            @memcpy(pkt_buf[pos..][0..HEADER_LEN], &hdr_buf);

            pos += HEADER_LEN;

            if (seg.data.len > 0) {
                @memcpy(pkt_buf[pos..][0..seg.data.len], seg.data);

                pos += seg.data.len;
            }
        }

        if (pos > 0) {
            tx.send(peer, pkt_buf[0..pos]) catch {};
        }
    }
};

const SessionKey = struct {
    peer: udp_reactor.PeerAddr,
    conv: u32,
};

const SessionKeyContext = struct {
    pub fn hash(_: SessionKeyContext, key: SessionKey) u64 {
        return key.peer.hash() ^ (@as(u64, key.conv) *% 0x9E3779B97F4A7C15);
    }
    pub fn eql(_: SessionKeyContext, a: SessionKey, b: SessionKey) bool {
        return a.conv == b.conv and a.peer.eql(b.peer);
    }
};

const SessionEntry = struct {
    peer: udp_reactor.PeerAddr,
    session: KcpSession,
};

const KcpSinkCtx = struct {
    gpa: std.mem.Allocator,
    session: *KcpSession,
};

fn kcpHttpSink(raw_ctx: ?*anyopaque, _: u16, _: []const u8, body: []const u8) !void {
    const kctx: *KcpSinkCtx = @ptrCast(@alignCast(raw_ctx.?));

    return kctx.session.sendMsg(kctx.gpa, body);
}

pub const KcpHandler = struct {
    pub const Context = KcpConfig;

    pub const State = struct {
        sessions: std.HashMapUnmanaged(SessionKey, SessionEntry, SessionKeyContext, std.hash_map.default_max_load_percentage) = .{},
    };
    pub fn init(_: Context, _: std.mem.Allocator) State {
        return .{};
    }
    pub fn deinit(_: Context, gpa: std.mem.Allocator, state: *State) void {
        var it = state.sessions.iterator();

        while (it.next()) |entry| {
            entry.value_ptr.session.deinit(gpa);
        }

        state.sessions.deinit(gpa);

        state.* = .{};
    }
    pub fn onDatagram(
        ctx: Context,
        gpa: std.mem.Allocator,
        state: *State,
        peer: udp_reactor.PeerAddr,
        payload: []const u8,
        now_ms: u64,
        tx: *udp_reactor.UdpTx,
        scratch: *pool.WorkerScratch,
    ) void {
        if (payload.len < HEADER_LEN) return;

        const conv = std.mem.readInt(u32, payload[0..4], .little);
        const key = SessionKey{ .peer = peer, .conv = conv };
        const gop = state.sessions.getOrPut(gpa, key) catch return;

        if (!gop.found_existing) {
            gop.value_ptr.* = .{
                .peer = peer,
                .session = KcpSession.init(ctx, conv, now_ms),
            };
        }

        const sess = &gop.value_ptr.session;

        sess.inputPacket(gpa, payload, now_ms, tx, peer) catch {
            var removed = state.sessions.fetchRemove(key).?;

            removed.value.session.deinit(gpa);

            return;
        };

        const s_alloc = scratch.allocator();

        while (true) {
            const maybe_msg = sess.recvNextMessage(gpa, s_alloc, ctx.max_message_bytes) catch break;
            const msg_bytes = maybe_msg orelse break;

            if (ctx.http_dispatch) |http_fn| {
                const parts = udp.splitRoutePayload(msg_bytes);

                const req = http1.HttpRequest{
                    .method = .POST,
                    .target = parts.path,
                    .path = parts.path,
                    .query = &.{},
                    .raw_head = &.{},
                    .body = parts.body,
                    .socket_handle = 0,
                    .keep_alive = true,
                };

                var sink_ctx = KcpSinkCtx{ .gpa = gpa, .session = sess };

                var res = http1.HttpResponse{
                    .conn = undefined,
                    .gpa = gpa,
                    .scratch = scratch,
                    .keep_alive = true,
                    .is_head = false,
                    .datagram_sink = kcpHttpSink,
                    .datagram_ctx = &sink_ctx,
                };

                http_fn(ctx.user_ctx, s_alloc, &req, &res) catch {};

                if (!res.sent) {
                    res.sendStatus(200, "OK") catch {};
                }
            } else if (ctx.dispatch) |kcp_fn| {
                const msg = KcpMessage{
                    .conv = conv,
                    .peer = peer,
                    .payload = msg_bytes,
                };

                var res = KcpResponse{
                    .gpa = gpa,
                    .session = sess,
                };

                kcp_fn(ctx.user_ctx, s_alloc, &msg, &res) catch {};
            }
        }

        sess.flush(gpa, now_ms, tx, peer, s_alloc);

        sess.next_flush_ms = now_ms + ctx.interval_ms;
    }
    pub fn onTick(
        ctx: Context,
        gpa: std.mem.Allocator,
        state: *State,
        now_ms: u64,
        tx: *udp_reactor.UdpTx,
        scratch: *pool.WorkerScratch,
    ) void {
        if (state.sessions.count() == 0) return;

        const s_alloc = scratch.allocator();
        var to_remove = std.ArrayList(SessionKey).empty;
        var it = state.sessions.iterator();

        while (it.next()) |entry| {
            const sess = &entry.value_ptr.session;

            if (now_ms -| sess.last_active_ms > ctx.idle_timeout_ms) {
                to_remove.append(s_alloc, entry.key_ptr.*) catch {};

                continue;
            }

            if (now_ms >= sess.next_flush_ms) {
                sess.flush(gpa, now_ms, tx, entry.value_ptr.peer, s_alloc);

                sess.next_flush_ms = now_ms + ctx.interval_ms;
            }
        }

        for (to_remove.items) |k| {
            if (state.sessions.fetchRemove(k)) |removed| {
                var s = removed.value.session;

                s.deinit(gpa);
            }
        }
    }
};

pub fn serveKcp(
    gpa: std.mem.Allocator,
    listen_cfg: types.ListenConfig,
    kcp_cfg: KcpConfig,
) !void {
    return udp_reactor.UdpReactor(KcpHandler).serve(gpa, listen_cfg, kcp_cfg);
}

pub fn serveHttpAdapter(
    gpa: std.mem.Allocator,
    listen_cfg: types.ListenConfig,
    http_cfg: http1.Http1Config,
) !void {
    return serveKcp(gpa, listen_cfg, .{
        .max_message_bytes = @max(http_cfg.max_body_bytes, 65536),
        .http_dispatch = http_cfg.dispatch,
        .user_ctx = http_cfg.user_ctx,
    });
}
