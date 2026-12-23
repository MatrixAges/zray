const std = @import("std");
const builtin = @import("builtin");
const standard = @import("standard");
const gateway = standard.gateway;
const types = gateway.types;
const pool = gateway.pool;
const parse = gateway.http1_parse;
const posix = std.posix;
const is_windows = builtin.os.tag == .windows;
const Sock = if (is_windows) usize else c_int;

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

    if (std.mem.eql(u8, req.path, "/large20k-scratch")) {
        const buf = try allocator.alloc(u8, 20480);

        for (0..1280) |i| {
            @memcpy(buf[i * 16 ..][0..16], "fedcba9876543210");
        }

        return res.respond(.ok, buf, &json_hdr);
    }

    if (std.mem.eql(u8, req.path, "/method-not-allowed")) {
        const allow_hdr = [_]gateway.Header{.{ .name = "allow", .value = "GET, POST" }};

        return res.respond(.method_not_allowed, "method not allowed", &allow_hdr);
    }

    if (std.mem.eql(u8, req.path, "/unavail")) {
        return res.respond(.service_unavailable, "service unavailable", &.{});
    }

    if (std.mem.eql(u8, req.path, "/silent-close")) {
        res.closeAfterSend();

        return;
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

const win_net = if (is_windows) struct {
    const AF_INET: i32 = 2;
    const SOCK_STREAM: i32 = 1;
    const INVALID_SOCKET: usize = ~@as(usize, 0);
    const SD_SEND: i32 = 1;

    const SockAddrIn = extern struct {
        sin_family: i16,
        sin_port: u16,
        sin_addr: u32,
        sin_zero: [8]u8 = @splat(0),
    };

    extern "ws2_32" fn WSAStartup(wVersionRequested: u16, lpWSAData: *anyopaque) callconv(.winapi) i32;
    extern "ws2_32" fn socket(af: i32, kind: i32, protocol: i32) callconv(.winapi) usize;
    extern "ws2_32" fn connect(s: usize, name: *const anyopaque, namelen: i32) callconv(.winapi) i32;
    extern "ws2_32" fn send(s: usize, buf: [*]const u8, len: i32, flags: i32) callconv(.winapi) i32;
    extern "ws2_32" fn recv(s: usize, buf: [*]u8, len: i32, flags: i32) callconv(.winapi) i32;
    extern "ws2_32" fn closesocket(s: usize) callconv(.winapi) i32;
    extern "ws2_32" fn shutdown(s: usize, how: i32) callconv(.winapi) i32;
} else struct {};

var wsa_initialized: std.atomic.Value(bool) = .init(false);

fn ensureWsa() !void {
    if (!is_windows) return;
    if (wsa_initialized.load(.acquire)) return;

    var data: [512]u8 align(8) = undefined;

    if (win_net.WSAStartup(0x0202, &data) != 0) return error.WsaStartupFailed;

    wsa_initialized.store(true, .release);
}

fn closeSock(sock: Sock) void {
    if (comptime is_windows) {
        _ = win_net.closesocket(sock);
    } else {
        _ = std.c.close(sock);
    }
}

fn shutdownWrite(sock: Sock) void {
    if (comptime is_windows) {
        _ = win_net.shutdown(sock, win_net.SD_SEND);
    } else {
        _ = std.c.shutdown(sock, std.c.SHUT.WR);
    }
}

fn connectLoopback(port: u16) !Sock {
    if (comptime is_windows) {
        try ensureWsa();

        const sock = win_net.socket(win_net.AF_INET, win_net.SOCK_STREAM, 0);

        if (sock == win_net.INVALID_SOCKET) return error.SocketFailed;

        errdefer closeSock(sock);

        const addr = win_net.SockAddrIn{
            .sin_family = win_net.AF_INET,
            .sin_port = std.mem.nativeToBig(u16, port),
            .sin_addr = std.mem.nativeToBig(u32, 0x7f000001),
        };

        if (win_net.connect(sock, &addr, @sizeOf(win_net.SockAddrIn)) != 0) {
            return error.ConnectFailed;
        }

        return sock;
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

fn sockSend(sock: Sock, slice: []const u8) isize {
    if (comptime is_windows) {
        return @intCast(win_net.send(sock, slice.ptr, @intCast(slice.len), 0));
    }

    return std.c.send(sock, slice.ptr, slice.len, 0);
}

fn sockRecv(sock: Sock, slice: []u8) isize {
    if (comptime is_windows) {
        return @intCast(win_net.recv(sock, slice.ptr, @intCast(slice.len), 0));
    }

    return std.c.recv(sock, slice.ptr, slice.len, 0);
}

fn sendAll(sock: Sock, bytes: []const u8) !void {
    var sent: usize = 0;

    while (sent < bytes.len) {
        const n = sockSend(sock, bytes[sent..]);

        if (n > 0) {
            sent += @intCast(n);

            continue;
        }

        if (!is_windows and n < 0 and posix.errno(n) == .INTR) continue;

        return error.SendFailed;
    }
}

fn recvUntilEof(allocator: std.mem.Allocator, sock: Sock) ![]u8 {
    var out: std.ArrayList(u8) = .empty;

    errdefer out.deinit(allocator);

    var buf: [16384]u8 = undefined;

    while (true) {
        const n = sockRecv(sock, &buf);

        if (n > 0) {
            try out.appendSlice(allocator, buf[0..@intCast(n)]);

            continue;
        }

        if (n == 0) break;
        if (!is_windows and posix.errno(n) == .INTR) continue;

        return error.RecvFailed;
    }

    return out.toOwnedSlice(allocator);
}

fn recvExactPrefix(sock: Sock, buf: []u8, needle: []const u8) !usize {
    var total: usize = 0;

    while (total < buf.len) {
        const n = sockRecv(sock, buf[total..]);

        if (n == 0) break;

        if (n < 0) {
            if (!is_windows and posix.errno(n) == .INTR) continue;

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

    // 1. 16-way pipelining + HEAD + Content-Length & no Transfer-Encoding
    {
        const sock = try connectLoopback(port);

        defer closeSock(sock);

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

        defer closeSock(sock);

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

        defer closeSock(sock);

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

        defer closeSock(sock);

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

        defer closeSock(sock);

        try sendAll(sock, "POST /echo HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 70000\r\nExpect: 100-continue\r\n\r\n");

        const raw = try recvUntilEof(std.testing.allocator, sock);

        defer std.testing.allocator.free(raw);

        try std.testing.expect(std.mem.startsWith(u8, raw, "HTTP/1.1 413 Payload Too Large\r\n"));
    }

    // 5. Slowloris partial header held open while concurrent requests finish
    {
        const slow = try connectLoopback(port);

        defer closeSock(slow);

        try sendAll(slow, "GET /void HTTP/1.1\r\nHost: 127.0.0.1\r\nX-Slow: ");

        for (0..12) |_| {
            const s = try connectLoopback(port);

            defer closeSock(s);

            try sendAll(s, "GET /void HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n");

            const raw = try recvUntilEof(std.testing.allocator, s);

            defer std.testing.allocator.free(raw);

            try std.testing.expect(std.mem.endsWith(u8, raw, "\r\n\r\n7"));
        }
    }

    // 6. Chunked POST + trailers, truncated EOF -> 400, and trailing bytes -> 200 + 400
    {
        const sock = try connectLoopback(port);

        defer closeSock(sock);

        try sendAll(sock, "POST /echo HTTP/1.1\r\nHost: 127.0.0.1\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n2\r\n42\r\n0\r\nX-End: 1\r\n\r\n");

        const raw = try recvUntilEof(std.testing.allocator, sock);

        defer std.testing.allocator.free(raw);

        try std.testing.expect(std.mem.endsWith(u8, raw, "\r\n\r\n42"));
    }

    {
        const sock = try connectLoopback(port);

        defer closeSock(sock);

        try sendAll(sock, "POST /echo HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 10\r\n\r\n42");

        shutdownWrite(sock);

        const raw = try recvUntilEof(std.testing.allocator, sock);

        defer std.testing.allocator.free(raw);

        try std.testing.expect(std.mem.startsWith(u8, raw, "HTTP/1.1 400 Bad Request\r\n"));
    }

    {
        const sock = try connectLoopback(port);

        defer closeSock(sock);

        try sendAll(sock, "GET /void HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\nignored");

        shutdownWrite(sock);

        const raw = try recvUntilEof(std.testing.allocator, sock);

        defer std.testing.allocator.free(raw);

        try std.testing.expect(std.mem.startsWith(u8, raw, "HTTP/1.1 200 OK\r\n"));
        try std.testing.expect(std.mem.indexOf(u8, raw, "HTTP/1.1 400 Bad Request\r\n") != null);
    }

    {
        const sock = try connectLoopback(port);

        defer closeSock(sock);

        try sendAll(sock, "GET /void HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\nignored");

        var first_buf: [256]u8 = undefined;
        const n_first = try recvExactPrefix(sock, &first_buf, "\r\n\r\n7");

        try std.testing.expect(std.mem.startsWith(u8, first_buf[0..n_first], "HTTP/1.1 200 OK\r\n"));

        shutdownWrite(sock);

        const tail = try recvUntilEof(std.testing.allocator, sock);

        defer std.testing.allocator.free(tail);

        try std.testing.expect(std.mem.indexOf(u8, tail, "HTTP/1.1 400 Bad Request\r\n") != null);
    }

    // 7. HttpResponse.respond keep-alive vs close semantics, closeAfterSend, and 20 KB scratch response
    {
        const sock = try connectLoopback(port);

        defer closeSock(sock);

        try sendAll(sock, "GET /large20k-scratch HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n");

        var head_buf: [2048]u8 = undefined;
        const n_head = try recvExactPrefix(sock, &head_buf, "fedcba9876543210");

        try std.testing.expect(std.mem.startsWith(u8, head_buf[0..n_head], "HTTP/1.1 200 OK\r\n"));

        const hdr_end = std.mem.indexOf(u8, head_buf[0..n_head], "\r\n\r\n") orelse return error.MissingHeadersScratch;
        var got_len = n_head - (hdr_end + 4);
        var tmp: [32768]u8 = undefined;

        while (got_len < 20480) {
            const nr = sockRecv(sock, &tmp);

            if (nr > 0) got_len += @intCast(nr) else break;
        }

        try std.testing.expectEqual(@as(usize, 20480), got_len);

        // Same keep-alive socket still accepts 405, followed by 503 which closes the socket
        try sendAll(sock, "PUT /method-not-allowed HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n");

        var mna_buf: [512]u8 = undefined;
        const n_mna = try recvExactPrefix(sock, &mna_buf, "method not allowed");

        try std.testing.expect(std.mem.indexOf(u8, mna_buf[0..n_mna], "405 Method Not Allowed") != null);
        try std.testing.expect(std.mem.indexOf(u8, mna_buf[0..n_mna], "allow: GET, POST") != null);
        try sendAll(sock, "GET /unavail HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n");

        const raw_unavail = try recvUntilEof(std.testing.allocator, sock);

        defer std.testing.allocator.free(raw_unavail);

        try std.testing.expect(std.mem.startsWith(u8, raw_unavail, "HTTP/1.1 503 Service Unavailable\r\n"));
        try std.testing.expect(std.mem.indexOf(u8, raw_unavail, "connection: close") != null);
    }

    {
        const sock = try connectLoopback(port);

        defer closeSock(sock);

        try sendAll(sock, "GET /silent-close HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n");

        const raw = try recvUntilEof(std.testing.allocator, sock);

        defer std.testing.allocator.free(raw);

        try std.testing.expectEqual(@as(usize, 0), raw.len);
    }
}

test "LimitedAllocator enforces quota and restores usage on shrink and free" {
    var backing_buf: [128]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&backing_buf);
    var fba_limited = pool.LimitedAllocator.init(fba.allocator(), 64);
    const fba_alloc = fba_limited.allocator();
    const x = try fba_alloc.alloc(u8, 40);
    var y = try fba_alloc.alloc(u8, 24);

    try std.testing.expectEqual(@as(usize, 64), fba_limited.used);
    try std.testing.expect(fba_alloc.resize(y, 16));
    try std.testing.expectEqual(@as(usize, 56), fba_limited.used);

    y = y[0..16];

    fba_alloc.free(y);
    fba_alloc.free(x);

    try std.testing.expectEqual(@as(usize, 0), fba_limited.used);

    var limited = pool.LimitedAllocator.init(std.testing.allocator, 64);
    const alloc = limited.allocator();
    const a = try alloc.alloc(u8, 40);

    defer alloc.free(a);

    try std.testing.expectEqual(@as(usize, 40), limited.used);
    try std.testing.expectError(error.OutOfMemory, alloc.alloc(u8, 32));

    var b = try alloc.alloc(u8, 24);
    var b_freed = false;

    defer if (!b_freed) alloc.free(b);

    try std.testing.expectEqual(@as(usize, 64), limited.used);
    try std.testing.expect(!alloc.resize(a, 48));
    try std.testing.expectError(error.OutOfMemory, alloc.realloc(b, 32));

    alloc.free(b);

    b_freed = true;
    b = try alloc.alloc(u8, 16);
    b_freed = false;

    try std.testing.expectEqual(@as(usize, 56), limited.used);
}

comptime {
    _ = @import("websocket_test.zig");
    _ = @import("tcp_test.zig");
    _ = @import("mqtt_test.zig");
    _ = @import("grpc_test.zig");
    _ = @import("udp_kcp_quic_test.zig");
    _ = @import("pqc_test.zig");
    _ = @import("pqc_overlay_test.zig");
    _ = @import("tls_pqc_test.zig");
}

fn repeatedFields(comptime field: []const u8, comptime count: usize) [field.len * count]u8 {
    var result: [field.len * count]u8 = undefined;

    for (0..count) |i| {
        @memcpy(result[i * field.len ..][0..field.len], field);
    }

    return result;
}

test "parseHead counts fields independently of the byte limit" {
    const head = "GET / HTTP/1.1\r\nHost: local\r\n" ++ comptime &repeatedFields("X: a\r\n", 127);
    const over = head ++ "X: b\r\n\r\n";

    try std.testing.expect(over.len < 4096);

    _ = try parse.parseHead(head ++ "\r\n", 4096);

    try std.testing.expectError(error.HeaderTooLarge, parse.parseHead(over, 4096));
}

test "parseHead rejects controls and spaces in targets and repeated routing or framing fields" {
    inline for (.{ "/a\x01b", "/a\x7fb", "/a b" }) |target| {
        const wire = "GET " ++ target ++ " HTTP/1.1\r\nHost: local\r\n\r\n";

        try std.testing.expectError(error.BadRequest, parse.parseHead(wire, 4096));
    }

    const head = "POST / HTTP/1.1\r\nHost: local\r\n";
    const repeated = "Transfer-Encoding: chunked\r\ntRansfer-Encoding: chunked\r\n";

    try std.testing.expectError(error.BadRequest, parse.parseHead(head ++ "hOst: local\r\n\r\n", 4096));
    try std.testing.expectError(error.BadRequest, parse.parseHead(head ++ repeated ++ "\r\n", 4096));
}

test "ChunkedDecoder bounds cumulative trailer bytes across feeds" {
    const half = comptime &repeatedFields("X: 12345678901\r\n", 256);
    var decoder = parse.ChunkedDecoder{};
    var out: std.ArrayList(u8) = .empty;

    defer out.deinit(std.testing.allocator);

    const first = "0\r\n" ++ half;
    const rest = half ++ "X: more\r\n\r\n";

    try std.testing.expectEqual(first.len, try decoder.feed(std.testing.allocator, first, &out, 16384));
    try std.testing.expectError(error.InvalidChunk, decoder.feed(std.testing.allocator, rest, &out, 16384));
}

test "WebSocket upgrade bounds field count and validates each field before accepting" {
    const upgrade = gateway.ws_codec.parseUpgradeRequest;
    const head = "GET / HTTP/1.1\r\nHost: local\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" ++
        "Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n";

    const full = head ++ comptime &repeatedFields("X: a\r\n", 123);
    _ = try upgrade(full ++ "\r\n", 4096);

    try std.testing.expectError(error.HeaderTooLarge, upgrade(full ++ "X: b\r\n\r\n", 4096));

    inline for (.{ "Bad Name: x", "X@: x", "X: a\x01b", "X: a\x7fb", "hOst: local" }) |field| {
        try std.testing.expectError(error.BadRequest, upgrade(head ++ field ++ "\r\n\r\n", 4096));
    }
}
