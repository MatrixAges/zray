const std = @import("std");
const builtin = @import("builtin");
const types = @import("types.zig");
const pool = @import("pool.zig");
const reactor = @import("reactor.zig");
const http1 = @import("http1.zig");
const ws_codec = @import("ws_codec.zig");
pub const Opcode = ws_codec.Opcode;
pub const CloseCode = ws_codec.CloseCode;

pub const WsMessage = struct {
    opcode: Opcode,
    payload: []const u8,
    path: []const u8,
    query: []const u8,
    target: []const u8,
    raw_head: []const u8,
    socket_handle: usize,
    pub fn socketHandle(self: *const WsMessage) ?std.Io.net.Socket.Handle {
        if (comptime builtin.os.tag == .windows) return null;

        return @intCast(self.socket_handle);
    }
};

pub const WsResponse = struct {
    conn: *pool.Conn,
    gpa: std.mem.Allocator,
    sent_close: bool = false,
    pub fn sendText(self: *WsResponse, payload: []const u8) !void {
        return sendFrame(self.conn, self.gpa, true, .text, payload);
    }
    pub fn sendBinary(self: *WsResponse, payload: []const u8) !void {
        return sendFrame(self.conn, self.gpa, true, .binary, payload);
    }
    pub fn sendPong(self: *WsResponse, payload: []const u8) !void {
        const bounded = payload[0..@min(payload.len, 125)];

        return sendFrame(self.conn, self.gpa, true, .pong, bounded);
    }
    pub fn close(self: *WsResponse, code: CloseCode, reason: []const u8) !void {
        if (self.sent_close) return;

        self.sent_close = true;
        self.conn.close_after_write = true;

        var buf: [125]u8 = undefined;

        std.mem.writeInt(u16, buf[0..2], @backingInt(code), .big);

        const rlen = @min(reason.len, 123);

        if (rlen > 0) @memcpy(buf[2..][0..rlen], reason[0..rlen]);

        return sendFrame(self.conn, self.gpa, true, .close, buf[0 .. 2 + rlen]);
    }
};

pub const WsDispatchFn = *const fn (
    user_ctx: ?*anyopaque,
    allocator: std.mem.Allocator,
    msg: *const WsMessage,
    res: *WsResponse,
) anyerror!void;

pub const WsConfig = struct {
    max_header_bytes: usize = 8192,
    max_message_bytes: usize = 1048576,
    dispatch: ?WsDispatchFn = null,
    http_dispatch: ?http1.DispatchFn = null,
    user_ctx: ?*anyopaque = null,
};

fn sendFrame(conn: *pool.Conn, gpa: std.mem.Allocator, fin: bool, opcode: Opcode, payload: []const u8) !void {
    var hdr_buf: [10]u8 = undefined;
    const hdr = ws_codec.writeFrameHeader(&hdr_buf, fin, opcode, payload.len);

    return http1.queueRawBytes(conn, gpa, hdr, payload);
}

fn sendClose(conn: *pool.Conn, gpa: std.mem.Allocator, code: CloseCode) void {
    conn.close_after_write = true;

    var buf: [2]u8 = undefined;

    std.mem.writeInt(u16, &buf, @backingInt(code), .big);
    sendFrame(conn, gpa, true, .close, &buf) catch {};
}

fn sendHttpReject(conn: *pool.Conn, gpa: std.mem.Allocator, response: []const u8) void {
    conn.close_after_write = true;

    http1.queueRawBytes(conn, gpa, response, &.{}) catch {};
}

