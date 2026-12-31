const std = @import("std");
const builtin = @import("builtin");
const standard = @import("standard");
const gateway = standard.gateway;
const ws_codec = gateway.ws_codec;
const ws = gateway.websocket;
const types = gateway.types;
const posix = std.posix;
const is_windows = builtin.os.tag == .windows;
const Sock = if (is_windows) usize else c_int;

test "ws_codec computes RFC 6455 Sec-WebSocket-Accept test vector and formats handshake" {
    var accept: [28]u8 = undefined;

    ws_codec.computeAcceptKey("dGhlIHNhbXBsZSBub25jZQ==", &accept);

    try std.testing.expectEqualStrings("s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", &accept);

    var resp_buf: [256]u8 = undefined;
    const resp = ws_codec.formatHandshakeResponse("dGhlIHNhbXBsZSBub25jZQ==", &resp_buf);

    try std.testing.expect(std.mem.startsWith(u8, resp, "HTTP/1.1 101 Switching Protocols\r\n"));
    try std.testing.expect(std.mem.indexOf(u8, resp, "Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\n") != null);
}

test "ws_codec validates Upgrade request edge cases, frame headers, and unmasking" {
    const valid = "GET /chat?room=42 HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: keep-alive, Upgrade\r\nUpgrade: WebSocket\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\nEXTRA";
    const parsed = try ws_codec.parseUpgradeRequest(valid, 1024);

    try std.testing.expectEqualStrings("/chat", parsed.path);
    try std.testing.expectEqualStrings("room=42", parsed.query);
    try std.testing.expectEqualStrings("dGhlIHNhbXBsZSBub25jZQ==", &parsed.sec_key);
    try std.testing.expectEqual(valid.len - 5, parsed.head_end);
    try std.testing.expectError(error.Incomplete, ws_codec.parseUpgradeRequest("GET /ws HTTP/1.1\r\nHost: x\r\n", 1024));
    try std.testing.expectError(error.HeaderTooLarge, ws_codec.parseUpgradeRequest("GET /ws HTTP/1.1\r\nHost: x\r\n\r\n", 16));
    try std.testing.expectError(error.MethodNotAllowed, ws_codec.parseUpgradeRequest("POST /ws HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n", 1024));
    try std.testing.expectError(error.UpgradeRequired, ws_codec.parseUpgradeRequest("GET /ws HTTP/1.1\r\nHost: x\r\n\r\n", 1024));
    try std.testing.expectError(error.BadRequest, ws_codec.parseUpgradeRequest("GET /ws HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: upgrade\r\nSec-WebSocket-Key: badkey\r\nSec-WebSocket-Version: 13\r\n\r\n", 1024));

    // 7-bit, 16-bit, and 64-bit frame headers
    const h7 = try ws_codec.parseFrameHeader(&[_]u8{ 0x81, 0x85, 0x11, 0x22, 0x33, 0x44 });

    try std.testing.expect(h7.fin and h7.masked);
    try std.testing.expectEqual(ws_codec.Opcode.text, h7.opcode);
    try std.testing.expectEqual(@as(usize, 5), h7.payload_len);
    try std.testing.expectEqual(@as(usize, 6), h7.hdr_len);

    const h16 = try ws_codec.parseFrameHeader(&[_]u8{ 0x82, 0xFE, 0x04, 0x00, 1, 2, 3, 4 });

    try std.testing.expectEqual(ws_codec.Opcode.binary, h16.opcode);
    try std.testing.expectEqual(@as(usize, 1024), h16.payload_len);
    try std.testing.expectEqual(@as(usize, 8), h16.hdr_len);

    const h64 = try ws_codec.parseFrameHeader(&[_]u8{ 0x82, 0xFF, 0, 0, 0, 0, 0, 1, 0, 0, 9, 8, 7, 6 });

    try std.testing.expectEqual(@as(usize, 65536), h64.payload_len);
    try std.testing.expectEqual(@as(usize, 14), h64.hdr_len);

    // Reject RSV bits, fragmented control frames, and oversized control frames
    try std.testing.expectError(error.ProtocolError, ws_codec.parseFrameHeader(&[_]u8{ 0x91, 0x80, 1, 2, 3, 4 }));
    try std.testing.expectError(error.ProtocolError, ws_codec.parseFrameHeader(&[_]u8{ 0x09, 0x80, 1, 2, 3, 4 }));
    try std.testing.expectError(error.ProtocolError, ws_codec.parseFrameHeader(&[_]u8{ 0x89, 0xFE, 0, 126, 1, 2, 3, 4 }));

    // Unmask across split offsets
    var msg = [_]u8{ 'H', 'e', 'l', 'l', 'o', '!' };
    const mask = [4]u8{ 0x37, 0xFA, 0x21, 0x3D };

    for (&msg, 0..) |*b, i| b.* ^= mask[i & 3];

    ws_codec.unmaskInPlace(msg[0..3], mask, 0);
    ws_codec.unmaskInPlace(msg[3..], mask, 3);

    try std.testing.expectEqualStrings("Hello!", &msg);
}

