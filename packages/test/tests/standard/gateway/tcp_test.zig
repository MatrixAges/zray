const std = @import("std");
const builtin = @import("builtin");
const standard = @import("standard");
const gateway = standard.gateway;
const tcp = gateway.tcp;
const types = gateway.types;
const posix = std.posix;
const is_windows = builtin.os.tag == .windows;
const Sock = if (is_windows) usize else c_int;

const TcpServerReady = struct {
    done: std.atomic.Value(bool) = .init(false),
    port: u16 = 0,
};

fn onTcpReady(ctx: ?*anyopaque, actual_port: u16, _: []const u8, _: usize) void {
    const ready: *TcpServerReady = @ptrCast(@alignCast(ctx.?));

    ready.port = actual_port;

    ready.done.store(true, .release);
}

fn rawEchoDispatch(_: ?*anyopaque, _: std.mem.Allocator, chunk: *const tcp.TcpChunk, res: *tcp.TcpResponse) !void {
    return res.sendRaw(chunk.payload);
}

fn lenEchoDispatch(_: ?*anyopaque, _: std.mem.Allocator, chunk: *const tcp.TcpChunk, res: *tcp.TcpResponse) !void {
    return res.sendLengthPrefixed(chunk.payload);
}

fn delimEchoDispatch(_: ?*anyopaque, _: std.mem.Allocator, chunk: *const tcp.TcpChunk, res: *tcp.TcpResponse) !void {
    return res.sendDelimited(chunk.payload, '\n');
}

