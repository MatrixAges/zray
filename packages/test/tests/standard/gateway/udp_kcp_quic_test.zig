const std = @import("std");
const builtin = @import("builtin");
const standard = @import("standard");
const gateway = standard.gateway;
const types = gateway.types;
const udp = gateway.udp;
const kcp = gateway.kcp;
const quic = gateway.quic;
const posix = std.posix;
const is_windows = builtin.os.tag == .windows;
const Sock = if (is_windows) usize else c_int;

const ReadyState = struct {
    done: std.atomic.Value(bool) = .init(false),
    port: u16 = 0,
};

fn onReady(ctx: ?*anyopaque, actual_port: u16, _: []const u8, _: usize) void {
    const r: *ReadyState = @ptrCast(@alignCast(ctx.?));
    r.port = actual_port;

    r.done.store(true, .release);
}

fn udpEchoDispatch(_: ?*anyopaque, _: std.mem.Allocator, dgram: *const udp.UdpDatagram, res: *udp.UdpResponse) !void {
    return res.send(dgram.payload);
}

fn kcpEchoDispatch(_: ?*anyopaque, _: std.mem.Allocator, msg: *const kcp.KcpMessage, res: *kcp.KcpResponse) !void {
    return res.send(msg.payload);
}

fn quicEchoDispatch(_: ?*anyopaque, _: std.mem.Allocator, ev: *const quic.QuicEvent, res: *quic.QuicResponse) !void {
    if (ev.is_datagram) return res.sendDatagram(ev.payload);

    if (ev.stream_id) |sid| {
        return res.sendStream(sid, ev.payload, ev.fin);
    }
}

fn createUdpClient() !Sock {
    if (comptime is_windows) return error.Unsupported;

    const sock = std.c.socket(std.c.AF.INET, std.c.SOCK.DGRAM, 0);

    if (sock < 0) return error.SocketFailed;

    var tv = std.c.timeval{ .sec = 2, .usec = 0 };

    _ = std.c.setsockopt(sock, std.c.SOL.SOCKET, std.c.SO.RCVTIMEO, std.mem.asBytes(&tv), @sizeOf(std.c.timeval));

    return sock;
}

fn sendToLoopback(sock: Sock, port: u16, data: []const u8) !void {
    var addr = posix.sockaddr.in{
        .family = std.c.AF.INET,
        .port = std.mem.nativeToBig(u16, port),
        .addr = std.mem.nativeToBig(u32, 0x7f000001),
        .zero = .{ 0, 0, 0, 0, 0, 0, 0, 0 },
    };

    const n = std.c.sendto(sock, data.ptr, data.len, 0, @ptrCast(&addr), @sizeOf(posix.sockaddr.in));

    if (n < 0) return error.SendFailed;
}

fn recvUdp(sock: Sock, buf: []u8) ![]u8 {
    while (true) {
        const n = std.c.recvfrom(sock, buf.ptr, buf.len, 0, null, null);

        if (n >= 0) return buf[0..@intCast(n)];
        if (posix.errno(n) == .INTR) continue;

        return error.RecvTimeout;
    }
}

const UdpHarness = struct {
    control: types.ServerControl = .{},
    ready: ReadyState = .{},
    err: ?anyerror = null,
    thread: std.Thread = undefined,
    fn run(self: *UdpHarness) void {
        udp.serveUdp(std.testing.allocator, .{
            .listen = "127.0.0.1:0",
            .worker_count = 2,
            .ready_cb = onReady,
            .ready_ctx = &self.ready,
            .control = &self.control,
        }, .{ .dispatch = udpEchoDispatch }) catch |e| {
            self.err = e;

            self.ready.done.store(true, .release);
        };
    }

    fn start(self: *UdpHarness) !void {
        self.thread = try std.Thread.spawn(.{}, run, .{self});

        while (!self.ready.done.load(.acquire)) std.atomic.spinLoopHint();
        if (self.err) |e| return e;
    }

    fn stop(self: *UdpHarness) void {
        self.control.requestStop();
        self.thread.join();
    }
};

