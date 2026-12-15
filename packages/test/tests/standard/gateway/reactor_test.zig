const std = @import("std");
const standard = @import("standard");
const gateway = standard.gateway;
const types = gateway.types;
const pool = gateway.pool;
const parse = gateway.http1_parse;
const posix = std.posix;

test "ChunkedConnPool grows across chunks, reuses slots, and frees without leaks" {
    var conn_pool = try pool.ChunkedConnPool.init(std.testing.allocator);

    defer conn_pool.deinit();

    var held: [80]*pool.Conn = undefined;

    for (0..80) |i| {
        const c = conn_pool.alloc() orelse return error.OutOfSlots;

        try std.testing.expect(c.active);

        c.write_buf[0] = @intCast(i & 0xFF);
        held[i] = c;
    }

    try std.testing.expectEqual(@as(usize, 2), conn_pool.chunk_count);

    for (held[0..40]) |c| {
        conn_pool.release(c);

        try std.testing.expect(!c.active);
    }

    for (0..40) |_| {
        const reused = conn_pool.alloc() orelse return error.OutOfSlots;

        try std.testing.expect(reused.active);
    }

    try std.testing.expectEqual(@as(usize, 2), conn_pool.chunk_count);

    var scratch = pool.WorkerScratch.init(std.testing.allocator);

    defer scratch.deinit();

    const tmp = try scratch.allocator().alloc(u8, 4096);

    @memset(tmp, 0xAA);
    scratch.resetRequest();
}

test "ListenAddr.parse supports IPv4, ephemeral ports, IPv6, and rejects malformed hosts" {
    const v4 = try types.ListenAddr.parse("127.0.0.1:8080");

    try std.testing.expectEqual([4]u8{ 127, 0, 0, 1 }, v4.v4.addr);
    try std.testing.expectEqual(@as(u16, 8080), v4.v4.port);

    const eph = try types.ListenAddr.parse("127.0.0.1:0");

    try std.testing.expectEqual(@as(u16, 0), eph.v4.port);

    const v6 = try types.ListenAddr.parse("[::1]:9443");

    try std.testing.expectEqual(@as(u8, 1), v6.v6.addr[15]);
    try std.testing.expectEqual(@as(u16, 9443), v6.v6.port);

    const any6 = try types.ListenAddr.parse("[::]:80");

    try std.testing.expectEqual(@as(u16, 80), any6.v6.port);
    try std.testing.expectError(error.InvalidListenAddress, types.ListenAddr.parse(""));
    try std.testing.expectError(error.InvalidListenAddress, types.ListenAddr.parse("127.0.0.1"));
    try std.testing.expectError(error.InvalidListenAddress, types.ListenAddr.parse("999.0.0.1:80"));
    try std.testing.expectError(error.InvalidListenAddress, types.ListenAddr.parse("[::1]"));
}

test "http1_parse validates methods, versions, headers, Expect, Content-Encoding, and boundaries" {
    const methods = [_]struct { text: []const u8, m: parse.Method }{
        .{ .text = "GET", .m = .GET },
        .{ .text = "HEAD", .m = .HEAD },
        .{ .text = "POST", .m = .POST },
        .{ .text = "PUT", .m = .PUT },
        .{ .text = "DELETE", .m = .DELETE },
        .{ .text = "CONNECT", .m = .CONNECT },
        .{ .text = "OPTIONS", .m = .OPTIONS },
        .{ .text = "TRACE", .m = .TRACE },
        .{ .text = "PATCH", .m = .PATCH },
    };

    for (methods) |item| {
        const wire = try std.fmt.allocPrint(std.testing.allocator, "{s} /items/list?a=1&b=2 HTTP/1.1\r\nHost: local\r\n\r\n", .{item.text});

        defer std.testing.allocator.free(wire);

        const parsed = try parse.parseHead(wire, 4096);

        try std.testing.expectEqual(item.m, parsed.method);
        try std.testing.expectEqualStrings("/items/list", parsed.path);
        try std.testing.expectEqualStrings("a=1&b=2", parsed.query);
        try std.testing.expect(parsed.keep_alive);
    }

    // Allows valid tchar header name + HTAB + non-UTF8 bytes in value
    const legal_hdr = "GET /void HTTP/1.1\r\nHost: local\r\nX-Token_1!: a\xff\tb\r\n\r\n";
    const parsed_legal = try parse.parseHead(legal_hdr, 4096);

    try std.testing.expectEqualStrings("/void", parsed_legal.path);
    try std.testing.expectError(error.Incomplete, parse.parseHead("GET /void HTTP/1.1\r\nHost: local\r\n", 4096));
    try std.testing.expectError(error.HeaderTooLarge, parse.parseHead("GET /void HTTP/1.1\r\nHost: local\r\n\r\n", 16));
    try std.testing.expectError(error.BadRequest, parse.parseHead("BREW /void HTTP/1.1\r\nHost: local\r\n\r\n", 4096));
    try std.testing.expectError(error.BadRequest, parse.parseHead("GET /void HTTP/9.0\r\nHost: local\r\n\r\n", 4096));
    try std.testing.expectError(error.BadRequest, parse.parseHead("GET /void HTTP/1.1\r\nBrokenHeader\r\n\r\n", 4096));
    try std.testing.expectError(error.BadRequest, parse.parseHead("GET /void HTTP/1.1\r\nBad Name: x\r\n\r\n", 4096));
    try std.testing.expectError(error.BadRequest, parse.parseHead("GET /void HTTP/1.1\r\nX-Bad: a\x00b\r\n\r\n", 4096));
    try std.testing.expectError(error.BadRequest, parse.parseHead("POST /x HTTP/1.1\r\nContent-Length: 0\r\nContent-Length: 2\r\n\r\n", 4096));
    try std.testing.expectError(error.BadRequest, parse.parseHead("POST /x HTTP/1.1\r\nContent-Length: 2\r\nTransfer-Encoding: chunked\r\n\r\n", 4096));
    try std.testing.expectError(error.UnsupportedMediaType, parse.parseHead("POST /x HTTP/1.1\r\nContent-Length: 2\r\nContent-Encoding: gzip\r\n\r\n", 4096));
    try std.testing.expectError(error.ExpectationFailed, parse.parseHead("POST /x HTTP/1.1\r\nContent-Length: 2\r\nExpect: something-else\r\n\r\n", 4096));

    const exp = try parse.parseHead("POST /x HTTP/1.1\r\nContent-Length: 2\r\nExpect: 100-CONTINUE\r\n\r\n", 4096);

    try std.testing.expect(exp.expect_continue);
}

