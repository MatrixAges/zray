const std = @import("std");
const builtin = @import("builtin");
const standard = @import("standard");
const gateway = standard.gateway;
const pqc = gateway.pqc;
const overlay_mod = gateway.pqc_overlay;
const types = gateway.types;
const http1 = gateway.http1;
const posix = std.posix;
const is_windows = builtin.os.tag == .windows;
const Sock = if (is_windows) usize else c_int;

const ReadyState = struct {
    done: std.atomic.Value(bool) = .init(false),
    port: u16 = 0,
};

fn onReady(ctx: ?*anyopaque, actual_port: u16, _: []const u8, _: usize) void {
    const ready: *ReadyState = @ptrCast(@alignCast(ctx.?));

    ready.port = actual_port;

    ready.done.store(true, .release);
}

fn echoAppDispatch(
    _: ?*anyopaque,
    allocator: std.mem.Allocator,
    req: *const http1.HttpRequest,
    res: *http1.HttpResponse,
) !void {
    if (std.mem.eql(u8, req.path, "/echo")) {
        const out = try std.fmt.allocPrint(allocator, "echo:{s}", .{req.body});

        return res.send(200, "OK", &.{}, out);
    }

    if (std.mem.eql(u8, req.path, "/bad")) {
        return res.respond(.bad_request, "bad-req", &.{});
    }

    return res.send(200, "OK", &.{}, req.body);
}

fn createTcpClient() !Sock {
    if (comptime is_windows) return error.Unsupported;

    const c = std.c;
    const sock = c.socket(c.AF.INET, c.SOCK.STREAM, 0);

    if (sock < 0) return error.SocketFailed;

    var tv = c.timeval{ .sec = 3, .usec = 0 };

    _ = c.setsockopt(sock, c.SOL.SOCKET, c.SO.RCVTIMEO, std.mem.asBytes(&tv), @sizeOf(c.timeval));

    return sock;
}

fn connectTcp(port: u16) !Sock {
    const sock = try createTcpClient();
    errdefer _ = std.c.close(sock);

    var addr = posix.sockaddr.in{
        .family = std.c.AF.INET,
        .port = std.mem.nativeToBig(u16, port),
        .addr = std.mem.nativeToBig(u32, 0x7f000001),
        .zero = .{ 0, 0, 0, 0, 0, 0, 0, 0 },
    };

    if (std.c.connect(sock, @ptrCast(&addr), @sizeOf(posix.sockaddr.in)) != 0) {
        return error.ConnectFailed;
    }

    return sock;
}

fn sendAll(sock: Sock, data: []const u8) !void {
    var off: usize = 0;

    while (off < data.len) {
        const n = std.c.send(sock, data[off..].ptr, data[off..].len, 0);

        if (n > 0) {
            off += @intCast(n);

            continue;
        }

        if (n < 0 and posix.errno(n) == .INTR) continue;

        return error.SendFailed;
    }
}

fn recvExact(sock: Sock, out: []u8) !void {
    var got: usize = 0;

    while (got < out.len) {
        const n = std.c.recv(sock, out[got..].ptr, out[got..].len, 0);

        if (n > 0) {
            got += @intCast(n);

            continue;
        }

        if (n < 0 and posix.errno(n) == .INTR) continue;

        return error.RecvFailed;
    }
}

fn httpPostRoundtrip(allocator: std.mem.Allocator, sock: Sock, path: []const u8, body: []const u8) !struct { status_line: []u8, body: []u8 } {
    const req_hdr = try std.fmt.allocPrint(
        allocator,
        "POST {s} HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: {d}\r\n\r\n",
        .{ path, body.len },
    );

    defer allocator.free(req_hdr);

    try sendAll(sock, req_hdr);
    try sendAll(sock, body);

    var raw: std.ArrayList(u8) = .empty;

    defer raw.deinit(allocator);

    var tmp: [4096]u8 = undefined;
    var header_end: ?usize = null;
    var content_len: usize = 0;

    while (true) {
        if (header_end) |hend| {
            if (raw.items.len >= hend + content_len) break;
        }

        const n = std.c.recv(sock, &tmp, tmp.len, 0);

        if (n < 0) {
            if (posix.errno(n) == .INTR) continue;

            return error.RecvFailed;
        }

        if (n == 0) return error.UnexpectedEof;
        try raw.appendSlice(allocator, tmp[0..@intCast(n)]);

        if (header_end == null) {
            if (std.mem.indexOf(u8, raw.items, "\r\n\r\n")) |idx| {
                const hend = idx + 4;
                header_end = hend;
                const head = raw.items[0..idx];
                const cl_key = "content-length: ";

                if (std.mem.indexOf(u8, head, cl_key)) |cl_pos| {
                    const after = head[cl_pos + cl_key.len ..];
                    const line_end = std.mem.indexOf(u8, after, "\r\n") orelse after.len;
                    content_len = try std.fmt.parseInt(usize, after[0..line_end], 10);
                }
            }
        }
    }

    const hend = header_end.?;
    const first_crlf = std.mem.indexOf(u8, raw.items[0..hend], "\r\n") orelse hend;
    const status_line = try allocator.dupe(u8, raw.items[0..first_crlf]);

    errdefer allocator.free(status_line);

    const resp_body = try allocator.dupe(u8, raw.items[hend .. hend + content_len]);

    return .{ .status_line = status_line, .body = resp_body };
}

