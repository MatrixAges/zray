const std = @import("std");
const builtin = @import("builtin");
const standard = @import("standard");
const gateway = standard.gateway;
const pqc = gateway.pqc;
const tls_pqc = gateway.tls_pqc;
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

fn tlsAppDispatch(
    _: ?*anyopaque,
    allocator: std.mem.Allocator,
    req: *const http1.HttpRequest,
    res: *http1.HttpResponse,
) !void {
    if (std.mem.eql(u8, req.path, "/echo")) {
        const out = try std.fmt.allocPrint(allocator, "tls-echo:{s}", .{req.body});

        return res.send(200, "OK", &.{}, out);
    }

    return res.send(200, "OK", &.{}, "hello-pqc-tls13");
}

const TlsHarness = struct {
    tls_cfg: tls_pqc.TlsServerConfig,
    control: types.ServerControl = .{},
    ready: ReadyState = .{},
    err: ?anyerror = null,
    thread: std.Thread = undefined,
    fn run(self: *TlsHarness) void {
        tls_pqc.serveTlsHttp(
            std.testing.allocator,
            .{
                .listen = "127.0.0.1:0",
                .worker_count = 2,
                .ready_cb = onReady,
                .ready_ctx = &self.ready,
                .control = &self.control,
            },
            .{ .dispatch = tlsAppDispatch },
            self.tls_cfg,
        ) catch |e| {
            self.err = e;

            self.ready.done.store(true, .release);
        };
    }
    fn start(self: *TlsHarness) !void {
        self.thread = try std.Thread.spawn(.{}, run, .{self});

        while (!self.ready.done.load(.acquire)) std.atomic.spinLoopHint();
        if (self.err) |e| return e;
    }
    fn stop(self: *TlsHarness) void {
        self.control.requestStop();
        self.thread.join();
    }
};