const WsServerReady = struct {
    done: std.atomic.Value(bool) = .init(false),
    port: u16 = 0,
};

fn onWsReady(ctx: ?*anyopaque, actual_port: u16, _: []const u8, _: usize) void {
    const ready: *WsServerReady = @ptrCast(@alignCast(ctx.?));

    ready.port = actual_port;

    ready.done.store(true, .release);
}

fn wsTestDispatch(
    _: ?*anyopaque,
    allocator: std.mem.Allocator,
    msg: *const ws.WsMessage,
    res: *ws.WsResponse,
) !void {
    if (std.mem.eql(u8, msg.path, "/echo")) {
        if (msg.opcode == .binary) {
            return res.sendBinary(msg.payload);
        }

        return res.sendText(msg.payload);
    }

    if (std.mem.eql(u8, msg.path, "/meta")) {
        const reply = try std.fmt.allocPrint(allocator, "{s}?{s}:{s}", .{ msg.path, msg.query, msg.payload });

        return res.sendText(reply);
    }

    return res.close(.policy_violation, "unknown route");
}

const WsHarness = struct {
    mode: types.BackendMode = .auto,
    control: types.ServerControl = .{},
    ready: WsServerReady = .{},
    err: ?anyerror = null,
    thread: std.Thread = undefined,
    fn run(self: *WsHarness) void {
        ws.serveWebSocket(std.testing.allocator, .{
            .listen = "127.0.0.1:0",
            .worker_count = 2,
            .backend_mode = self.mode,
            .ready_cb = onWsReady,
            .ready_ctx = &self.ready,
            .control = &self.control,
        }, .{
            .max_header_bytes = 1024,
            .max_message_bytes = 131072,
            .dispatch = wsTestDispatch,
        }) catch |e| {
            self.err = e;

            self.ready.done.store(true, .release);
        };
    }

    fn start(self: *WsHarness) !void {
        self.thread = try std.Thread.spawn(.{}, run, .{self});

        while (!self.ready.done.load(.acquire)) {
            std.atomic.spinLoopHint();
        }

        if (self.err) |e| return e;
    }
    fn stop(self: *WsHarness) void {
        self.control.requestStop();
        self.thread.join();
    }
};

fn closeSock(sock: Sock) void {
    if (comptime is_windows) {
        unreachable;
    } else {
        _ = std.c.close(sock);
    }
}

