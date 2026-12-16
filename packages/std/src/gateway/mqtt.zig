const std = @import("std");
const builtin = @import("builtin");
const types = @import("types.zig");
const pool = @import("pool.zig");
const reactor = @import("reactor.zig");
const http1 = @import("http1.zig");
const mqtt_codec = @import("mqtt_codec.zig");
pub const ProtocolVersion = mqtt_codec.ProtocolVersion;

pub const PublishMessage = struct {
    version: ProtocolVersion,
    topic: []const u8,
    payload: []const u8,
    qos: u2,
    retain: bool,
    dup: bool,
    packet_id: u16,
    response_topic: ?[]const u8,
    client_id: []const u8,
    socket_handle: usize,
    pub fn socketHandle(self: *const PublishMessage) ?std.Io.net.Socket.Handle {
        if (comptime builtin.os.tag == .windows) return null;

        return @intCast(self.socket_handle);
    }
};

pub const MqttResponse = struct {
    conn: *pool.Conn,
    gpa: std.mem.Allocator,
    version: ProtocolVersion,
    pub fn publish(
        self: *MqttResponse,
        topic: []const u8,
        payload: []const u8,
        qos: u2,
        retain: bool,
        packet_id: u16,
    ) !void {
        return http1.queueMqttPublish(self.conn, self.gpa, self.version, qos, retain, topic, packet_id, payload);
    }

    pub fn close(self: *MqttResponse) void {
        self.conn.close_after_write = true;
    }
};

pub const MqttDispatchFn = *const fn (
    user_ctx: ?*anyopaque,
    allocator: std.mem.Allocator,
    msg: *const PublishMessage,
    res: *MqttResponse,
) anyerror!void;

pub const MqttConfig = struct {
    max_packet_bytes: usize = 1048576,
    max_write_backlog_bytes: usize = 16 * 1048576,
    dispatch: ?MqttDispatchFn = null,
    http_dispatch: ?http1.DispatchFn = null,
    user_ctx: ?*anyopaque = null,
};

fn pendingWriteBytes(conn: *const pool.Conn) usize {
    const dyn = if (conn.dyn_write != null) conn.dyn_write_len - conn.dyn_write_sent else 0;
    const hdr = conn.write_len - conn.write_sent;
    const scat = if (conn.scatter_body) |sb| sb.len - conn.scatter_sent else 0;

    return dyn + hdr + scat;
}