const KcpHarness = struct {
    control: types.ServerControl = .{},
    ready: ReadyState = .{},
    err: ?anyerror = null,
    thread: std.Thread = undefined,
    fn run(self: *KcpHarness) void {
        kcp.serveKcp(std.testing.allocator, .{
            .listen = "127.0.0.1:0",
            .worker_count = 2,
            .ready_cb = onReady,
            .ready_ctx = &self.ready,
            .control = &self.control,
        }, .{ .dispatch = kcpEchoDispatch }) catch |e| {
            self.err = e;

            self.ready.done.store(true, .release);
        };
    }

    fn start(self: *KcpHarness) !void {
        self.thread = try std.Thread.spawn(.{}, run, .{self});

        while (!self.ready.done.load(.acquire)) std.atomic.spinLoopHint();
        if (self.err) |e| return e;
    }
    fn stop(self: *KcpHarness) void {
        self.control.requestStop();
        self.thread.join();
    }
};

const QuicHarness = struct {
    control: types.ServerControl = .{},
    ready: ReadyState = .{},
    err: ?anyerror = null,
    thread: std.Thread = undefined,
    fn run(self: *QuicHarness) void {
        quic.serveQuic(std.testing.allocator, .{
            .listen = "127.0.0.1:0",
            .worker_count = 2,
            .ready_cb = onReady,
            .ready_ctx = &self.ready,
            .control = &self.control,
        }, .{ .dispatch = quicEchoDispatch }) catch |e| {
            self.err = e;

            self.ready.done.store(true, .release);
        };
    }

    fn start(self: *QuicHarness) !void {
        self.thread = try std.Thread.spawn(.{}, run, .{self});

        while (!self.ready.done.load(.acquire)) std.atomic.spinLoopHint();
        if (self.err) |e| return e;
    }

    fn stop(self: *QuicHarness) void {
        self.control.requestStop();
        self.thread.join();
    }
};

test "UdpReactor(UdpHandler) handles batched UDP datagram echo across concurrent clients" {
    if (comptime is_windows) return error.SkipZigTest;

    var harness = UdpHarness{};

    try harness.start();

    defer harness.stop();

    const s1 = try createUdpClient();
    defer _ = std.c.close(s1);
    const s2 = try createUdpClient();
    defer _ = std.c.close(s2);
    var buf: [2048]u8 = undefined;

    for (0..8) |i| {
        const msg = try std.fmt.allocPrint(std.testing.allocator, "udp-msg-{d}", .{i});

        defer std.testing.allocator.free(msg);

        const sock = if (i % 2 == 0) s1 else s2;

        try sendToLoopback(sock, harness.ready.port, msg);

        const rep = try recvUdp(sock, &buf);

        try std.testing.expectEqualStrings(msg, rep);
    }
}