fn connectLoopback(port: u16) !Sock {
    if (comptime is_windows) {
        return error.Unsupported;
    }

    const c = std.c;
    const sock = c.socket(c.AF.INET, c.SOCK.STREAM, 0);

    if (sock < 0) return error.SocketFailed;

    errdefer _ = c.close(sock);

    var addr = posix.sockaddr.in{
        .family = c.AF.INET,
        .port = std.mem.nativeToBig(u16, port),
        .addr = std.mem.nativeToBig(u32, 0x7f000001),
        .zero = .{ 0, 0, 0, 0, 0, 0, 0, 0 },
    };

    if (c.connect(sock, @ptrCast(&addr), @sizeOf(posix.sockaddr.in)) != 0) {
        return error.ConnectFailed;
    }

    return sock;
}

fn sendAll(sock: Sock, bytes: []const u8) !void {
    var sent: usize = 0;

    while (sent < bytes.len) {
        const n = std.c.send(sock, bytes[sent..].ptr, bytes[sent..].len, 0);

        if (n > 0) {
            sent += @intCast(n);

            continue;
        }

        if (n < 0 and posix.errno(n) == .INTR) continue;

        return error.SendFailed;
    }
}

fn recvExact(sock: Sock, buf: []u8) !void {
    var got: usize = 0;

    while (got < buf.len) {
        const n = std.c.recv(sock, buf[got..].ptr, buf[got..].len, 0);

        if (n > 0) {
            got += @intCast(n);

            continue;
        }

        if (n < 0 and posix.errno(n) == .INTR) continue;

        return error.UnexpectedEof;
    }
}

fn recvUntilDoubleCrlf(sock: Sock, buf: []u8) !usize {
    var got: usize = 0;

    while (got < buf.len) {
        const n = std.c.recv(sock, buf[got..].ptr, buf[got..].len, 0);

        if (n == 0) break;

        if (n < 0) {
            if (posix.errno(n) == .INTR) continue;

            return error.RecvFailed;
        }

        got += @intCast(n);

        if (std.mem.indexOf(u8, buf[0..got], "\r\n\r\n") != null) break;
    }

    return got;
}

fn buildMaskedFrame(
    allocator: std.mem.Allocator,
    fin: bool,
    opcode: ws_codec.Opcode,
    mask: [4]u8,
    payload: []const u8,
) ![]u8 {
    var hdr_len: usize = 2 + 4;

    if (payload.len >= 126 and payload.len <= 65535) hdr_len += 2 else if (payload.len > 65535) hdr_len += 8;

    const frame = try allocator.alloc(u8, hdr_len + payload.len);
    frame[0] = (if (fin) @as(u8, 0x80) else 0) | @backingInt(opcode);

    var off: usize = 2;

    if (payload.len <= 125) {
        frame[1] = 0x80 | @as(u8, @intCast(payload.len));
    } else if (payload.len <= 65535) {
        frame[1] = 0x80 | 126;

        std.mem.writeInt(u16, frame[2..4], @intCast(payload.len), .big);

        off = 4;
    } else {
        frame[1] = 0x80 | 127;

        std.mem.writeInt(u64, frame[2..10], @intCast(payload.len), .big);

        off = 10;
    }

    @memcpy(frame[off..][0..4], &mask);

    off += 4;

    for (payload, 0..) |b, i| {
        frame[off + i] = b ^ mask[i & 3];
    }

    return frame;
}

const DecodedFrame = struct {
    fin: bool,
    opcode: ws_codec.Opcode,
    payload: []u8,
};

fn recvWsFrame(allocator: std.mem.Allocator, sock: Sock) !DecodedFrame {
    var hbuf: [2]u8 = undefined;

    try recvExact(sock, &hbuf);

    const fin = (hbuf[0] & 0x80) != 0;
    const opcode = ws_codec.Opcode.fromU4(@truncate(hbuf[0] & 0x0F)) orelse return error.InvalidOpcode;
    const len7 = hbuf[1] & 0x7F;
    var plen: usize = len7;

    if (len7 == 126) {
        var ext: [2]u8 = undefined;

        try recvExact(sock, &ext);

        plen = std.mem.readInt(u16, &ext, .big);
    } else if (len7 == 127) {
        var ext: [8]u8 = undefined;

        try recvExact(sock, &ext);

        plen = @intCast(std.mem.readInt(u64, &ext, .big));
    }

    const payload = try allocator.alloc(u8, plen);

    errdefer allocator.free(payload);

    if (plen > 0) try recvExact(sock, payload);

    return .{ .fin = fin, .opcode = opcode, .payload = payload };
}