fn connectTcp(port: u16) !Sock {
    if (comptime is_windows) return error.Unsupported;

    const c = std.c;
    const sock = c.socket(c.AF.INET, c.SOCK.STREAM, 0);

    if (sock < 0) return error.SocketFailed;

    errdefer _ = c.close(sock);
    var tv = c.timeval{ .sec = 3, .usec = 0 };

    _ = c.setsockopt(sock, c.SOL.SOCKET, c.SO.RCVTIMEO, std.mem.asBytes(&tv), @sizeOf(c.timeval));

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
    var off: usize = 0;

    while (off < bytes.len) {
        const n = std.c.send(sock, bytes[off..].ptr, bytes[off..].len, 0);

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

fn readOneTlsRecord(allocator: std.mem.Allocator, sock: Sock) ![]u8 {
    var hdr: [tls_pqc.TLS_RECORD_HEADER_LEN]u8 = undefined;

    try recvExact(sock, &hdr);

    const len = std.mem.readInt(u16, hdr[3..5], .big);
    const full = try allocator.alloc(u8, tls_pqc.TLS_RECORD_HEADER_LEN + len);

    errdefer allocator.free(full);
    @memcpy(full[0..tls_pqc.TLS_RECORD_HEADER_LEN], &hdr);

    try recvExact(sock, full[tls_pqc.TLS_RECORD_HEADER_LEN..]);

    return full;
}

test "TlsPqc in-process RFC 8446 X25519MLKEM768 + ML-DSA-65 handshake for AEGIS-256 and AES-256-GCM" {
    const io = std.testing.io;
    const alloc = std.testing.allocator;
    const kp = pqc.MlDsa65.KeyPair.generate(io);
    const wrong_kp = pqc.MlDsa65.KeyPair.generate(io);

    inline for ([_]tls_pqc.TlsCipherSuite{ .aegis_256_sha512, .aes_256_gcm_sha384 }) |suite| {
        var server = tls_pqc.ServerSession{};

        defer server.zeroize();

        var client = tls_pqc.TlsPqcClient.init(suite);

        defer client.deinit();

        const ch = try client.buildClientHello(io, alloc);

        defer alloc.free(ch);

        const flight = try server.onClientHelloRecord(alloc, io, ch, suite, &kp);

        defer alloc.free(flight);

        // Wrong ML-DSA public key must be rejected!
        var bad_client = tls_pqc.TlsPqcClient.init(suite);

        defer bad_client.deinit();

        const ch2 = try bad_client.buildClientHello(io, alloc);

        defer alloc.free(ch2);

        const flight2 = try blk: {
            var bad_srv = tls_pqc.ServerSession{};

            defer bad_srv.zeroize();

            break :blk bad_srv.onClientHelloRecord(alloc, io, ch2, suite, &kp);
        };

        defer alloc.free(flight2);

        try std.testing.expectError(error.TlsAlertBadCertificate, bad_client.processServerFlight(alloc, flight2, &wrong_kp.public_key));

        const cfin = try client.processServerFlight(alloc, flight, &kp.public_key);

        defer alloc.free(cfin);

        const ev = try server.onEncryptedRecord(alloc, cfin);

        try std.testing.expectEqual(tls_pqc.ServerSession.RecordEvent.established, ev);

        // Encrypted application_data roundtrip
        const rec1 = try client.sealApplicationData(alloc, "GET / HTTP/1.1\r\nHost: local\r\n\r\n");

        defer alloc.free(rec1);

        const dec1 = try server.onEncryptedRecord(alloc, rec1);

        try std.testing.expect(dec1 == .application_data);

        defer alloc.free(dec1.application_data);

        try std.testing.expectEqualStrings("GET / HTTP/1.1\r\nHost: local\r\n\r\n", dec1.application_data);

        // RFC 8446 §7.2 KeyUpdate ratchet with response
        const ku = try client.buildKeyUpdate(alloc, true);

        defer alloc.free(ku);

        const srv_ku = try server.onEncryptedRecord(alloc, ku);

        try std.testing.expect(srv_ku == .key_update_reply);

        defer alloc.free(srv_ku.key_update_reply);

        const cli_ku = try client.openRecord(alloc, srv_ku.key_update_reply);

        alloc.free(cli_ku.plaintext);

        const rec2 = try client.sealApplicationData(alloc, "post-key-update");

        defer alloc.free(rec2);

        const dec2 = try server.onEncryptedRecord(alloc, rec2);

        try std.testing.expect(dec2 == .application_data);

        defer alloc.free(dec2.application_data);

        try std.testing.expectEqualStrings("post-key-update", dec2.application_data);

        const srv_app = try server.sealApplicationData(alloc, "server-post-key-update");

        defer alloc.free(srv_app);

        const cli_app = try client.openRecord(alloc, srv_app);

        defer alloc.free(cli_app.plaintext);

        try std.testing.expectEqualStrings("server-post-key-update", cli_app.plaintext);
    }
}

test "serveTlsHttp live loopback hybrid PQC TLS 1.3 HTTP/1.1 session, KeyUpdate, and plaintext rejection" {
    if (comptime is_windows) return error.SkipZigTest;

    const io = std.testing.io;
    const alloc = std.testing.allocator;
    const kp = pqc.MlDsa65.KeyPair.generate(io);

    var harness = TlsHarness{
        .tls_cfg = .{
            .io = io,
            .preferred_suite = .aegis_256_sha512,
            .mldsa65_kp = kp,
        },
    };

    try harness.start();

    defer harness.stop();
    // 1. Plaintext TCP client must receive TLS fatal alert unexpected_message
    {
        const raw_sock = try connectTcp(harness.ready.port);
        defer _ = std.c.close(raw_sock);

        try sendAll(raw_sock, "GET / HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n");

        var alert_buf: [7]u8 = undefined;

        try recvExact(raw_sock, &alert_buf);
        try std.testing.expectEqualSlices(u8, &tls_pqc.FATAL_UNEXPECTED_MESSAGE, &alert_buf);
    }

    // 2. Hybrid PQC TLS 1.3 client over live TCP socket
    {
        const sock = try connectTcp(harness.ready.port);
        defer _ = std.c.close(sock);
        var client = tls_pqc.TlsPqcClient.init(.aegis_256_sha512);

        defer client.deinit();

        const ch = try client.buildClientHello(io, alloc);

        defer alloc.free(ch);

        try sendAll(sock, ch);

        const sh_rec = try readOneTlsRecord(alloc, sock);

        defer alloc.free(sh_rec);

        const hs_rec = try readOneTlsRecord(alloc, sock);

        defer alloc.free(hs_rec);

        const flight = try alloc.alloc(u8, sh_rec.len + hs_rec.len);

        defer alloc.free(flight);
        @memcpy(flight[0..sh_rec.len], sh_rec);
        @memcpy(flight[sh_rec.len..], hs_rec);

        const cfin = try client.processServerFlight(alloc, flight, &kp.public_key);

        defer alloc.free(cfin);

        try sendAll(sock, cfin);

        // Request 1 over hybrid TLS
        const req1 = try client.sealApplicationData(alloc, "POST /echo HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 5\r\n\r\nquant");

        defer alloc.free(req1);

        try sendAll(sock, req1);

        const resp1_rec = try readOneTlsRecord(alloc, sock);

        defer alloc.free(resp1_rec);

        const resp1 = try client.openRecord(alloc, resp1_rec);

        defer alloc.free(resp1.plaintext);

        try std.testing.expect(std.mem.endsWith(u8, resp1.plaintext, "tls-echo:quant"));

        // Mid-connection RFC 8446 KeyUpdate + Request 2
        const ku_rec = try client.buildKeyUpdate(alloc, true);

        defer alloc.free(ku_rec);

        try sendAll(sock, ku_rec);

        const ku_ack = try readOneTlsRecord(alloc, sock);

        defer alloc.free(ku_ack);

        const ku_dec = try client.openRecord(alloc, ku_ack);

        alloc.free(ku_dec.plaintext);

        const req2 = try client.sealApplicationData(alloc, "GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n");

        defer alloc.free(req2);

        try sendAll(sock, req2);

        const resp2_rec = try readOneTlsRecord(alloc, sock);

        defer alloc.free(resp2_rec);

        const resp2 = try client.openRecord(alloc, resp2_rec);

        defer alloc.free(resp2.plaintext);

        try std.testing.expect(std.mem.endsWith(u8, resp2.plaintext, "hello-pqc-tls13"));
    }
}