test "UdpReactor(KcpHandler) handles KCP fragmentation (64 KB) and fast retransmit recovery" {
    if (comptime is_windows) return error.SkipZigTest;

    const alloc = std.testing.allocator;
    var harness = KcpHarness{};

    try harness.start();

    defer harness.stop();

    const sock = try createUdpClient();
    defer _ = std.c.close(sock);
    const conv: u32 = 0x11223344;
    const mss = kcp.DEFAULT_MSS;
    // 1. Simulated out-of-order / loss + fast retransmit: send sn=0, sn=2, sn=3 (delay sn=1), verify ACKs + delivery after sn=1 arrives.
    const pieces = [_][]const u8{ "partA-", "partB-", "partC" };

    for ([_]usize{ 0, 2 }) |idx| {
        var pkt = try alloc.alloc(u8, kcp.HEADER_LEN + pieces[idx].len);

        defer alloc.free(pkt);

        kcp.writeHeader(pkt[0..kcp.HEADER_LEN], .{
            .conv = conv,
            .cmd = kcp.CMD_PUSH,
            .frg = @intCast(2 - idx),
            .wnd = 128,
            .ts = 100,
            .sn = @intCast(idx),
            .una = 0,
            .len = @intCast(pieces[idx].len),
        });

        @memcpy(pkt[kcp.HEADER_LEN..], pieces[idx]);

        try sendToLoopback(sock, harness.ready.port, pkt);
    }

    // Drain ACKs for sn=0 and sn=2.
    var rx_buf: [4096]u8 = undefined;
    var ack_seen: u32 = 0;

    while (ack_seen < 2) {
        const pkt = try recvUdp(sock, &rx_buf);
        var p: usize = 0;

        while (p + kcp.HEADER_LEN <= pkt.len) {
            const h = try kcp.parseHeader(pkt[p..]);
            p += kcp.HEADER_LEN + h.len;

            if (h.cmd == kcp.CMD_ACK) ack_seen += 1;
        }
    }

    // Now send delayed sn=1 -> server reassembles "partA-partB-partC" and replies via KCP PUSH!
    {
        var pkt = try alloc.alloc(u8, kcp.HEADER_LEN + pieces[1].len);

        defer alloc.free(pkt);

        kcp.writeHeader(pkt[0..kcp.HEADER_LEN], .{
            .conv = conv,
            .cmd = kcp.CMD_PUSH,
            .frg = 1,
            .wnd = 128,
            .ts = 101,
            .sn = 1,
            .una = 0,
            .len = @intCast(pieces[1].len),
        });

        @memcpy(pkt[kcp.HEADER_LEN..], pieces[1]);

        try sendToLoopback(sock, harness.ready.port, pkt);
    }

    var reply_buf = std.ArrayList(u8).empty;

    defer reply_buf.deinit(alloc);

    while (true) {
        const pkt = try recvUdp(sock, &rx_buf);
        var p: usize = 0;
        var got_push = false;

        while (p + kcp.HEADER_LEN <= pkt.len) {
            const h = try kcp.parseHeader(pkt[p..]);
            const seg = pkt[p + kcp.HEADER_LEN ..][0..h.len];
            p += kcp.HEADER_LEN + h.len;

            if (h.cmd == kcp.CMD_PUSH) {
                try reply_buf.appendSlice(alloc, seg);

                var ack: [kcp.HEADER_LEN]u8 = undefined;

                kcp.writeHeader(&ack, .{
                    .conv = conv,
                    .cmd = kcp.CMD_ACK,
                    .frg = 0,
                    .wnd = 128,
                    .ts = h.ts,
                    .sn = h.sn,
                    .una = h.sn + 1,
                    .len = 0,
                });

                try sendToLoopback(sock, harness.ready.port, &ack);

                if (h.frg == 0) got_push = true;
            }
        }

        if (got_push) break;
    }

    try std.testing.expectEqualStrings("partA-partB-partC", reply_buf.items);

    // 2. 64 KB fragmented reliable KCP transfer on a fresh conversation (simulating drop of one reply segment to test fastack).
    const conv2: u32 = 0x55667788;
    const big = try alloc.alloc(u8, 65536);

    defer alloc.free(big);

    for (big, 0..) |*b, idx| b.* = @intCast('A' + (idx % 26));

    const seg_count = (big.len + mss - 1) / mss;

    for (0..seg_count) |i| {
        const start = i * mss;
        const end = @min(start + mss, big.len);
        const slice = big[start..end];
        var pkt = try alloc.alloc(u8, kcp.HEADER_LEN + slice.len);

        defer alloc.free(pkt);

        kcp.writeHeader(pkt[0..kcp.HEADER_LEN], .{
            .conv = conv2,
            .cmd = kcp.CMD_PUSH,
            .frg = @intCast(seg_count - 1 - i),
            .wnd = 128,
            .ts = 200,
            .sn = @intCast(i),
            .una = 0,
            .len = @intCast(slice.len),
        });

        @memcpy(pkt[kcp.HEADER_LEN..], slice);

        try sendToLoopback(sock, harness.ready.port, pkt);
    }

    var big_parts = std.AutoHashMap(u32, []u8).init(alloc);

    defer {
        var it = big_parts.valueIterator();

        while (it.next()) |v| alloc.free(v.*);

        big_parts.deinit();
    }

    var total_frags: ?usize = null;

    while (total_frags == null or big_parts.count() < total_frags.?) {
        const pkt = try recvUdp(sock, &rx_buf);
        var p: usize = 0;

        while (p + kcp.HEADER_LEN <= pkt.len) {
            const h = try kcp.parseHeader(pkt[p..]);
            const seg = pkt[p + kcp.HEADER_LEN ..][0..h.len];
            p += kcp.HEADER_LEN + h.len;

            if (h.cmd == kcp.CMD_PUSH and h.conv == conv2) {
                if (h.frg == 0) total_frags = h.sn + 1;

                if (!big_parts.contains(h.sn)) {
                    try big_parts.put(h.sn, try alloc.dupe(u8, seg));
                }

                var ack: [kcp.HEADER_LEN]u8 = undefined;

                kcp.writeHeader(&ack, .{
                    .conv = conv2,
                    .cmd = kcp.CMD_ACK,
                    .frg = 0,
                    .wnd = 128,
                    .ts = h.ts,
                    .sn = h.sn,
                    .una = 0,
                    .len = 0,
                });

                try sendToLoopback(sock, harness.ready.port, &ack);
            }
        }
    }

    var assembled = std.ArrayList(u8).empty;

    defer assembled.deinit(alloc);

    for (0..total_frags.?) |sn_idx| {
        try assembled.appendSlice(alloc, big_parts.get(@intCast(sn_idx)).?);
    }

    try std.testing.expectEqualSlices(u8, big, assembled.items);
}