fn tcpFrameRoundtrip(allocator: std.mem.Allocator, sock: Sock, payload: []const u8) ![]u8 {
    var hdr: [4]u8 = undefined;

    std.mem.writeInt(u32, &hdr, @intCast(payload.len), .big);

    try sendAll(sock, &hdr);
    try sendAll(sock, payload);

    var rhdr: [4]u8 = undefined;

    try recvExact(sock, &rhdr);

    const rlen = std.mem.readInt(u32, &rhdr, .big);
    const out = try allocator.alloc(u8, rlen);

    errdefer allocator.free(out);

    try recvExact(sock, out);

    return out;
}

fn OverlayHarness(comptime protocol: []const u8) type {
    return struct {
        const Self = @This();

        overlay_cfg: overlay_mod.OverlayConfig,
        control: types.ServerControl = .{},
        ready: ReadyState = .{},
        err: ?anyerror = null,
        thread: std.Thread = undefined,
        fn run(self: *Self) void {
            gateway.serveWithOverlay(
                std.testing.allocator,
                .{
                    .listen = "127.0.0.1:0",
                    .worker_count = 2,
                    .ready_cb = onReady,
                    .ready_ctx = &self.ready,
                    .control = &self.control,
                },
                protocol,
                .pqc_envelope,
                .{ .dispatch = echoAppDispatch },
                self.overlay_cfg,
            ) catch |e| {
                self.err = e;

                self.ready.done.store(true, .release);
            };
        }
        fn start(self: *Self) !void {
            self.thread = try std.Thread.spawn(.{}, run, .{self});

            while (!self.ready.done.load(.acquire)) std.atomic.spinLoopHint();
            if (self.err) |e| return e;
        }
        fn stop(self: *Self) void {
            self.control.requestStop();
            self.thread.join();
        }
    };
}