fn expectUpgrade101(sock: Sock, path: []const u8) !void {
    const req = try std.fmt.allocPrint(
        std.testing.allocator,
        "GET {s} HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n",
        .{path},
    );

    defer std.testing.allocator.free(req);

    try sendAll(sock, req);

    var buf: [512]u8 = undefined;
    const n = try recvUntilDoubleCrlf(sock, &buf);

    try std.testing.expect(std.mem.startsWith(u8, buf[0..n], "HTTP/1.1 101 Switching Protocols\r\n"));
    try std.testing.expect(std.mem.indexOf(u8, buf[0..n], "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=") != null);
}

test "Reactor(WebSocketHandler) handles upgrade, RFC 6455 frames, fragmentation, errors, and high concurrency" {
    if (comptime is_windows) return error.SkipZigTest;

    var harness = WsHarness{};

    try harness.start();

    defer harness.stop();

    const port = harness.ready.port;

    // 1. Handshake rejection (426 Upgrade Required)
    {
        const sock = try connectLoopback(port);

        defer closeSock(sock);

        try sendAll(sock, "GET /echo HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n");

        var buf: [512]u8 = undefined;
        const n = try recvUntilDoubleCrlf(sock, &buf);

        try std.testing.expect(std.mem.startsWith(u8, buf[0..n], "HTTP/1.1 426 Upgrade Required\r\n"));
    }

    // 2. Text, 64 KB binary echo, fragmented message + interleaved Ping/Pong, and Close(1000)
    {
        const sock = try connectLoopback(port);

        defer closeSock(sock);

        try expectUpgrade101(sock, "/echo");

        // Text frame
        const tf = try buildMaskedFrame(std.testing.allocator, true, .text, .{ 1, 2, 3, 4 }, "hello zray ws");

        defer std.testing.allocator.free(tf);

        try sendAll(sock, tf);

        const tr = try recvWsFrame(std.testing.allocator, sock);

        defer std.testing.allocator.free(tr.payload);

        try std.testing.expect(tr.fin);
        try std.testing.expectEqual(ws_codec.Opcode.text, tr.opcode);
        try std.testing.expectEqualStrings("hello zray ws", tr.payload);

        // 64 KB large binary frame (> read_buf)
        const big = try std.testing.allocator.alloc(u8, 65536);

        defer std.testing.allocator.free(big);

        for (big, 0..) |*b, i| b.* = @intCast(i & 0xFF);

        const bf = try buildMaskedFrame(std.testing.allocator, true, .binary, .{ 9, 8, 7, 6 }, big);

        defer std.testing.allocator.free(bf);

        try sendAll(sock, bf);

        const br = try recvWsFrame(std.testing.allocator, sock);

        defer std.testing.allocator.free(br.payload);

        try std.testing.expectEqual(ws_codec.Opcode.binary, br.opcode);
        try std.testing.expectEqualSlices(u8, big, br.payload);

        // Fragmented message with interleaved Ping
        const f1 = try buildMaskedFrame(std.testing.allocator, false, .text, .{ 4, 3, 2, 1 }, "part-one/");

        defer std.testing.allocator.free(f1);

        const ping = try buildMaskedFrame(std.testing.allocator, true, .ping, .{ 5, 6, 7, 8 }, "hb");

        defer std.testing.allocator.free(ping);

        const f2 = try buildMaskedFrame(std.testing.allocator, true, .continuation, .{ 8, 7, 6, 5 }, "part-two");

        defer std.testing.allocator.free(f2);

        try sendAll(sock, f1);
        try sendAll(sock, ping);

        const pong = try recvWsFrame(std.testing.allocator, sock);

        defer std.testing.allocator.free(pong.payload);

        try std.testing.expectEqual(ws_codec.Opcode.pong, pong.opcode);
        try std.testing.expectEqualStrings("hb", pong.payload);
        try sendAll(sock, f2);

        const fr = try recvWsFrame(std.testing.allocator, sock);

        defer std.testing.allocator.free(fr.payload);

        try std.testing.expectEqual(ws_codec.Opcode.text, fr.opcode);
        try std.testing.expectEqualStrings("part-one/part-two", fr.payload);

        // Normal Close(1000)
        const cf = try buildMaskedFrame(std.testing.allocator, true, .close, .{ 1, 1, 2, 2 }, &[_]u8{ 0x03, 0xE8 });

        defer std.testing.allocator.free(cf);

        try sendAll(sock, cf);

        const cr = try recvWsFrame(std.testing.allocator, sock);

        defer std.testing.allocator.free(cr.payload);

        try std.testing.expectEqual(ws_codec.Opcode.close, cr.opcode);
        try std.testing.expectEqualSlices(u8, &[_]u8{ 0x03, 0xE8 }, cr.payload);
    }

    // 3. Upgrade + pipelined frame in single write + route/query preservation
    {
        const sock = try connectLoopback(port);

        defer closeSock(sock);

        const f = try buildMaskedFrame(std.testing.allocator, true, .text, .{ 7, 7, 7, 7 }, "hi");

        defer std.testing.allocator.free(f);

        const req = "GET /meta?v=9 HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n";

        try sendAll(sock, req);
        try sendAll(sock, f);

        var hbuf: [512]u8 = undefined;
        const hn = try recvUntilDoubleCrlf(sock, &hbuf);

        try std.testing.expect(std.mem.startsWith(u8, hbuf[0..hn], "HTTP/1.1 101 "));

        const tail = hbuf[std.mem.indexOf(u8, hbuf[0..hn], "\r\n\r\n").? + 4 .. hn];

        if (tail.len > 0) {
            try std.testing.expectEqualStrings("/meta?v=9:hi", tail[2..]);
        } else {
            const mr = try recvWsFrame(std.testing.allocator, sock);

            defer std.testing.allocator.free(mr.payload);

            try std.testing.expectEqualStrings("/meta?v=9:hi", mr.payload);
        }
    }
    // 4. Unmasked client frame -> Close(1002)
    {
        const sock = try connectLoopback(port);

        defer closeSock(sock);

        try expectUpgrade101(sock, "/echo");
        try sendAll(sock, &[_]u8{ 0x81, 0x02, 'h', 'i' });

        const cr = try recvWsFrame(std.testing.allocator, sock);

        defer std.testing.allocator.free(cr.payload);

        try std.testing.expectEqual(ws_codec.Opcode.close, cr.opcode);
        try std.testing.expectEqual(@as(u16, 1002), std.mem.readInt(u16, cr.payload[0..2], .big));
    }

    // 5. 128 concurrent open WebSocket connections
    {
        var conns: [128]Sock = undefined;
        var opened: usize = 0;

        defer {
            for (conns[0..opened]) |s| closeSock(s);
        }

        for (0..128) |i| {
            const s = try connectLoopback(port);

            conns[i] = s;
            opened += 1;

            try expectUpgrade101(s, "/echo");
        }

        const ping = try buildMaskedFrame(std.testing.allocator, true, .text, .{ 2, 4, 6, 8 }, "pool");

        defer std.testing.allocator.free(ping);

        for (conns) |s| try sendAll(s, ping);

        for (conns) |s| {
            const fr = try recvWsFrame(std.testing.allocator, s);

            defer std.testing.allocator.free(fr.payload);

            try std.testing.expectEqualStrings("pool", fr.payload);
        }
    }
}