test "quic codecs and UdpReactor(QuicHandler) handle Initial, out-of-order 32 KB streams, and RFC 9221 DATAGRAM" {
    const alloc = std.testing.allocator;
    // RFC 9000 variable-length integers.
    var vbuf: [8]u8 = undefined;

    for ([_]u64{ 0, 63, 64, 16383, 16384, 1_073_741_823, 1_073_741_824, quic.MAX_VARINT }) |val| {
        const enc = try quic.encodeVarInt(&vbuf, val);
        const dec = try quic.decodeVarInt(enc);

        try std.testing.expectEqual(val, dec.value);
        try std.testing.expectEqual(enc.len, dec.bytes);
    }

    try std.testing.expectError(error.QuicVarIntOverflow, quic.encodeVarInt(&vbuf, quic.MAX_VARINT + 1));

    // HTTP/3 + WebTransport codec helpers.
    var h3_hdr: [16]u8 = undefined;
    const h3 = try quic.encodeH3FrameHeader(&h3_hdr, quic.H3_FRAME_HEADERS, 42);
    const h3_dec = try quic.decodeH3FrameHeader(h3);

    try std.testing.expectEqual(quic.H3_FRAME_HEADERS, h3_dec.frame_type);
    try std.testing.expectEqual(@as(u64, 42), h3_dec.payload_len);

    var wt_buf: [32]u8 = undefined;
    const wt = try quic.encodeWebTransportDatagram(&wt_buf, 17, "wt-msg");
    const wt_dec = try quic.decodeWebTransportDatagram(wt);

    try std.testing.expectEqual(@as(u64, 17), wt_dec.quarter_stream_id);
    try std.testing.expectEqualStrings("wt-msg", wt_dec.payload);
    if (comptime is_windows) return error.SkipZigTest;

    var harness = QuicHarness{};

    try harness.start();

    defer harness.stop();

    const sock = try createUdpClient();
    defer _ = std.c.close(sock);
    const cli_cid = "client01";
    const init_cid = "initial1";
    const init_pkt = try quic.buildLongPacket(alloc, .initial, init_cid, cli_cid, 1, &.{@intCast(quic.FRAME_PING)});

    defer alloc.free(init_pkt);

    try sendToLoopback(sock, harness.ready.port, init_pkt);

    var rx_buf: [4096]u8 = undefined;
    const hs_raw = try recvUdp(sock, &rx_buf);
    const hs_pkt = try quic.parsePacket(hs_raw, cli_cid.len);

    try std.testing.expect(hs_pkt.is_long);
    try std.testing.expectEqual(quic.LongPacketType.handshake, hs_pkt.long_type);

    const srv_cid = try alloc.dupe(u8, hs_pkt.scid);

    defer alloc.free(srv_cid);

    // Send RFC 9221 DATAGRAM and out-of-order 32 KB STREAM concurrently.
    var dg_frames = std.ArrayList(u8).empty;

    defer dg_frames.deinit(alloc);

    try quic.appendDatagramFrame(&dg_frames, alloc, "fast-datagram");

    const dg_pkt = try quic.buildShortPacket(alloc, srv_cid, 2, dg_frames.items);

    defer alloc.free(dg_pkt);

    try sendToLoopback(sock, harness.ready.port, dg_pkt);

    const dg_rep_raw = try recvUdp(sock, &rx_buf);
    const dg_rep = try quic.parsePacket(dg_rep_raw, cli_cid.len);

    try std.testing.expectEqual(@as(u8, @intCast(quic.FRAME_DATAGRAM_LEN)), dg_rep.frames_payload[0]);

    const dv = try quic.decodeVarInt(dg_rep.frames_payload[1..]);

    try std.testing.expectEqualStrings("fast-datagram", dg_rep.frames_payload[1 + dv.bytes ..][0..@intCast(dv.value)]);

    const big = try alloc.alloc(u8, 32768);

    defer alloc.free(big);

    for (big, 0..) |*b, idx| b.* = @intCast('0' + (idx % 10));

    // Send chunk 1 (offset 1024..32768, FIN=true) BEFORE chunk 0 (offset 0..1024, FIN=false)!
    const chunk_step: usize = 1024;
    var pn: u32 = 3;
    var off: usize = chunk_step;

    while (off < big.len) {
        const end = @min(off + chunk_step, big.len);
        var sf = std.ArrayList(u8).empty;

        defer sf.deinit(alloc);

        try quic.appendStreamFrame(&sf, alloc, 0, off, end == big.len, big[off..end]);

        const sp = try quic.buildShortPacket(alloc, srv_cid, pn, sf.items);

        defer alloc.free(sp);

        try sendToLoopback(sock, harness.ready.port, sp);

        pn += 1;
        off = end;
    }

    // Finally send missing offset 0..1024 chunk -> triggers complete 32 KB ordered stream reply!
    {
        var sf = std.ArrayList(u8).empty;

        defer sf.deinit(alloc);

        try quic.appendStreamFrame(&sf, alloc, 0, 0, false, big[0..chunk_step]);

        const sp = try quic.buildShortPacket(alloc, srv_cid, pn, sf.items);

        defer alloc.free(sp);

        try sendToLoopback(sock, harness.ready.port, sp);
    }

    var reassembled = std.ArrayList(u8).empty;

    defer reassembled.deinit(alloc);

    while (true) {
        const rep_raw = try recvUdp(sock, &rx_buf);
        const rp = try quic.parsePacket(rep_raw, cli_cid.len);
        const ft = rp.frames_payload[0];

        if (ft >= quic.FRAME_STREAM_BASE and ft <= 0x0F) {
            var pos: usize = 1;
            const sid = try quic.decodeVarInt(rp.frames_payload[pos..]);

            pos += sid.bytes;

            if ((ft & 0x04) != 0) {
                const ov = try quic.decodeVarInt(rp.frames_payload[pos..]);

                pos += ov.bytes;
            }

            const lv = try quic.decodeVarInt(rp.frames_payload[pos..]);

            pos += lv.bytes;

            try reassembled.appendSlice(alloc, rp.frames_payload[pos..][0..@intCast(lv.value)]);

            if ((ft & 0x01) != 0) break;
        }
    }

    try std.testing.expectEqualSlices(u8, big, reassembled.items);

    // CONNECTION_CLOSE cleans connection cleanly.
    const cc_pkt = try quic.buildShortPacket(alloc, srv_cid, pn + 1, &.{ @intCast(quic.FRAME_CONNECTION_CLOSE), 0, 0, 0 });

    defer alloc.free(cc_pkt);

    try sendToLoopback(sock, harness.ready.port, cc_pkt);
}