test "ProtocolOverlay handshake, ML-DSA signature verification, AEAD suites, rekey (sym + KEM), and bounded eviction" {
    const io = std.testing.io;
    const alloc = std.testing.allocator;
    const id_kp65 = pqc.MlDsa65.KeyPair.generate(io);
    const wrong_kp65 = pqc.MlDsa65.KeyPair.generate(io);

    var overlay = try overlay_mod.ProtocolOverlay.init(alloc, .{
        .io = io,
        .sig_alg = .mldsa65,
        .mldsa65_kp = id_kp65,
        .ordered_replay = true,
        .rekey_max_msgs = 1,
        .max_sessions_per_shard = 2,
    }, .{ .dispatch = echoAppDispatch });

    defer overlay.deinit();

    var client = overlay_mod.PqcClient.init(.x25519_mlkem768, .aegis256, true);

    defer client.deinit();

    const ch = try client.buildClientHello(io, alloc);

    defer alloc.free(ch);

    const sh = try overlay.processEnvelope(alloc, ch, null);

    defer alloc.free(sh);

    // Wrong server public key must be rejected!
    var bad_client = overlay_mod.PqcClient.init(.x25519_mlkem768, .aegis256, true);

    defer bad_client.deinit();

    const ch_bad = try bad_client.buildClientHello(io, alloc);

    defer alloc.free(ch_bad);

    try std.testing.expectError(error.InvalidSignature, bad_client.processServerHello(sh, &wrong_kp65.public_key, null));

    const server_pk65 = overlay.serverPublicKey65().?;

    try client.processServerHello(sh, &server_pk65, null);

    // Plaintext rejected when require_encrypted=true
    try std.testing.expectError(error.EncryptionRequired, overlay.processEnvelope(alloc, "GET / HTTP/1.1", null));

    // Encrypted routed message
    const req1 = try client.sealData(alloc, "/echo\nquantum-secret");

    defer alloc.free(req1);

    const resp1_frame = try overlay.processEnvelope(alloc, req1, null);

    defer alloc.free(resp1_frame);

    const res1 = try client.openData(alloc, resp1_frame);

    defer alloc.free(res1.plaintext);

    try std.testing.expectEqualStrings("echo:quantum-secret", res1.plaintext);
    try std.testing.expectEqual(@as(u16, 0), res1.epoch);

    // Replay of req1 fails under ordered mode
    try std.testing.expectError(error.ReplayDetected, overlay.processEnvelope(alloc, req1, null));

    // Tampered fresh frame (valid next seq) fails authentication without advancing server rx_seq
    const req_tamp = try client.sealData(alloc, "/echo\ntamper-me");

    defer alloc.free(req_tamp);

    req_tamp[req_tamp.len - 1] ^= 0x55;

    try std.testing.expectError(error.AuthenticationFailed, overlay.processEnvelope(alloc, req_tamp, null));

    client.session.tx_seq -= 1;

    // Second response hits server rekey_max_msgs=1 -> FLAG_REKEY_SUGGESTED set
    const req2 = try client.sealData(alloc, "msg-2");

    defer alloc.free(req2);

    const resp2_frame = try overlay.processEnvelope(alloc, req2, null);

    defer alloc.free(resp2_frame);

    const res2 = try client.openData(alloc, resp2_frame);

    defer alloc.free(res2.plaintext);

    try std.testing.expectEqualStrings("msg-2", res2.plaintext);
    try std.testing.expect(res2.rekey_suggested);

    // 1) Symmetric forward-secrecy rekey (epoch 0 -> 1)
    const rk_req1 = try client.buildRekeyReq(io, alloc, false);

    defer alloc.free(rk_req1);

    const rk_ack1 = try overlay.processEnvelope(alloc, rk_req1, null);

    defer alloc.free(rk_ack1);

    try client.processRekeyAck(alloc, rk_ack1);
    try std.testing.expectEqual(@as(u16, 1), client.session.epoch);

    const req3 = try client.sealData(alloc, "/echo\nepoch-1-msg");

    defer alloc.free(req3);

    const resp3_frame = try overlay.processEnvelope(alloc, req3, null);

    defer alloc.free(resp3_frame);

    const res3 = try client.openData(alloc, resp3_frame);

    defer alloc.free(res3.plaintext);

    try std.testing.expectEqualStrings("echo:epoch-1-msg", res3.plaintext);
    try std.testing.expectEqual(@as(u16, 1), res3.epoch);

    // 2) Full X25519+ML-KEM-1024 + ML-DSA-87 + AES-256-GCM + PQ-KEM PCS rekey (epoch 0 -> 1)
    const id_kp87 = pqc.MlDsa87.KeyPair.generate(io);

    var ov1024 = try overlay_mod.ProtocolOverlay.init(alloc, .{
        .io = io,
        .sig_alg = .mldsa87,
        .mldsa87_kp = id_kp87,
        .ordered_replay = false,
    }, .{ .dispatch = echoAppDispatch });

    defer ov1024.deinit();

    var cli1024 = overlay_mod.PqcClient.init(.x25519_mlkem1024, .aes256_gcm, false);

    defer cli1024.deinit();

    const ch1024 = try cli1024.buildClientHello(io, alloc);

    defer alloc.free(ch1024);

    const sh1024 = try ov1024.processEnvelope(alloc, ch1024, null);

    defer alloc.free(sh1024);

    try cli1024.processServerHello(sh1024, null, &id_kp87.public_key);

    const rk_kem_req = try cli1024.buildRekeyReq(io, alloc, true);

    defer alloc.free(rk_kem_req);

    const rk_kem_ack = try ov1024.processEnvelope(alloc, rk_kem_req, null);

    defer alloc.free(rk_kem_ack);

    try cli1024.processRekeyAck(alloc, rk_kem_ack);
    try std.testing.expectEqual(@as(u16, 1), cli1024.session.epoch);

    const req1024 = try cli1024.sealData(alloc, "/bad\ntrigger-400");

    defer alloc.free(req1024);

    const resp1024 = try ov1024.processEnvelope(alloc, req1024, null);

    defer alloc.free(resp1024);

    const res1024 = try cli1024.openData(alloc, resp1024);

    defer alloc.free(res1024.plaintext);

    try std.testing.expectEqualStrings("bad-req", res1024.plaintext);

    // 3) Bounded session table eviction with many handshakes (zero leaks)
    for (0..40) |_| {
        var tmp_c = overlay_mod.PqcClient.init(.x25519_mlkem768, .aegis256, false);

        defer tmp_c.deinit();

        const tch = try tmp_c.buildClientHello(io, alloc);

        defer alloc.free(tch);

        const tsh = try overlay.processEnvelope(alloc, tch, null);

        defer alloc.free(tsh);

        try tmp_c.processServerHello(tsh, &server_pk65, null);
    }
}