test "ChunkedDecoder handles 1-byte fragmentation, extensions, trailers, and enforces limits" {
    const wire = "5;ext=1\r\nHello\r\n6\r\n World\r\n0\r\nX-Trailer: end\r\n\r\nTAIL";
    var dec = parse.ChunkedDecoder{};
    var out: std.ArrayList(u8) = .empty;

    defer out.deinit(std.testing.allocator);

    var total_consumed: usize = 0;

    for (0..wire.len) |i| {
        if (dec.stage == .done) break;

        total_consumed += try dec.feed(std.testing.allocator, wire[i .. i + 1], &out, 128);
    }

    try std.testing.expectEqual(parse.ChunkedDecoder.Stage.done, dec.stage);
    try std.testing.expectEqualStrings("Hello World", out.items);
    try std.testing.expectEqualStrings("TAIL", wire[total_consumed..]);

    var dec_bad = parse.ChunkedDecoder{};
    var out_bad: std.ArrayList(u8) = .empty;

    defer out_bad.deinit(std.testing.allocator);

    try std.testing.expectError(error.InvalidChunk, dec_bad.feed(std.testing.allocator, "NO\r\n42\r\n0\r\n\r\n", &out_bad, 128));

    dec_bad.reset();
    out_bad.clearRetainingCapacity();

    try std.testing.expectError(error.PayloadTooLarge, dec_bad.feed(std.testing.allocator, "81\r\n", &out_bad, 128));
}

const ServerReady = struct {
    done: std.atomic.Value(bool) = .init(false),
    port: u16 = 0,
};

fn onServerReady(ctx: ?*anyopaque, actual_port: u16, _: []const u8, _: usize) void {
    const ready: *ServerReady = @ptrCast(@alignCast(ctx.?));

    ready.port = actual_port;

    ready.done.store(true, .release);
}

fn testDispatch(
    _: ?*anyopaque,
    allocator: std.mem.Allocator,
    req: *const gateway.HttpRequest,
    res: *gateway.HttpResponse,
) !void {
    const json_hdr = [_]gateway.Header{.{ .name = "content-type", .value = "application/json" }};

    if (std.mem.eql(u8, req.path, "/void")) {
        return res.send(200, "OK", &json_hdr, "7");
    }

    if (std.mem.eql(u8, req.path, "/echo")) {
        return res.send(200, "OK", &json_hdr, req.body);
    }

    if (std.mem.eql(u8, req.path, "/large128k")) {
        const buf = try allocator.alloc(u8, 131072);

        for (0..8192) |i| {
            @memcpy(buf[i * 16 ..][0..16], "0123456789abcdef");
        }

        return res.send(200, "OK", &json_hdr, buf);
    }

    return res.send(404, "Not Found", &.{}, "Not Found");
}

