const std = @import("std");
const builtin = @import("builtin");
const standard = @import("standard");
const gateway = standard.gateway;
const mqtt_codec = gateway.mqtt_codec;
const mqtt = gateway.mqtt;
const types = gateway.types;
const posix = std.posix;
const is_windows = builtin.os.tag == .windows;
const Sock = if (is_windows) usize else c_int;

const MqttServerReady = struct {
    done: std.atomic.Value(bool) = .init(false),
    port: u16 = 0,
};

fn onMqttReady(ctx: ?*anyopaque, actual_port: u16, _: []const u8, _: usize) void {
    const ready: *MqttServerReady = @ptrCast(@alignCast(ctx.?));
    ready.port = actual_port;

    ready.done.store(true, .release);
}

fn mqttEchoDispatch(
    _: ?*anyopaque,
    _: std.mem.Allocator,
    msg: *const mqtt.PublishMessage,
    res: *mqtt.MqttResponse,
) !void {
    const reply_topic = msg.response_topic orelse msg.topic;

    return res.publish(reply_topic, msg.payload, 0, false, 0);
}

const MqttHarness = struct {
    max_packet_bytes: usize = 262144,
    dispatch: mqtt.MqttDispatchFn = mqttEchoDispatch,
    control: types.ServerControl = .{},
    ready: MqttServerReady = .{},
    err: ?anyerror = null,
    thread: std.Thread = undefined,
    fn run(self: *MqttHarness) void {
        mqtt.serveMqtt(std.testing.allocator, .{
            .listen = "127.0.0.1:0",
            .worker_count = 2,
            .ready_cb = onMqttReady,
            .ready_ctx = &self.ready,
            .control = &self.control,
        }, .{
            .max_packet_bytes = self.max_packet_bytes,
            .dispatch = self.dispatch,
        }) catch |e| {
            self.err = e;

            self.ready.done.store(true, .release);
        };
    }

    fn start(self: *MqttHarness) !void {
        self.thread = try std.Thread.spawn(.{}, run, .{self});

        while (!self.ready.done.load(.acquire)) {
            std.atomic.spinLoopHint();
        }

        if (self.err) |e| return e;
    }

    fn stop(self: *MqttHarness) void {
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

fn recvEof(sock: Sock) !bool {
    var byte: [1]u8 = undefined;

    while (true) {
        const n = std.c.recv(sock, &byte, 1, 0);

        if (n == 0) return true;
        if (n > 0) return false;
        if (posix.errno(n) == .INTR) continue;

        return true;
    }
}

const RecvPacket = struct {
    packet_type: mqtt_codec.PacketType,
    flags: u4,
    body: []u8,
};

fn recvPacket(allocator: std.mem.Allocator, sock: Sock) !RecvPacket {
    var b0: [1]u8 = undefined;

    try recvExact(sock, &b0);

    var var_buf: [4]u8 = undefined;
    var var_len: usize = 0;
    var hdr_buf: [5]u8 = undefined;
    hdr_buf[0] = b0[0];

    while (var_len < 4) {
        try recvExact(sock, var_buf[var_len..][0..1]);

        hdr_buf[1 + var_len] = var_buf[var_len];
        var_len += 1;

        if ((var_buf[var_len - 1] & 0x80) == 0) break;
    }

    const fh = (try mqtt_codec.parseFixedHeader(hdr_buf[0 .. 1 + var_len])) orelse return error.InvalidHeader;
    const body = try allocator.alloc(u8, fh.remaining_len);

    errdefer allocator.free(body);

    if (fh.remaining_len > 0) try recvExact(sock, body);

    return .{
        .packet_type = fh.packet_type,
        .flags = fh.flags,
        .body = body,
    };
}

fn appendUtf8(list: *std.ArrayList(u8), alloc: std.mem.Allocator, s: []const u8) !void {
    var len_buf: [2]u8 = undefined;

    std.mem.writeInt(u16, &len_buf, @intCast(s.len), .big);

    try list.appendSlice(alloc, &len_buf);
    try list.appendSlice(alloc, s);
}

fn appendPacket(list: *std.ArrayList(u8), alloc: std.mem.Allocator, first_byte: u8, body: []const u8) !void {
    var var_buf: [4]u8 = undefined;
    const var_len = try mqtt_codec.encodeVarInt(&var_buf, body.len);

    try list.append(alloc, first_byte);
    try list.appendSlice(alloc, var_buf[0..var_len]);
    try list.appendSlice(alloc, body);
}

fn buildConnect(alloc: std.mem.Allocator, version: mqtt_codec.ProtocolVersion, client_id: []const u8) ![]u8 {
    var body = std.ArrayList(u8).empty;

    defer body.deinit(alloc);

    try appendUtf8(&body, alloc, "MQTT");
    try body.append(alloc, @backingInt(version));
    try body.append(alloc, 0x02);
    try body.appendSlice(alloc, &.{ 0x00, 60 });

    if (version == .v50) {
        // Properties: Session Expiry Interval (0x11 = 10s) + Receive Maximum (0x21 = 32)
        try body.append(alloc, 8);
        try body.append(alloc, 0x11);
        try body.appendSlice(alloc, &.{ 0, 0, 0, 10 });
        try body.append(alloc, 0x21);
        try body.appendSlice(alloc, &.{ 0, 32 });
    }

    try appendUtf8(&body, alloc, client_id);

    var out = std.ArrayList(u8).empty;

    try appendPacket(&out, alloc, 0x10, body.items);

    return out.toOwnedSlice(alloc);
}

fn buildPublish(
    alloc: std.mem.Allocator,
    version: mqtt_codec.ProtocolVersion,
    topic: []const u8,
    qos: u2,
    packet_id: u16,
    response_topic: ?[]const u8,
    payload: []const u8,
) ![]u8 {
    var body = std.ArrayList(u8).empty;

    defer body.deinit(alloc);

    try appendUtf8(&body, alloc, topic);

    if (qos > 0) {
        var pid: [2]u8 = undefined;

        std.mem.writeInt(u16, &pid, packet_id, .big);

        try body.appendSlice(alloc, &pid);
    }

    if (version == .v50) {
        var props = std.ArrayList(u8).empty;

        defer props.deinit(alloc);

        if (response_topic) |rt| {
            try props.append(alloc, 0x08);
            try appendUtf8(&props, alloc, rt);
        }

        var plen: [4]u8 = undefined;
        const plen_bytes = try mqtt_codec.encodeVarInt(&plen, props.items.len);

        try body.appendSlice(alloc, plen[0..plen_bytes]);
        try body.appendSlice(alloc, props.items);
    }

    try body.appendSlice(alloc, payload);

    var out = std.ArrayList(u8).empty;
    const first_byte: u8 = 0x30 | (@as(u8, qos) << 1);

    try appendPacket(&out, alloc, first_byte, body.items);

    return out.toOwnedSlice(alloc);
}

fn buildSubscribe(
    alloc: std.mem.Allocator,
    version: mqtt_codec.ProtocolVersion,
    packet_id: u16,
    filters: []const struct { topic: []const u8, opts: u8 },
) ![]u8 {
    var body = std.ArrayList(u8).empty;

    defer body.deinit(alloc);

    var pid: [2]u8 = undefined;

    std.mem.writeInt(u16, &pid, packet_id, .big);

    try body.appendSlice(alloc, &pid);

    if (version == .v50) try body.append(alloc, 0x00);

    for (filters) |item| {
        try appendUtf8(&body, alloc, item.topic);
        try body.append(alloc, item.opts);
    }

    var out = std.ArrayList(u8).empty;

    try appendPacket(&out, alloc, 0x82, body.items);

    return out.toOwnedSlice(alloc);
}

fn buildUnsubscribe(
    alloc: std.mem.Allocator,
    version: mqtt_codec.ProtocolVersion,
    packet_id: u16,
    topics: []const []const u8,
) ![]u8 {
    var body = std.ArrayList(u8).empty;

    defer body.deinit(alloc);

    var pid: [2]u8 = undefined;

    std.mem.writeInt(u16, &pid, packet_id, .big);

    try body.appendSlice(alloc, &pid);

    if (version == .v50) try body.append(alloc, 0x00);

    for (topics) |t| {
        try appendUtf8(&body, alloc, t);
    }

    var out = std.ArrayList(u8).empty;

    try appendPacket(&out, alloc, 0xA2, body.items);

    return out.toOwnedSlice(alloc);
}

test "mqtt_codec decodes/encodes varints and evaluates wildcard topic filters" {
    var buf: [4]u8 = undefined;

    for ([_]usize{ 0, 127, 128, 16383, 16384, 2_097_151, 268_435_455 }) |v| {
        const n = try mqtt_codec.encodeVarInt(&buf, v);
        const dec = mqtt_codec.decodeVarInt(buf[0..n]);

        try std.testing.expect(dec == .ok);
        try std.testing.expectEqual(v, dec.ok.value);
        try std.testing.expectEqual(n, dec.ok.bytes);
    }

    try std.testing.expectError(error.PacketTooLarge, mqtt_codec.encodeVarInt(&buf, 268_435_456));
    try std.testing.expect(mqtt_codec.decodeVarInt(&.{0x80}) == .incomplete);
    try std.testing.expect(mqtt_codec.decodeVarInt(&.{ 0x80, 0x00 }) == .invalid);
    try std.testing.expect(mqtt_codec.decodeVarInt(&.{ 0xFF, 0xFF, 0xFF, 0x80 }) == .invalid);
    try std.testing.expect(mqtt_codec.topicMatches("sensors/+/temp", "sensors/room1/temp"));
    try std.testing.expect(!mqtt_codec.topicMatches("sensors/+/temp", "sensors/room1/hum"));
    try std.testing.expect(mqtt_codec.topicMatches("sport/tennis/player1/#", "sport/tennis/player1"));
    try std.testing.expect(mqtt_codec.topicMatches("sport/tennis/player1/#", "sport/tennis/player1/ranking/top"));
    try std.testing.expect(mqtt_codec.topicMatches("#", "/leading"));
    try std.testing.expect(mqtt_codec.topicMatches("+/+", "/leading"));
    try std.testing.expect(!mqtt_codec.topicMatches("#", "$SYS/broker/clients"));
    try std.testing.expect(!mqtt_codec.topicMatches("+/monitor/Clients", "$SYS/monitor/Clients"));
    try std.testing.expect(mqtt_codec.topicMatches("$SYS/#", "$SYS/broker/clients"));
    try std.testing.expect(!mqtt_codec.validateTopicFilter("a/#/b"));
    try std.testing.expect(!mqtt_codec.validateTopicFilter("a/b+"));
    try std.testing.expect(!mqtt_codec.validateTopicName("a/+/b"));
}

test "Reactor(MqttHandler) handles MQTT 3.1.1 CONNECT, SUBSCRIBE, PING, QoS 0/1 PUBLISH (64 KB), and UNSUBSCRIBE" {
    if (comptime is_windows) return error.SkipZigTest;

    const alloc = std.testing.allocator;
    var harness = MqttHarness{};

    try harness.start();

    defer harness.stop();

    const sock = try connectLoopback(harness.ready.port);

    defer closeSock(sock);

    const conn_pkt = try buildConnect(alloc, .v311, "zig-mqtt-311");

    defer alloc.free(conn_pkt);

    try sendAll(sock, conn_pkt);

    const connack = try recvPacket(alloc, sock);

    defer alloc.free(connack.body);

    try std.testing.expectEqual(mqtt_codec.PacketType.connack, connack.packet_type);
    try std.testing.expectEqualSlices(u8, &.{ 0x00, 0x00 }, connack.body);

    const sub_pkt = try buildSubscribe(alloc, .v311, 7, &.{
        .{ .topic = "sensors/+/temp", .opts = 2 },
        .{ .topic = "bad/#/filter", .opts = 1 },
    });

    defer alloc.free(sub_pkt);

    try sendAll(sock, sub_pkt);

    const suback = try recvPacket(alloc, sock);

    defer alloc.free(suback.body);

    try std.testing.expectEqual(mqtt_codec.PacketType.suback, suback.packet_type);
    try std.testing.expectEqualSlices(u8, &.{ 0x00, 7, 1, 0x80 }, suback.body);
    try sendAll(sock, &.{ 0xC0, 0x00 });

    const pingresp = try recvPacket(alloc, sock);

    defer alloc.free(pingresp.body);

    try std.testing.expectEqual(mqtt_codec.PacketType.pingresp, pingresp.packet_type);
    try std.testing.expectEqual(@as(usize, 0), pingresp.body.len);

    const big = try alloc.alloc(u8, 65536);

    defer alloc.free(big);
    @memset(big, 'M');

    const p0 = try buildPublish(alloc, .v311, "echo/q0", 0, 0, null, "hello-mqtt");

    defer alloc.free(p0);

    const p1 = try buildPublish(alloc, .v311, "echo/q1", 1, 42, null, big);

    defer alloc.free(p1);

    try sendAll(sock, p0);
    try sendAll(sock, p1);

    const r0 = try recvPacket(alloc, sock);

    defer alloc.free(r0.body);

    try std.testing.expectEqual(mqtt_codec.PacketType.publish, r0.packet_type);

    const parsed0 = try mqtt_codec.parsePublish(.v311, r0.flags, r0.body);

    try std.testing.expectEqualStrings("echo/q0", parsed0.topic);
    try std.testing.expectEqualStrings("hello-mqtt", parsed0.payload);

    const puback = try recvPacket(alloc, sock);

    defer alloc.free(puback.body);

    try std.testing.expectEqual(mqtt_codec.PacketType.puback, puback.packet_type);
    try std.testing.expectEqualSlices(u8, &.{ 0x00, 42 }, puback.body);

    const r1 = try recvPacket(alloc, sock);

    defer alloc.free(r1.body);

    try std.testing.expectEqual(mqtt_codec.PacketType.publish, r1.packet_type);

    const parsed1 = try mqtt_codec.parsePublish(.v311, r1.flags, r1.body);

    try std.testing.expectEqualStrings("echo/q1", parsed1.topic);
    try std.testing.expectEqualSlices(u8, big, parsed1.payload);

    const unsub_pkt = try buildUnsubscribe(alloc, .v311, 9, &.{"sensors/+/temp"});

    defer alloc.free(unsub_pkt);

    try sendAll(sock, unsub_pkt);

    const unsuback = try recvPacket(alloc, sock);

    defer alloc.free(unsuback.body);

    try std.testing.expectEqual(mqtt_codec.PacketType.unsuback, unsuback.packet_type);
    try std.testing.expectEqualSlices(u8, &.{ 0x00, 9 }, unsuback.body);
    try sendAll(sock, &.{ 0xE0, 0x00 });
    try std.testing.expect(try recvEof(sock));
}

test "Reactor(MqttHandler) handles MQTT 5.0 properties, Response Topic routing, and protocol errors" {
    if (comptime is_windows) return error.SkipZigTest;

    const alloc = std.testing.allocator;
    var harness = MqttHarness{};

    try harness.start();

    defer harness.stop();

    const sock = try connectLoopback(harness.ready.port);

    defer closeSock(sock);

    const conn_pkt = try buildConnect(alloc, .v50, "zig-mqtt-50");

    defer alloc.free(conn_pkt);

    try sendAll(sock, conn_pkt);

    const connack = try recvPacket(alloc, sock);

    defer alloc.free(connack.body);

    try std.testing.expectEqual(mqtt_codec.PacketType.connack, connack.packet_type);
    try std.testing.expectEqualSlices(u8, &.{ 0x00, 0x00, 0x00 }, connack.body);

    const pub_pkt = try buildPublish(alloc, .v50, "rpc/req", 1, 100, "rpc/reply", "mqtt5-payload");

    defer alloc.free(pub_pkt);

    try sendAll(sock, pub_pkt);

    const puback = try recvPacket(alloc, sock);

    defer alloc.free(puback.body);

    try std.testing.expectEqual(mqtt_codec.PacketType.puback, puback.packet_type);
    try std.testing.expectEqualSlices(u8, &.{ 0x00, 100 }, puback.body);

    const rep = try recvPacket(alloc, sock);

    defer alloc.free(rep.body);

    try std.testing.expectEqual(mqtt_codec.PacketType.publish, rep.packet_type);

    const parsed_rep = try mqtt_codec.parsePublish(.v50, rep.flags, rep.body);

    try std.testing.expectEqualStrings("rpc/reply", parsed_rep.topic);
    try std.testing.expectEqualStrings("mqtt5-payload", parsed_rep.payload);
    try sendAll(sock, &.{ 0xE0, 0x00 });
    try std.testing.expect(try recvEof(sock));

    // Violation: non-CONNECT before handshake closes immediately.
    const bad_sock = try connectLoopback(harness.ready.port);

    defer closeSock(bad_sock);

    try sendAll(bad_sock, &.{ 0xC0, 0x00 });
    try std.testing.expect(try recvEof(bad_sock));

    // Violation: unsupported protocol level 3 returns CONNACK(0x01) and closes.
    const old_sock = try connectLoopback(harness.ready.port);

    defer closeSock(old_sock);

    try sendAll(old_sock, &.{ 0x10, 12, 0, 4, 'M', 'Q', 'T', 'T', 3, 2, 0, 30, 0, 0 });

    const rej = try recvPacket(alloc, old_sock);

    defer alloc.free(rej.body);

    try std.testing.expectEqual(mqtt_codec.PacketType.connack, rej.packet_type);
    try std.testing.expectEqualSlices(u8, &.{ 0x00, 0x01 }, rej.body);
    try std.testing.expect(try recvEof(old_sock));
}