const TcpHarness = struct {
    framing: tcp.Framing,
    max_frame_bytes: usize = 131072,
    dispatch: tcp.TcpDispatchFn,
    control: types.ServerControl = .{},
    ready: TcpServerReady = .{},
    err: ?anyerror = null,
    thread: std.Thread = undefined,
    fn run(self: *TcpHarness) void {
        tcp.serveTcp(std.testing.allocator, .{
            .listen = "127.0.0.1:0",
            .worker_count = 2,
            .ready_cb = onTcpReady,
            .ready_ctx = &self.ready,
            .control = &self.control,
        }, .{
            .framing = self.framing,
            .max_frame_bytes = self.max_frame_bytes,
            .dispatch = self.dispatch,
        }) catch |e| {
            self.err = e;

            self.ready.done.store(true, .release);
        };
    }
    fn start(self: *TcpHarness) !void {
        self.thread = try std.Thread.spawn(.{}, run, .{self});

        while (!self.ready.done.load(.acquire)) {
            std.atomic.spinLoopHint();
        }

        if (self.err) |e| return e;
    }
    fn stop(self: *TcpHarness) void {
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
    if (comptime is_windows) return error.Unsupported;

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

fn sendLenFrame(sock: Sock, payload: []const u8) !void {
    var hdr: [4]u8 = undefined;

    std.mem.writeInt(u32, &hdr, @intCast(payload.len), .big);

    try sendAll(sock, &hdr);
    if (payload.len > 0) try sendAll(sock, payload);
}

fn recvLenFrame(allocator: std.mem.Allocator, sock: Sock) ![]u8 {
    var hdr: [4]u8 = undefined;

    try recvExact(sock, &hdr);

    const plen = std.mem.readInt(u32, &hdr, .big);
    const out = try allocator.alloc(u8, plen);

    errdefer allocator.free(out);

    if (plen > 0) try recvExact(sock, out);

    return out;
}

test "Reactor(TcpHandler) handles raw streaming echo including 64 KB transfers" {
    if (comptime is_windows) return error.SkipZigTest;

    var harness = TcpHarness{ .framing = .raw, .dispatch = rawEchoDispatch };

    try harness.start();

    defer harness.stop();

    const sock = try connectLoopback(harness.ready.port);

    defer closeSock(sock);

    const payload = try std.testing.allocator.alloc(u8, 65536);

    defer std.testing.allocator.free(payload);

    for (payload, 0..) |*b, i| b.* = @intCast((i * 7) & 0xFF);
    try sendAll(sock, payload);

    const reply = try std.testing.allocator.alloc(u8, 65536);

    defer std.testing.allocator.free(reply);

    try recvExact(sock, reply);
    try std.testing.expectEqualSlices(u8, payload, reply);
}

test "Reactor(TcpHandler) length_prefixed_u32 handles pipelining, 1B fragmentation, 64KB, limits, and concurrency" {
    if (comptime is_windows) return error.SkipZigTest;

    var harness = TcpHarness{ .framing = .length_prefixed_u32, .max_frame_bytes = 65536, .dispatch = lenEchoDispatch };

    try harness.start();

    defer harness.stop();

    const port = harness.ready.port;

    // 1. 16-way pipelined length-prefixed frames in one send
    {
        const sock = try connectLoopback(port);

        defer closeSock(sock);

        var batch: [16 * 8]u8 = undefined;

        for (0..16) |i| {
            std.mem.writeInt(u32, batch[i * 8 ..][0..4], 4, .big);
            @memcpy(batch[i * 8 + 4 ..][0..4], "ping");
        }

        try sendAll(sock, &batch);

        for (0..16) |_| {
            const f = try recvLenFrame(std.testing.allocator, sock);

            defer std.testing.allocator.free(f);

            try std.testing.expectEqualStrings("ping", f);
        }
    }

    // 2. Fragmented 1-byte header + payload writes
    {
        const sock = try connectLoopback(port);

        defer closeSock(sock);

        const wire = "\x00\x00\x00\x05hello";

        for (0..wire.len) |i| try sendAll(sock, wire[i .. i + 1]);

        const f = try recvLenFrame(std.testing.allocator, sock);

        defer std.testing.allocator.free(f);

        try std.testing.expectEqualStrings("hello", f);
    }

    // 3. 64 KB large frame (> read_buf)
    {
        const sock = try connectLoopback(port);

        defer closeSock(sock);

        const big = try std.testing.allocator.alloc(u8, 65536);

        defer std.testing.allocator.free(big);
        @memset(big, 0x5A);

        try sendLenFrame(sock, big);

        const got = try recvLenFrame(std.testing.allocator, sock);

        defer std.testing.allocator.free(got);

        try std.testing.expectEqualSlices(u8, big, got);
    }

    // 4. Oversized frame disconnects cleanly
    {
        const sock = try connectLoopback(port);

        defer closeSock(sock);

        var hdr: [4]u8 = undefined;

        std.mem.writeInt(u32, &hdr, 65537, .big);

        try sendAll(sock, &hdr);

        var tmp: [16]u8 = undefined;
        const n = std.c.recv(sock, &tmp, tmp.len, 0);

        try std.testing.expectEqual(@as(isize, 0), n);
    }

    // 5. 64 concurrent connections
    {
        var conns: [64]Sock = undefined;
        var opened: usize = 0;

        defer {
            for (conns[0..opened]) |s| closeSock(s);
        }

        for (0..64) |i| {
            conns[i] = try connectLoopback(port);
            opened += 1;

            try sendLenFrame(conns[i], "slot");
        }

        for (conns) |s| {
            const f = try recvLenFrame(std.testing.allocator, s);

            defer std.testing.allocator.free(f);

            try std.testing.expectEqualStrings("slot", f);
        }
    }
}

test "Reactor(TcpHandler) delimiter handles pipelined and partial newline frames" {
    if (comptime is_windows) return error.SkipZigTest;

    var harness = TcpHarness{ .framing = .{ .delimiter = '\n' }, .dispatch = delimEchoDispatch };

    try harness.start();

    defer harness.stop();

    const sock = try connectLoopback(harness.ready.port);

    defer closeSock(sock);

    try sendAll(sock, "alpha\nbeta\ngam");
    try sendAll(sock, "ma\n");

    const expected = "alpha\nbeta\ngamma\n";
    var buf: [expected.len]u8 = undefined;

    try recvExact(sock, &buf);
    try std.testing.expectEqualStrings(expected, &buf);
}