const ServerHarness = struct {
    control: types.ServerControl = .{},
    ready: ServerReady = .{},
    err: ?anyerror = null,
    thread: std.Thread = undefined,
    fn run(self: *ServerHarness) void {
        gateway.serveHttp(std.testing.allocator, .{
            .listen = "127.0.0.1:0",
            .worker_count = 2,
            .ready_cb = onServerReady,
            .ready_ctx = &self.ready,
            .control = &self.control,
        }, .{
            .max_header_bytes = 512,
            .max_body_bytes = 65536,
            .dispatch = testDispatch,
        }) catch |e| {
            self.err = e;

            self.ready.done.store(true, .release);
        };
    }

    fn start(self: *ServerHarness) !void {
        self.thread = try std.Thread.spawn(.{}, run, .{self});

        while (!self.ready.done.load(.acquire)) {
            std.atomic.spinLoopHint();
        }

        if (self.err) |e| return e;
    }

    fn stop(self: *ServerHarness) void {
        self.control.requestStop();
        self.thread.join();
    }
};

fn connectLoopback(port: u16) !c_int {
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

fn sendAll(sock: c_int, bytes: []const u8) !void {
    const c = std.c;
    var sent: usize = 0;

    while (sent < bytes.len) {
        const n = c.send(sock, bytes[sent..].ptr, bytes.len - sent, 0);

        if (n > 0) {
            sent += @intCast(n);

            continue;
        }

        if (n < 0 and posix.errno(n) == .INTR) continue;

        return error.SendFailed;
    }
}

fn recvUntilEof(allocator: std.mem.Allocator, sock: c_int) ![]u8 {
    const c = std.c;
    var out: std.ArrayList(u8) = .empty;

    errdefer out.deinit(allocator);

    var buf: [16384]u8 = undefined;

    while (true) {
        const n = c.recv(sock, &buf, buf.len, 0);

        if (n > 0) {
            try out.appendSlice(allocator, buf[0..@intCast(n)]);

            continue;
        }

        if (n == 0) break;
        if (posix.errno(n) == .INTR) continue;

        return error.RecvFailed;
    }

    return out.toOwnedSlice(allocator);
}

fn recvExactPrefix(sock: c_int, buf: []u8, needle: []const u8) !usize {
    const c = std.c;
    var total: usize = 0;

    while (total < buf.len) {
        const n = c.recv(sock, buf[total..].ptr, buf.len - total, 0);

        if (n == 0) break;

        if (n < 0) {
            if (posix.errno(n) == .INTR) continue;

            return error.RecvFailed;
        }

        total += @intCast(n);

        if (std.mem.indexOf(u8, buf[0..total], needle) != null) break;
    }

    return total;
}

test "Reactor(Http1Handler) handles HTTP/1.1 framing, 16x pipelining, 128KB scatter-gather, 64KB POST, Slowloris, and Expect" {
    var harness = ServerHarness{};

    try harness.start();

    defer harness.stop();

    const port = harness.ready.port;
    const c = std.c;

    // 1. 16-way pipelining + HEAD + Content-Length & no Transfer-Encoding
    {
        const sock = try connectLoopback(port);
        defer _ = c.close(sock);
        var req_buf: [16 * 64]u8 = undefined;
        var pos: usize = 0;
        const single = "GET /void HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n";

        for (0..16) |_| {
            @memcpy(req_buf[pos..][0..single.len], single);

            pos += single.len;
        }

        try sendAll(sock, req_buf[0..pos]);
        try sendAll(sock, "HEAD /void HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n");

        const raw = try recvUntilEof(std.testing.allocator, sock);

        defer std.testing.allocator.free(raw);

        const expected_unit = "HTTP/1.1 200 OK\r\ncontent-length: 1\r\ncontent-type: application/json\r\n\r\n7";
        const expected_head = "HTTP/1.1 200 OK\r\nconnection: close\r\ncontent-length: 1\r\ncontent-type: application/json\r\n\r\n";
        var count: usize = 0;
        var scan: usize = 0;

        while (std.mem.indexOfPos(u8, raw, scan, expected_unit)) |idx| {
            count += 1;
            scan = idx + expected_unit.len;
        }

        try std.testing.expectEqual(@as(usize, 16), count);
        try std.testing.expect(std.mem.endsWith(u8, raw, expected_head));
        try std.testing.expect(std.mem.indexOf(u8, raw, "transfer-encoding") == null);
    }

    // 2. 128 KB large GET zero-copy scatter-gather response
    {
        const sock = try connectLoopback(port);
        defer _ = c.close(sock);

        try sendAll(sock, "GET /large128k HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n");

        const raw = try recvUntilEof(std.testing.allocator, sock);

        defer std.testing.allocator.free(raw);

        const hdr_end = std.mem.indexOf(u8, raw, "\r\n\r\n") orelse return error.MissingHeadersLargeGet;
        const body = raw[hdr_end + 4 ..];

        try std.testing.expect(std.mem.indexOf(u8, raw[0..hdr_end], "content-length: 131072") != null);
        try std.testing.expectEqual(@as(usize, 131072), body.len);
        try std.testing.expectEqualStrings("0123456789abcdef", body[0..16]);
        try std.testing.expectEqualStrings("0123456789abcdef", body[131056..131072]);
    }

    // 3. 64 KB large POST dynamic body echo + chunked trailer POST
    {
        const sock = try connectLoopback(port);
        defer _ = c.close(sock);
        const payload = try std.testing.allocator.alloc(u8, 65536);

        defer std.testing.allocator.free(payload);
        @memset(payload, 'Z');

        const hdr = try std.fmt.allocPrint(
            std.testing.allocator,
            "POST /echo HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n",
            .{payload.len},
        );

        defer std.testing.allocator.free(hdr);

        try sendAll(sock, hdr);
        try sendAll(sock, payload);

        const raw = try recvUntilEof(std.testing.allocator, sock);

        defer std.testing.allocator.free(raw);

        const hdr_end = std.mem.indexOf(u8, raw, "\r\n\r\n") orelse return error.MissingHeadersLargePost;

        try std.testing.expectEqualStrings(payload, raw[hdr_end + 4 ..]);
    }

    // 4. Expect: 100-continue live handshake + oversized 413 refusal
    {
        const sock = try connectLoopback(port);
        defer _ = c.close(sock);

        try sendAll(sock, "POST /echo HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 2\r\nExpect: 100-continue\r\n\r\n");

        var interim_buf: [128]u8 = undefined;
        const n_int = try recvExactPrefix(sock, &interim_buf, "\r\n\r\n");

        try std.testing.expectEqualStrings("HTTP/1.1 100 Continue\r\n\r\n", interim_buf[0..n_int]);
        try sendAll(sock, "42");

        var final_buf: [256]u8 = undefined;
        const n_fin = try recvExactPrefix(sock, &final_buf, "\r\n\r\n42");

        try std.testing.expect(std.mem.endsWith(u8, final_buf[0..n_fin], "\r\n\r\n42"));
    }

    {
        const sock = try connectLoopback(port);
        defer _ = c.close(sock);

        try sendAll(sock, "POST /echo HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 70000\r\nExpect: 100-continue\r\n\r\n");

        const raw = try recvUntilEof(std.testing.allocator, sock);

        defer std.testing.allocator.free(raw);

        try std.testing.expect(std.mem.startsWith(u8, raw, "HTTP/1.1 413 Payload Too Large\r\n"));
    }

    // 5. Slowloris partial header held open while concurrent requests finish
    {
        const slow = try connectLoopback(port);
        defer _ = c.close(slow);

        try sendAll(slow, "GET /void HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Slow: ");

        for (0..12) |_| {
            const s = try connectLoopback(port);
            defer _ = c.close(s);

            try sendAll(s, "GET /void HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n");

            const raw = try recvUntilEof(std.testing.allocator, s);

            defer std.testing.allocator.free(raw);

            try std.testing.expect(std.mem.endsWith(u8, raw, "\r\n\r\n7"));
        }
    }

    // 6. Chunked POST + trailers, truncated EOF -> 400, and trailing bytes -> 200 + 400
    {
        const sock = try connectLoopback(port);
        defer _ = c.close(sock);
        try sendAll(sock, "POST /echo HTTP/1.1\r\nHost: 127.0.0.1\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n2\r\n42\r\n0\r\nX-End: 1\r\n\r\n");

        const raw = try recvUntilEof(std.testing.allocator, sock);

        defer std.testing.allocator.free(raw);

        try std.testing.expect(std.mem.endsWith(u8, raw, "\r\n\r\n42"));
    }

    {
        const sock = try connectLoopback(port);
        defer _ = c.close(sock);

        try sendAll(sock, "POST /echo HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 10\r\n\r\n42");

        _ = c.shutdown(sock, c.SHUT.WR);

        const raw = try recvUntilEof(std.testing.allocator, sock);

        defer std.testing.allocator.free(raw);

        try std.testing.expect(std.mem.startsWith(u8, raw, "HTTP/1.1 400 Bad Request\r\n"));
    }

    {
        const sock = try connectLoopback(port);
        defer _ = c.close(sock);

        try sendAll(sock, "GET /void HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\nignored");

        _ = c.shutdown(sock, c.SHUT.WR);

        const raw = try recvUntilEof(std.testing.allocator, sock);

        defer std.testing.allocator.free(raw);

        try std.testing.expect(std.mem.startsWith(u8, raw, "HTTP/1.1 200 OK\r\n"));
        try std.testing.expect(std.mem.indexOf(u8, raw, "HTTP/1.1 400 Bad Request\r\n") != null);
    }
}