pub const WebSocketHandler = struct {
    pub const Context = WsConfig;

    pub const ConnStage = enum {
        handshake,
        reading_frame,
        reading_large_frame,
    };
    pub const ConnState = struct {
        stage: ConnStage = .handshake,
        raw_head: ?[]u8 = null,
        target_start: usize = 0,
        target_end: usize = 0,
        path_start: usize = 0,
        path_end: usize = 0,
        query_start: usize = 0,
        query_end: usize = 0,
        frag_opcode: ?Opcode = null,
        frag_buf: std.ArrayList(u8) = .empty,
        large_hdr_len: usize = 0,
        large_payload_len: usize = 0,
        large_opcode: Opcode = .text,
        large_fin: bool = true,
        large_mask_key: [4]u8 = .{ 0, 0, 0, 0 },
    };

    pub fn onAccept(_: Context, _: *pool.Conn, state: *ConnState) void {
        state.* = .{};
    }
    pub fn onClose(_: Context, gpa: std.mem.Allocator, _: *pool.Conn, state: *ConnState) void {
        if (state.raw_head) |rh| gpa.free(rh);

        state.frag_buf.deinit(gpa);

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
                finishLargeFrame(ctx, gpa, conn, state, scratch);
            }
        } else {
            conn.read_len += bytes_read;

            if (state.stage == .handshake) {
                handleHandshake(ctx, gpa, conn, state, scratch);
            } else {
                processFrames(ctx, gpa, conn, state, scratch);
            }
        }

        if (conn.hasPendingWrite()) return .send_ready;
        if (conn.close_after_write or conn.peer_eof) return .close_now;
        if (conn.dyn_read == null and conn.read_len >= conn.read_buf.len) return .close_now;

        return .need_more_read;
    }
    fn saveUpgradeMetadata(gpa: std.mem.Allocator, state: *ConnState, req: ws_codec.UpgradeRequest) !void {
        const owned = try gpa.dupe(u8, req.raw_head);
        const base = @intFromPtr(req.raw_head.ptr);
        state.raw_head = owned;
        state.target_start = @intFromPtr(req.target.ptr) - base;
        state.target_end = state.target_start + req.target.len;
        state.path_start = @intFromPtr(req.path.ptr) - base;
        state.path_end = state.path_start + req.path.len;
        state.query_start = if (req.query.len == 0) 0 else @intFromPtr(req.query.ptr) - base;
        state.query_end = state.query_start + req.query.len;
    }

    fn handleHandshake(
        ctx: Context,
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        state: *ConnState,
        scratch: *pool.WorkerScratch,
    ) void {
        const req = ws_codec.parseUpgradeRequest(conn.read_buf[0..conn.read_len], ctx.max_header_bytes) catch |err| switch (err) {
            error.Incomplete => return,
            error.HeaderTooLarge => {
                sendHttpReject(conn, gpa, "HTTP/1.1 431 Request Header Fields Too Large\r\nconnection: close\r\ncontent-length: 0\r\n\r\n");

                return;
            },
            error.MethodNotAllowed => {
                sendHttpReject(conn, gpa, "HTTP/1.1 405 Method Not Allowed\r\nallow: GET\r\nconnection: close\r\ncontent-length: 0\r\n\r\n");

                return;
            },
            error.UpgradeRequired => {
                sendHttpReject(conn, gpa, "HTTP/1.1 426 Upgrade Required\r\nupgrade: websocket\r\nconnection: close\r\nsec-websocket-version: 13\r\ncontent-length: 0\r\n\r\n");

                return;
            },
            error.BadRequest => {
                sendHttpReject(conn, gpa, "HTTP/1.1 400 Bad Request\r\nconnection: close\r\ncontent-length: 0\r\n\r\n");

                return;
            },
        };

        saveUpgradeMetadata(gpa, state, req) catch {
            sendHttpReject(conn, gpa, "HTTP/1.1 503 Service Unavailable\r\nconnection: close\r\ncontent-length: 0\r\n\r\n");

            return;
        };

        var resp_buf: [256]u8 = undefined;
        const resp = ws_codec.formatHandshakeResponse(&req.sec_key, &resp_buf);

        http1.queueRawBytes(conn, gpa, resp, &.{}) catch {
            sendHttpReject(conn, gpa, "HTTP/1.1 503 Service Unavailable\r\nconnection: close\r\ncontent-length: 0\r\n\r\n");

            return;
        };

        const rem = conn.read_len - req.head_end;

        if (rem > 0) {
            std.mem.copyForwards(u8, conn.read_buf[0..rem], conn.read_buf[req.head_end..conn.read_len]);
        }

        conn.read_len = rem;
        state.stage = .reading_frame;

        if (rem > 0) processFrames(ctx, gpa, conn, state, scratch);
    }
    fn finishLargeFrame(
        ctx: Context,
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        state: *ConnState,
        scratch: *pool.WorkerScratch,
    ) void {
        const dr = conn.dyn_read orelse return;
        const payload = dr[state.large_hdr_len..][0..state.large_payload_len];

        ws_codec.unmaskInPlace(payload, state.large_mask_key, 0);
        handleCompleteFrame(ctx, gpa, conn, state, scratch, state.large_fin, state.large_opcode, payload);
        gpa.free(dr);

        conn.dyn_read = null;
        conn.dyn_read_len = 0;
        conn.dyn_read_need = 0;
        state.stage = .reading_frame;

        if (!conn.close_after_write and conn.read_len > 0) {
            processFrames(ctx, gpa, conn, state, scratch);
        }
    }
    fn processFrames(
        ctx: Context,
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        state: *ConnState,
        scratch: *pool.WorkerScratch,
    ) void {
        while (conn.read_len > 0 and !conn.close_after_write) {
            const hdr = ws_codec.parseFrameHeader(conn.read_buf[0..conn.read_len]) catch |err| switch (err) {
                error.Incomplete => break,
                error.ProtocolError => {
                    sendClose(conn, gpa, .protocol_error);

                    return;
                },
            };

            if (!hdr.masked) {
                sendClose(conn, gpa, .protocol_error);

                return;
            }

            if (!hdr.opcode.isControl()) {
                if (hdr.opcode == .continuation) {
                    if (state.frag_opcode == null) {
                        sendClose(conn, gpa, .protocol_error);

                        return;
                    }
                } else if (state.frag_opcode != null) {
                    sendClose(conn, gpa, .protocol_error);

                    return;
                }

                const prev_len = if (hdr.opcode == .continuation) state.frag_buf.items.len else 0;

                if (hdr.payload_len > ctx.max_message_bytes or hdr.payload_len > ctx.max_message_bytes - prev_len) {
                    sendClose(conn, gpa, .message_too_big);

                    return;
                }
            }

            const total_len = std.math.add(usize, hdr.hdr_len, hdr.payload_len) catch {
                sendClose(conn, gpa, .message_too_big);

                return;
            };

            if (total_len <= conn.read_len) {
                const payload = conn.read_buf[hdr.hdr_len..total_len];

                ws_codec.unmaskInPlace(payload, hdr.mask_key, 0);
                handleCompleteFrame(ctx, gpa, conn, state, scratch, hdr.fin, hdr.opcode, payload);

                const rem = conn.read_len - total_len;

                if (rem > 0) {
                    std.mem.copyForwards(u8, conn.read_buf[0..rem], conn.read_buf[total_len..conn.read_len]);
                }

                conn.read_len = rem;

                continue;
            }

            if (total_len <= conn.read_buf.len) break;

            const dr = gpa.alloc(u8, total_len) catch {
                sendClose(conn, gpa, .internal_error);

                return;
            };

            @memcpy(dr[0..conn.read_len], conn.read_buf[0..conn.read_len]);

            conn.dyn_read = dr;
            conn.dyn_read_len = conn.read_len;
            conn.dyn_read_need = total_len;
            conn.read_len = 0;
            state.stage = .reading_large_frame;
            state.large_hdr_len = hdr.hdr_len;
            state.large_payload_len = hdr.payload_len;
            state.large_opcode = hdr.opcode;
            state.large_fin = hdr.fin;
            state.large_mask_key = hdr.mask_key;

            break;
        }
    }

    fn handleCompleteFrame(
        ctx: Context,
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        state: *ConnState,
        scratch: *pool.WorkerScratch,
        fin: bool,
        opcode: Opcode,
        payload: []const u8,
    ) void {
        switch (opcode) {
            .ping => {
                sendFrame(conn, gpa, true, .pong, payload) catch {
                    sendClose(conn, gpa, .internal_error);
                };
            },
            .pong => {},
            .close => {
                if (payload.len == 1) {
                    sendClose(conn, gpa, .protocol_error);

                    return;
                }

                conn.close_after_write = true;

                const reply_payload = if (payload.len >= 2) payload[0..2] else payload;

                sendFrame(conn, gpa, true, .close, reply_payload) catch {};
            },
            .text, .binary, .continuation => {
                if (!fin) {
                    if (state.frag_opcode == null) {
                        state.frag_opcode = opcode;

                        state.frag_buf.clearRetainingCapacity();
                    }

                    state.frag_buf.appendSlice(gpa, payload) catch {
                        sendClose(conn, gpa, .internal_error);
                    };

                    return;
                }

                if (opcode == .continuation) {
                    const msg_op = state.frag_opcode orelse {
                        sendClose(conn, gpa, .protocol_error);

                        return;
                    };

                    state.frag_buf.appendSlice(gpa, payload) catch {
                        sendClose(conn, gpa, .internal_error);

                        return;
                    };

                    dispatchMessage(ctx, gpa, conn, state, scratch, msg_op, state.frag_buf.items);
                    state.frag_buf.clearRetainingCapacity();

                    state.frag_opcode = null;
                } else {
                    dispatchMessage(ctx, gpa, conn, state, scratch, opcode, payload);
                }
            },
        }
    }
    fn dispatchMessage(
        ctx: Context,
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        state: *const ConnState,
        scratch: *pool.WorkerScratch,
        opcode: Opcode,
        payload: []const u8,
    ) void {
        const rh = state.raw_head orelse &[_]u8{};
        const target = rh[state.target_start..state.target_end];
        const path = rh[state.path_start..state.path_end];
        const query = rh[state.query_start..state.query_end];

        if (ctx.http_dispatch) |http_fn| {
            const req = http1.HttpRequest{
                .method = .POST,
                .target = target,
                .path = path,
                .query = query,
                .raw_head = rh,
                .body = payload,
                .socket_handle = conn.os_handle,
                .keep_alive = true,
            };

            var res = http1.HttpResponse{
                .conn = conn,
                .gpa = gpa,
                .scratch = scratch,
                .keep_alive = true,
                .is_head = false,
                .wire_mode = if (opcode == .binary) .ws_binary else .ws_text,
            };

            http_fn(ctx.user_ctx, scratch.allocator(), &req, &res) catch {
                if (!res.sent) sendClose(conn, gpa, .internal_error);

                return;
            };

            if (!res.sent and !conn.close_after_write) {
                res.sendStatus(200, "OK") catch {};
            }

            if (!res.keep_alive) conn.close_after_write = true;

            return;
        }

        if (ctx.dispatch) |ws_fn| {
            const msg = WsMessage{
                .opcode = opcode,
                .payload = payload,
                .path = path,
                .query = query,
                .target = target,
                .raw_head = rh,
                .socket_handle = conn.os_handle,
            };

            var res = WsResponse{
                .conn = conn,
                .gpa = gpa,
            };

            ws_fn(ctx.user_ctx, scratch.allocator(), &msg, &res) catch {
                res.close(.internal_error, "internal error") catch {};
            };
        }
    }
};

pub fn serveWebSocket(
    gpa: std.mem.Allocator,
    listen_cfg: types.ListenConfig,
    ws_cfg: WsConfig,
) !void {
    return reactor.Reactor(WebSocketHandler).serve(gpa, listen_cfg, ws_cfg);
}

pub fn serveHttpAdapter(
    gpa: std.mem.Allocator,
    listen_cfg: types.ListenConfig,
    http_cfg: http1.Http1Config,
) !void {
    return serveWebSocket(gpa, listen_cfg, .{
        .max_header_bytes = http_cfg.max_header_bytes,
        .max_message_bytes = http_cfg.max_body_bytes,
        .http_dispatch = http_cfg.dispatch,
        .user_ctx = http_cfg.user_ctx,
    });
}
