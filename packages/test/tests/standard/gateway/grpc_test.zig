const std = @import("std");
const builtin = @import("builtin");
const standard = @import("standard");
const gateway = standard.gateway;
const h2_hpack = gateway.h2_hpack;
const grpc = gateway.grpc;
const types = gateway.types;
const posix = std.posix;
const is_windows = builtin.os.tag == .windows;
const Sock = if (is_windows) usize else c_int;

const GrpcServerReady = struct {
    done: std.atomic.Value(bool) = .init(false),
    port: u16 = 0,
};

fn onGrpcReady(ctx: ?*anyopaque, actual_port: u16, _: []const u8, _: usize) void {
    const ready: *GrpcServerReady = @ptrCast(@alignCast(ctx.?));

    ready.port = actual_port;

    ready.done.store(true, .release);
}

fn grpcStreamDispatch(
    _: ?*anyopaque,
    _: std.mem.Allocator,
    req: *const grpc.GrpcRequest,
    res: *grpc.GrpcResponse,
) !void {
    if (req.has_message) {
        try res.sendMessage(req.payload);
    }

    if (req.end_stream) {
        try res.finish(.ok, "");
    }
}

const GrpcHarness = struct {
    dispatch: grpc.GrpcDispatchFn = grpcStreamDispatch,
    control: types.ServerControl = .{},
    ready: GrpcServerReady = .{},
    err: ?anyerror = null,
    thread: std.Thread = undefined,
    fn run(self: *GrpcHarness) void {
        grpc.serveGrpc(std.testing.allocator, .{
            .listen = "127.0.0.1:0",
            .worker_count = 2,
            .ready_cb = onGrpcReady,
            .ready_ctx = &self.ready,
            .control = &self.control,
        }, .{
            .dispatch = self.dispatch,
        }) catch |e| {
            self.err = e;

            self.ready.done.store(true, .release);
        };
    }

    fn start(self: *GrpcHarness) !void {
        self.thread = try std.Thread.spawn(.{}, run, .{self});

        while (!self.ready.done.load(.acquire)) {
            std.atomic.spinLoopHint();
        }

        if (self.err) |e| return e;
    }

    fn stop(self: *GrpcHarness) void {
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

const RecvFrame = struct {
    hdr: h2_hpack.FrameHeader,
    payload: []u8,
};

fn recvFrame(alloc: std.mem.Allocator, sock: Sock) !RecvFrame {
    var hdr_buf: [h2_hpack.FRAME_HEADER_LEN]u8 = undefined;

    try recvExact(sock, &hdr_buf);

    const fh = h2_hpack.parseFrameHeader(&hdr_buf).?;
    const payload = try alloc.alloc(u8, fh.length);

    errdefer alloc.free(payload);

    if (fh.length > 0) try recvExact(sock, payload);

    return .{ .hdr = fh, .payload = payload };
}

fn sendFrame(alloc: std.mem.Allocator, sock: Sock, ft: h2_hpack.FrameType, flags: u8, sid: u31, payload: []const u8) !void {
    var hdr: [h2_hpack.FRAME_HEADER_LEN]u8 = undefined;

    h2_hpack.writeFrameHeader(&hdr, ft, flags, sid, @intCast(payload.len));

    const wire = try alloc.alloc(u8, hdr.len + payload.len);

    defer alloc.free(wire);
    @memcpy(wire[0..hdr.len], &hdr);

    if (payload.len > 0) @memcpy(wire[hdr.len..], payload);
    try sendAll(sock, wire);
}

fn buildGrpcPayload(alloc: std.mem.Allocator, msg: []const u8) ![]u8 {
    const out = try alloc.alloc(u8, 5 + msg.len);

    try h2_hpack.writeGrpcFrameHeader(out[0..5], false, msg.len);
    if (msg.len > 0) @memcpy(out[5..], msg);

    return out;
}

fn findHeader(fields: []const h2_hpack.HeaderField, name: []const u8) ?[]const u8 {
    for (fields) |f| {
        if (std.mem.eql(u8, f.name, name)) return f.value;
    }

    return null;
}

test "h2_hpack validates Kraft completeness, RFC 7541 Appendix C vectors, dynamic table eviction, and 5B gRPC frames" {
    const alloc = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(alloc);

    defer arena_state.deinit();

    const scratch = arena_state.allocator();
    // Kraft equality check at runtime as well as comptime.
    var sum: u64 = 1;

    for (h2_hpack.HUFFMAN_CODES) |e| {
        sum += @as(u64, 1) << (30 - e.bits);
    }

    try std.testing.expectEqual(@as(u64, 1) << 30, sum);

    var dyn = h2_hpack.DynamicTable{};

    defer dyn.deinit(alloc);

    // RFC 7541 Appendix C.4.1 -> C.4.2 -> C.4.3
    const c41 = [_]u8{ 0x82, 0x86, 0x84, 0x41, 0x8c, 0xf1, 0xe3, 0xc2, 0xe5, 0xf2, 0x3a, 0x6b, 0xa0, 0xab, 0x90, 0xf4, 0xff };
    var out1 = std.ArrayList(h2_hpack.HeaderField).empty;

    try h2_hpack.decodeHeaderBlock(alloc, scratch, &dyn, &c41, &out1);
    try std.testing.expectEqualStrings("GET", findHeader(out1.items, ":method").?);
    try std.testing.expectEqualStrings("http", findHeader(out1.items, ":scheme").?);
    try std.testing.expectEqualStrings("/", findHeader(out1.items, ":path").?);
    try std.testing.expectEqualStrings("www.example.com", findHeader(out1.items, ":authority").?);

    const c42 = [_]u8{ 0x82, 0x86, 0x84, 0xbe, 0x58, 0x86, 0xa8, 0xeb, 0x10, 0x64, 0x9c, 0xbf };
    var out2 = std.ArrayList(h2_hpack.HeaderField).empty;

    try h2_hpack.decodeHeaderBlock(alloc, scratch, &dyn, &c42, &out2);
    try std.testing.expectEqualStrings("no-cache", findHeader(out2.items, "cache-control").?);

    const c43 = [_]u8{
        0x82, 0x87, 0x85, 0xbf, 0x40, 0x88, 0x25, 0xa8, 0x49, 0xe9, 0x5b, 0xa9, 0x7d, 0x7f,
        0x89, 0x25, 0xa8, 0x49, 0xe9, 0x5b, 0xb8, 0xe8, 0xb4, 0xbf,
    };

    var out3 = std.ArrayList(h2_hpack.HeaderField).empty;

    try h2_hpack.decodeHeaderBlock(alloc, scratch, &dyn, &c43, &out3);
    try std.testing.expectEqualStrings("custom-value", findHeader(out3.items, "custom-key").?);

    // Dynamic table size update evicts entries down to 0 cleanly.
    const size_zero = [_]u8{0x20};
    var out4 = std.ArrayList(h2_hpack.HeaderField).empty;

    try h2_hpack.decodeHeaderBlock(alloc, scratch, &dyn, &size_zero, &out4);
    try std.testing.expectEqual(@as(usize, 0), dyn.size);
    try std.testing.expectEqual(@as(usize, 0), dyn.entries.items.len);
    // Malformed Huffman padding (>7 bits / non-1s) rejected.
    try std.testing.expectError(error.InvalidHuffman, h2_hpack.decodeHuffman(scratch, &.{ 0xf1, 0x00 }));

    // 5B gRPC frame roundtrip + invalid compression bit.
    var gbuf: [8]u8 = undefined;

    try h2_hpack.writeGrpcFrameHeader(gbuf[0..5], false, 3);

    @memcpy(gbuf[5..8], "abc");

    const gf = (try h2_hpack.parseGrpcFrame(&gbuf, 1024)).?;

    try std.testing.expectEqualStrings("abc", gf.payload);

    gbuf[0] = 2;

    try std.testing.expectError(error.InvalidGrpcCompression, h2_hpack.parseGrpcFrame(&gbuf, 1024));
}

test "Reactor(GrpcHandler) handles HTTP/2 SETTINGS, PING, multiplexed 64 KB frames, streaming RPC, and GOAWAY" {
    if (comptime is_windows) return error.SkipZigTest;

    const alloc = std.testing.allocator;
    var harness = GrpcHarness{};

    try harness.start();

    defer harness.stop();

    const sock = try connectLoopback(harness.ready.port);

    defer closeSock(sock);

    try sendAll(sock, h2_hpack.CLIENT_PREFACE);
    try sendFrame(alloc, sock, .settings, 0, 0, &.{});

    // Server sends initial SETTINGS, connection WINDOW_UPDATE, and SETTINGS ACK.
    var seen_settings = false;
    var seen_ack = false;

    while (!seen_settings or !seen_ack) {
        const f = try recvFrame(alloc, sock);

        defer alloc.free(f.payload);

        if (f.hdr.frame_type == .settings) {
            if ((f.hdr.flags & h2_hpack.FLAG_ACK) != 0) seen_ack = true else seen_settings = true;
        }
    }

    // PING -> PING ACK
    const ping_payload = [_]u8{ 1, 2, 3, 4, 5, 6, 7, 8 };

    try sendFrame(alloc, sock, .ping, 0, 0, &ping_payload);

    const pong = try recvFrame(alloc, sock);

    defer alloc.free(pong.payload);

    try std.testing.expectEqual(h2_hpack.FrameType.ping, pong.hdr.frame_type);
    try std.testing.expectEqual(@as(u8, h2_hpack.FLAG_ACK), pong.hdr.flags);
    try std.testing.expectEqualSlices(u8, &ping_payload, pong.payload);

    // Multiplexed streams: stream 1 sends 3 client-streaming frames; stream 3 sends a 64 KB unary payload split into 16 KB chunks.
    // Request headers: POST /grpc.Test/Echo application/grpc
    var hdr_buf: [128]u8 = undefined;
    var pos: usize = 0;

    hdr_buf[pos] = 0x83; // :method POST
    pos += 1;

    try h2_hpack.writeLiteralHeader(&hdr_buf, &pos, 4, ":path", "/Echo");
    try h2_hpack.writeLiteralHeader(&hdr_buf, &pos, 31, "content-type", "application/grpc");
    try sendFrame(alloc, sock, .headers, h2_hpack.FLAG_END_HEADERS, 1, hdr_buf[0..pos]);
    try sendFrame(alloc, sock, .headers, h2_hpack.FLAG_END_HEADERS, 3, hdr_buf[0..pos]);

    const f1a = try buildGrpcPayload(alloc, "one");

    defer alloc.free(f1a);

    const f1b = try buildGrpcPayload(alloc, "two");

    defer alloc.free(f1b);

    const f1c = try buildGrpcPayload(alloc, "three");

    defer alloc.free(f1c);

    const big = try alloc.alloc(u8, 65536);

    defer alloc.free(big);
    @memset(big, 'G');

    const big_grpc = try buildGrpcPayload(alloc, big);

    defer alloc.free(big_grpc);

    // Interleave chunks on stream 1 and stream 3 (each chunk <= 16384B, hitting dyn_read for >8KB chunks).
    try sendFrame(alloc, sock, .data, 0, 1, f1a);

    var offset: usize = 0;

    while (offset < big_grpc.len) {
        const take = @min(big_grpc.len - offset, 16384);
        const is_last = offset + take == big_grpc.len;
        const fl: u8 = if (is_last) h2_hpack.FLAG_END_STREAM else 0;

        try sendFrame(alloc, sock, .data, fl, 3, big_grpc[offset .. offset + take]);

        offset += take;
    }

    try sendFrame(alloc, sock, .data, 0, 1, f1b);
    try sendFrame(alloc, sock, .data, h2_hpack.FLAG_END_STREAM, 1, f1c);

    var s1_data = std.ArrayList(u8).empty;

    defer s1_data.deinit(alloc);

    var s3_data = std.ArrayList(u8).empty;

    defer s3_data.deinit(alloc);

    var s1_done = false;
    var s3_done = false;

    while (!s1_done or !s3_done) {
        const f = try recvFrame(alloc, sock);

        defer alloc.free(f.payload);

        if (f.hdr.stream_id == 1) {
            if (f.hdr.frame_type == .data) {
                try s1_data.appendSlice(alloc, f.payload);
            } else if (f.hdr.frame_type == .headers and (f.hdr.flags & h2_hpack.FLAG_END_STREAM) != 0) {
                s1_done = true;
            }
        } else if (f.hdr.stream_id == 3) {
            if (f.hdr.frame_type == .data) {
                try s3_data.appendSlice(alloc, f.payload);
            } else if (f.hdr.frame_type == .headers and (f.hdr.flags & h2_hpack.FLAG_END_STREAM) != 0) {
                s3_done = true;
            }
        }
    }

    var p_pos: usize = 0;

    for ([_][]const u8{ "one", "two", "three" }) |expected| {
        const parsed = (try h2_hpack.parseGrpcFrame(s1_data.items[p_pos..], 1024)).?;

        try std.testing.expectEqualStrings(expected, parsed.payload);

        p_pos += parsed.total_len;
    }

    try std.testing.expectEqual(s1_data.items.len, p_pos);

    const parsed_big = (try h2_hpack.parseGrpcFrame(s3_data.items, 131072)).?;

    try std.testing.expectEqualSlices(u8, big, parsed_big.payload);
    try std.testing.expectEqual(s3_data.items.len, parsed_big.total_len);
    // GOAWAY closes connection cleanly.
    try sendFrame(alloc, sock, .goaway, 0, 0, &.{ 0, 0, 0, 3, 0, 0, 0, 0 });
}