pub const MqttHandler = struct {
    pub const Context = MqttConfig;

    pub const ConnState = struct {
        connected: bool = false,
        version: ProtocolVersion = .v311,
        keep_alive: u16 = 0,
        client_id_len: u8 = 0,
        client_id_buf: [64]u8 = undefined,
        sub_count: u16 = 0,
        large_type: mqtt_codec.PacketType = .publish,
        large_flags: u4 = 0,
        large_header_len: u8 = 0,
    };

    pub fn onAccept(_: Context, _: *pool.Conn, state: *ConnState) void {
        state.* = .{};
    }
    pub fn onClose(_: Context, _: std.mem.Allocator, _: *pool.Conn, state: *ConnState) void {
        state.* = .{};
    }
    pub fn onWrite(
        _: Context,
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        _: *ConnState,
        bytes_written: usize,
        _: *pool.WorkerScratch,
    ) types.WriteAction {
        conn.advanceWrite(gpa, bytes_written);

        if (conn.hasPendingWrite()) return .continue_write;
        if (conn.close_after_write or conn.peer_eof) return .close_now;

        return .need_read;
    }

    pub fn onRead(
        ctx: Context,
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        state: *ConnState,
        bytes_read: usize,
        scratch: *pool.WorkerScratch,
        is_fixed_buf: bool,
    ) types.ReadAction {
        if (bytes_read == 0) {
            conn.peer_eof = true;

            if (conn.hasPendingWrite()) return .send_ready;

            return .close_now;
        }

        if (conn.dyn_read != null) {
            if (is_fixed_buf) {
                const avail = conn.dyn_read_need - conn.dyn_read_len;
                const take = @min(bytes_read, avail);

                @memcpy(conn.dyn_read.?[conn.dyn_read_len..][0..take], conn.read_buf[0..take]);

                conn.dyn_read_len += take;

                if (bytes_read > take) {
                    const rem = bytes_read - take;

                    std.mem.copyForwards(u8, conn.read_buf[0..rem], conn.read_buf[take..bytes_read]);

                    conn.read_len = rem;
                }
            } else {
                conn.dyn_read_len += bytes_read;
            }

            if (conn.dyn_read_len >= conn.dyn_read_need) {
                finishLargePacket(ctx, gpa, conn, state, scratch);
            }
        } else {
            conn.read_len += bytes_read;

            processBuffered(ctx, gpa, conn, state, scratch);
        }

        if (pendingWriteBytes(conn) > ctx.max_write_backlog_bytes) {
            conn.close_after_write = true;
        }

        if (conn.hasPendingWrite()) return .send_ready;
        if (conn.close_after_write or conn.peer_eof) return .close_now;
        if (conn.dyn_read == null and conn.read_len >= conn.read_buf.len) return .close_now;

        return .need_more_read;
    }
    fn finishLargePacket(
        ctx: Context,
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        state: *ConnState,
        scratch: *pool.WorkerScratch,
    ) void {
        const dr = conn.dyn_read orelse return;
        const hdr_len: usize = state.large_header_len;

        if (hdr_len <= dr.len) {
            handlePacket(ctx, gpa, conn, state, scratch, state.large_type, state.large_flags, dr[hdr_len..]);
        } else {
            conn.close_after_write = true;
        }

        gpa.free(dr);

        conn.dyn_read = null;
        conn.dyn_read_len = 0;
        conn.dyn_read_need = 0;

        if (!conn.close_after_write and conn.read_len > 0) {
            processBuffered(ctx, gpa, conn, state, scratch);
        }
    }

    fn processBuffered(
        ctx: Context,
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        state: *ConnState,
        scratch: *pool.WorkerScratch,
    ) void {
        while (conn.read_len > 0 and !conn.close_after_write) {
            const fh = (mqtt_codec.parseFixedHeader(conn.read_buf[0..conn.read_len]) catch {
                conn.close_after_write = true;

                return;
            }) orelse break;

            if (fh.remaining_len > ctx.max_packet_bytes) {
                conn.close_after_write = true;

                return;
            }

            const total_len = std.math.add(usize, fh.header_len, fh.remaining_len) catch {
                conn.close_after_write = true;

                return;
            };

            if (total_len <= conn.read_len) {
                handlePacket(
                    ctx,
                    gpa,
                    conn,
                    state,
                    scratch,
                    fh.packet_type,
                    fh.flags,
                    conn.read_buf[fh.header_len..total_len],
                );

                const rem = conn.read_len - total_len;

                if (rem > 0) {
                    std.mem.copyForwards(u8, conn.read_buf[0..rem], conn.read_buf[total_len..conn.read_len]);
                }

                conn.read_len = rem;

                continue;
            }

            if (total_len <= conn.read_buf.len) break;

            const dr = gpa.alloc(u8, total_len) catch {
                conn.close_after_write = true;

                return;
            };

            @memcpy(dr[0..conn.read_len], conn.read_buf[0..conn.read_len]);

            conn.dyn_read = dr;
            conn.dyn_read_len = conn.read_len;
            conn.dyn_read_need = total_len;
            conn.read_len = 0;
            state.large_type = fh.packet_type;
            state.large_flags = fh.flags;
            state.large_header_len = @intCast(fh.header_len);

            break;
        }
    }

    fn handlePacket(
        ctx: Context,
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        state: *ConnState,
        scratch: *pool.WorkerScratch,
        packet_type: mqtt_codec.PacketType,
        flags: u4,
        body: []const u8,
    ) void {
        if (!state.connected) {
            if (packet_type != .connect) {
                conn.close_after_write = true;

                return;
            }

            const pkt = mqtt_codec.parseConnect(body) catch |err| {
                if (err == error.UnsupportedProtocolVersion) {
                    var rej: [5]u8 = undefined;
                    const ack = mqtt_codec.writeConnack(&rej, .v311, false, 0x01);

                    http1.queueRawBytes(conn, gpa, ack, &.{}) catch {};
                }

                conn.close_after_write = true;

                return;
            };

            state.connected = true;
            state.version = pkt.version;
            state.keep_alive = pkt.keep_alive;
            const cid_copy = @min(pkt.client_id.len, state.client_id_buf.len);
            state.client_id_len = @intCast(cid_copy);

            if (cid_copy > 0) @memcpy(state.client_id_buf[0..cid_copy], pkt.client_id[0..cid_copy]);

            var ack_buf: [5]u8 = undefined;
            const ack = mqtt_codec.writeConnack(&ack_buf, state.version, false, 0x00);

            http1.queueRawBytes(conn, gpa, ack, &.{}) catch {
                conn.close_after_write = true;
            };

            return;
        }

        switch (packet_type) {
            .connect => {
                conn.close_after_write = true;
            },
            .pingreq => {
                if (body.len != 0) {
                    conn.close_after_write = true;

                    return;
                }

                http1.queueRawBytes(conn, gpa, &mqtt_codec.PINGRESP_BYTES, &.{}) catch {
                    conn.close_after_write = true;
                };
            },
            .disconnect => {
                conn.close_after_write = true;
            },
            .puback, .pubrec, .pubcomp => {
                if (body.len < 2) conn.close_after_write = true;
            },
            .pubrel => {
                if (body.len < 2) {
                    conn.close_after_write = true;

                    return;
                }

                const pid = std.mem.readInt(u16, body[0..2], .big);
                var comp_buf: [4]u8 = undefined;
                const comp = mqtt_codec.writePubcomp(&comp_buf, pid);

                http1.queueRawBytes(conn, gpa, comp, &.{}) catch {
                    conn.close_after_write = true;
                };
            },
            .subscribe => {
                handleSubscribe(gpa, conn, state, scratch, body);
            },
            .unsubscribe => {
                handleUnsubscribe(gpa, conn, state, scratch, body);
            },
            .publish => {
                const pkt = mqtt_codec.parsePublish(state.version, flags, body) catch {
                    conn.close_after_write = true;

                    return;
                };

                if (pkt.qos == 1) {
                    var ack_buf: [4]u8 = undefined;
                    const ack = mqtt_codec.writePuback(&ack_buf, pkt.packet_id);

                    http1.queueRawBytes(conn, gpa, ack, &.{}) catch {
                        conn.close_after_write = true;

                        return;
                    };
                } else if (pkt.qos == 2) {
                    var rec_buf: [4]u8 = undefined;
                    const rec = mqtt_codec.writePubrec(&rec_buf, pkt.packet_id);

                    http1.queueRawBytes(conn, gpa, rec, &.{}) catch {
                        conn.close_after_write = true;

                        return;
                    };
                }

                dispatchPublish(ctx, gpa, conn, state, scratch, pkt);
            },
            else => {
                conn.close_after_write = true;
            },
        }
    }
    fn handleSubscribe(
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        state: *ConnState,
        scratch: *pool.WorkerScratch,
        body: []const u8,
    ) void {
        const parsed = mqtt_codec.parsePacketIdAndPayload(state.version, body) catch {
            conn.close_after_write = true;

            return;
        };

        if (parsed.rest.len == 0) {
            conn.close_after_write = true;

            return;
        }

        const alloc = scratch.allocator();
        var codes = std.ArrayList(u8).empty;
        var pos: usize = 0;

        while (pos < parsed.rest.len) {
            const sub = mqtt_codec.nextSubscribeFilter(parsed.rest, &pos) catch {
                conn.close_after_write = true;

                return;
            };

            const valid = mqtt_codec.validateTopicFilter(sub.filter);
            const code: u8 = if (valid) @intCast(@min(sub.qos, 1)) else if (state.version == .v50) 0x8F else 0x80;

            codes.append(alloc, code) catch {
                conn.close_after_write = true;

                return;
            };

            if (valid) state.sub_count +|= 1;
        }

        var hdr_buf: [8]u8 = undefined;

        const hdr = mqtt_codec.writeSubackHeader(&hdr_buf, state.version, parsed.packet_id, codes.items.len) catch {
            conn.close_after_write = true;

            return;
        };

        http1.queueRawBytes(conn, gpa, hdr, codes.items) catch {
            conn.close_after_write = true;
        };
    }
    fn handleUnsubscribe(
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        state: *ConnState,
        scratch: *pool.WorkerScratch,
        body: []const u8,
    ) void {
        const parsed = mqtt_codec.parsePacketIdAndPayload(state.version, body) catch {
            conn.close_after_write = true;

            return;
        };

        if (parsed.rest.len == 0) {
            conn.close_after_write = true;

            return;
        }

        var pos: usize = 0;
        var count: usize = 0;

        while (pos < parsed.rest.len) {
            _ = mqtt_codec.nextUnsubscribeFilter(parsed.rest, &pos) catch {
                conn.close_after_write = true;

                return;
            };

            count += 1;
        }

        state.sub_count -|= @intCast(@min(count, std.math.maxInt(u16)));

        var hdr_buf: [8]u8 = undefined;

        const hdr = mqtt_codec.writeUnsubackHeader(&hdr_buf, state.version, parsed.packet_id, count) catch {
            conn.close_after_write = true;

            return;
        };

        if (state.version == .v50) {
            const codes = scratch.allocator().alloc(u8, count) catch {
                conn.close_after_write = true;

                return;
            };

            @memset(codes, 0x00);

            http1.queueRawBytes(conn, gpa, hdr, codes) catch {
                conn.close_after_write = true;
            };

            return;
        }

        http1.queueRawBytes(conn, gpa, hdr, &.{}) catch {
            conn.close_after_write = true;
        };
    }
    fn dispatchPublish(
        ctx: Context,
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        state: *const ConnState,
        scratch: *pool.WorkerScratch,
        pkt: mqtt_codec.PublishPacket,
    ) void {
        if (ctx.http_dispatch) |http_fn| {
            const s_alloc = scratch.allocator();

            const path = if (pkt.topic[0] == '/') pkt.topic else blk: {
                const buf = s_alloc.alloc(u8, 1 + pkt.topic.len) catch {
                    conn.close_after_write = true;

                    return;
                };
                buf[0] = '/';

                @memcpy(buf[1..], pkt.topic);

                break :blk buf;
            };

            const req = http1.HttpRequest{
                .method = .POST,
                .target = path,
                .path = path,
                .query = &.{},
                .raw_head = &.{},
                .body = pkt.payload,
                .socket_handle = conn.os_handle,
                .keep_alive = true,
            };

            var res = http1.HttpResponse{
                .conn = conn,
                .gpa = gpa,
                .scratch = scratch,
                .keep_alive = true,
                .is_head = false,
                .wire_mode = .mqtt_publish,
                .mqtt_reply_topic = pkt.response_topic orelse pkt.topic,
                .mqtt_version = @backingInt(state.version),
            };

            http_fn(ctx.user_ctx, s_alloc, &req, &res) catch {
                conn.close_after_write = true;

                return;
            };

            if (!res.sent and !conn.close_after_write) {
                res.sendStatus(200, "OK") catch {};
            }

            if (!res.keep_alive) conn.close_after_write = true;

            return;
        }

        if (ctx.dispatch) |mqtt_fn| {
            const msg = PublishMessage{
                .version = state.version,
                .topic = pkt.topic,
                .payload = pkt.payload,
                .qos = pkt.qos,
                .retain = pkt.retain,
                .dup = pkt.dup,
                .packet_id = pkt.packet_id,
                .response_topic = pkt.response_topic,
                .client_id = state.client_id_buf[0..state.client_id_len],
                .socket_handle = conn.os_handle,
            };

            var res = MqttResponse{
                .conn = conn,
                .gpa = gpa,
                .version = state.version,
            };

            mqtt_fn(ctx.user_ctx, scratch.allocator(), &msg, &res) catch {
                conn.close_after_write = true;
            };
        }
    }
};

pub fn serveMqtt(
    gpa: std.mem.Allocator,
    listen_cfg: types.ListenConfig,
    mqtt_cfg: MqttConfig,
) !void {
    return reactor.Reactor(MqttHandler).serve(gpa, listen_cfg, mqtt_cfg);
}

pub fn serveHttpAdapter(
    gpa: std.mem.Allocator,
    listen_cfg: types.ListenConfig,
    http_cfg: http1.Http1Config,
) !void {
    return serveMqtt(gpa, listen_cfg, .{
        .max_packet_bytes = http_cfg.max_body_bytes,
        .http_dispatch = http_cfg.dispatch,
        .user_ctx = http_cfg.user_ctx,
    });
}