test "serveWithOverlay E2E over live HTTP/1.1, TCP, and UDP sockets with PQC encryption and rekey" {
    if (comptime is_windows) return error.SkipZigTest;

    const io = std.testing.io;
    const alloc = std.testing.allocator;
    const id_kp = pqc.MlDsa65.KeyPair.generate(io);

    // 1. Live HTTP/1.1 with PQC envelope
    {
        var harness = OverlayHarness("http"){
            .overlay_cfg = .{
                .io = io,
                .sig_alg = .mldsa65,
                .mldsa65_kp = id_kp,
                .ordered_replay = true,
            },
        };

        try harness.start();

        defer harness.stop();

        const sock = try connectTcp(harness.ready.port);
        defer _ = std.c.close(sock);
        // Plaintext HTTP POST must be rejected with 426 + ZPQE alert frame
        const plain_r = try httpPostRoundtrip(alloc, sock, "/echo", "plaintext-bypass");

        defer alloc.free(plain_r.status_line);
        defer alloc.free(plain_r.body);

        try std.testing.expect(std.mem.indexOf(u8, plain_r.status_line, "426") != null);
        try std.testing.expect(overlay_mod.hasEnvelopeMagic(plain_r.body));

        var client = overlay_mod.PqcClient.init(.x25519_mlkem768, .aegis256, true);

        defer client.deinit();

        const ch = try client.buildClientHello(io, alloc);

        defer alloc.free(ch);

        const sh_r = try httpPostRoundtrip(alloc, sock, "/pqc", ch);

        defer alloc.free(sh_r.status_line);
        defer alloc.free(sh_r.body);

        try std.testing.expect(std.mem.indexOf(u8, sh_r.status_line, "200") != null);
        try client.processServerHello(sh_r.body, &id_kp.public_key, null);

        const d1 = try client.sealData(alloc, "/echo\nhttp-over-pqc");

        defer alloc.free(d1);

        const r1 = try httpPostRoundtrip(alloc, sock, "/pqc", d1);

        defer alloc.free(r1.status_line);
        defer alloc.free(r1.body);

        const o1 = try client.openData(alloc, r1.body);

        defer alloc.free(o1.plaintext);

        try std.testing.expectEqualStrings("echo:http-over-pqc", o1.plaintext);

        // Mid-session PQ-KEM rekey over HTTP keep-alive
        const rk_req = try client.buildRekeyReq(io, alloc, true);

        defer alloc.free(rk_req);

        const rk_r = try httpPostRoundtrip(alloc, sock, "/pqc", rk_req);

        defer alloc.free(rk_r.status_line);
        defer alloc.free(rk_r.body);

        try client.processRekeyAck(alloc, rk_r.body);

        const d2 = try client.sealData(alloc, "/echo\nhttp-epoch-1");

        defer alloc.free(d2);

        const r2 = try httpPostRoundtrip(alloc, sock, "/pqc", d2);

        defer alloc.free(r2.status_line);
        defer alloc.free(r2.body);

        const o2 = try client.openData(alloc, r2.body);

        defer alloc.free(o2.plaintext);

        try std.testing.expectEqualStrings("echo:http-epoch-1", o2.plaintext);
        try std.testing.expectEqual(@as(u16, 1), o2.epoch);
    }

    // 2. Live length-prefixed TCP with PQC envelope
    {
        var harness = OverlayHarness("tcp"){
            .overlay_cfg = .{
                .io = io,
                .sig_alg = .mldsa65,
                .mldsa65_kp = id_kp,
                .ordered_replay = true,
            },
        };

        try harness.start();

        defer harness.stop();

        const sock = try connectTcp(harness.ready.port);
        defer _ = std.c.close(sock);
        var client = overlay_mod.PqcClient.init(.x25519_mlkem768, .aes256_gcm, true);

        defer client.deinit();

        const ch = try client.buildClientHello(io, alloc);

        defer alloc.free(ch);

        const sh = try tcpFrameRoundtrip(alloc, sock, ch);

        defer alloc.free(sh);

        try client.processServerHello(sh, &id_kp.public_key, null);

        const d1 = try client.sealData(alloc, "/echo\ntcp-pqc");

        defer alloc.free(d1);

        const r1 = try tcpFrameRoundtrip(alloc, sock, d1);

        defer alloc.free(r1);

        const o1 = try client.openData(alloc, r1);

        defer alloc.free(o1.plaintext);

        try std.testing.expectEqualStrings("echo:tcp-pqc", o1.plaintext);

        const rk_req = try client.buildRekeyReq(io, alloc, false);

        defer alloc.free(rk_req);

        const rk_ack = try tcpFrameRoundtrip(alloc, sock, rk_req);

        defer alloc.free(rk_ack);

        try client.processRekeyAck(alloc, rk_ack);

        const d2 = try client.sealData(alloc, "/echo\ntcp-rekeyed");

        defer alloc.free(d2);

        const r2 = try tcpFrameRoundtrip(alloc, sock, d2);

        defer alloc.free(r2);

        const o2 = try client.openData(alloc, r2);

        defer alloc.free(o2.plaintext);

        try std.testing.expectEqualStrings("echo:tcp-rekeyed", o2.plaintext);
        try std.testing.expectEqual(@as(u16, 1), o2.epoch);
    }

    // 3. Live UDP datagram with full signed PQC envelope (fits within 8192B datagram buffer!)
    {
        var harness = OverlayHarness("udp"){
            .overlay_cfg = .{
                .io = io,
                .sig_alg = .mldsa65,
                .mldsa65_kp = id_kp,
                .ordered_replay = false,
            },
        };

        try harness.start();

        defer harness.stop();

        const sock = std.c.socket(std.c.AF.INET, std.c.SOCK.DGRAM, 0);

        try std.testing.expect(sock >= 0);

        defer _ = std.c.close(sock);
        var tv = std.c.timeval{ .sec = 3, .usec = 0 };
        _ = std.c.setsockopt(sock, std.c.SOL.SOCKET, std.c.SO.RCVTIMEO, std.mem.asBytes(&tv), @sizeOf(std.c.timeval));

        var addr = posix.sockaddr.in{
            .family = std.c.AF.INET,
            .port = std.mem.nativeToBig(u16, harness.ready.port),
            .addr = std.mem.nativeToBig(u32, 0x7f000001),
            .zero = .{ 0, 0, 0, 0, 0, 0, 0, 0 },
        };

        var client = overlay_mod.PqcClient.init(.x25519_mlkem768, .aegis256, false);

        defer client.deinit();

        const ch = try client.buildClientHello(io, alloc);

        defer alloc.free(ch);

        try std.testing.expect(std.c.sendto(sock, ch.ptr, ch.len, 0, @ptrCast(&addr), @sizeOf(posix.sockaddr.in)) >= 0);

        var dgram_buf: [8192]u8 = undefined;
        const sh_n = std.c.recvfrom(sock, &dgram_buf, dgram_buf.len, 0, null, null);

        try std.testing.expect(sh_n > 0);
        try client.processServerHello(dgram_buf[0..@intCast(sh_n)], &id_kp.public_key, null);

        const ud1 = try client.sealData(alloc, "/echo\nudp-pqc-dgram");

        defer alloc.free(ud1);

        try std.testing.expect(std.c.sendto(sock, ud1.ptr, ud1.len, 0, @ptrCast(&addr), @sizeOf(posix.sockaddr.in)) >= 0);

        const ur1_n = std.c.recvfrom(sock, &dgram_buf, dgram_buf.len, 0, null, null);

        try std.testing.expect(ur1_n > 0);

        const uo1 = try client.openData(alloc, dgram_buf[0..@intCast(ur1_n)]);

        defer alloc.free(uo1.plaintext);

        try std.testing.expectEqualStrings("echo:udp-pqc-dgram", uo1.plaintext);
        // Unordered replay check across live UDP socket
        try std.testing.expect(std.c.sendto(sock, ud1.ptr, ud1.len, 0, @ptrCast(&addr), @sizeOf(posix.sockaddr.in)) >= 0);

        const replay_n = std.c.recvfrom(sock, &dgram_buf, dgram_buf.len, 0, null, null);

        try std.testing.expect(replay_n > 0);

        const replay_frame = dgram_buf[0..@intCast(replay_n)];

        try std.testing.expect(overlay_mod.hasEnvelopeMagic(replay_frame));
        try std.testing.expectEqual(@intFromEnum(overlay_mod.FrameType.alert), replay_frame[5]);
    }
}
