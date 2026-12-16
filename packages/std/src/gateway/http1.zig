const std = @import("std");
const builtin = @import("builtin");
const types = @import("types.zig");
const pool = @import("pool.zig");
const parse = @import("http1_parse.zig");
const reactor = @import("reactor.zig");
const ws_codec = @import("ws_codec.zig");
const mqtt_codec = @import("mqtt_codec.zig");
const h2_hpack = @import("h2_hpack.zig");
pub const Method = parse.Method;

pub const WireMode = enum(u8) {
    http1,
    ws_text,
    ws_binary,
    tcp_framed,
    mqtt_publish,
    grpc_unary,
};

pub const Header = struct {
    name: []const u8,
    value: []const u8,
};

pub const HttpRequest = struct {
    method: Method,
    target: []const u8,
    path: []const u8,
    query: []const u8,
    raw_head: []const u8,
    body: []const u8,
    socket_handle: usize,
    keep_alive: bool,
    pub fn socketHandle(self: *const HttpRequest) ?std.Io.net.Socket.Handle {
        if (comptime builtin.os.tag == .windows) return null;

        return @intCast(self.socket_handle);
    }
};

pub const DatagramSinkFn = *const fn (
    ctx: ?*anyopaque,
    status_code: u16,
    status_text: []const u8,
    body: []const u8,
) anyerror!void;

pub const HttpResponse = struct {
    conn: *pool.Conn,
    gpa: std.mem.Allocator,
    scratch: *pool.WorkerScratch,
    keep_alive: bool,
    is_head: bool,
    sent: bool = false,
    wire_mode: WireMode = .http1,
    mqtt_reply_topic: []const u8 = &.{},
    mqtt_version: u8 = 4,
    grpc_stream_id: u31 = 0,
    grpc_max_frame_size: usize = h2_hpack.DEFAULT_MAX_FRAME_SIZE,
    datagram_sink: ?DatagramSinkFn = null,
    datagram_ctx: ?*anyopaque = null,
    pub fn send(
        self: *HttpResponse,
        status_code: u16,
        status_text: []const u8,
        headers: []const Header,
        body: []const u8,
    ) !void {
        if (self.sent) return;

        self.sent = true;

        if (self.datagram_sink) |sink| {
            const wire_body = if (self.is_head) &[_]u8{} else body;

            return sink(self.datagram_ctx, status_code, status_text, wire_body);
        }

        if (self.wire_mode == .tcp_framed) {
            const wire_body = if (self.is_head) &[_]u8{} else body;
            var len_hdr: [4]u8 = undefined;

            std.mem.writeInt(u32, &len_hdr, @intCast(wire_body.len), .big);

            return queueRawBytes(self.conn, self.gpa, &len_hdr, wire_body);
        }

        if (self.wire_mode == .mqtt_publish) {
            const wire_body = if (self.is_head) &[_]u8{} else body;
            const ver: mqtt_codec.ProtocolVersion = if (self.mqtt_version == 5) .v50 else .v311;
            const topic = if (self.mqtt_reply_topic.len > 0) self.mqtt_reply_topic else "/";

            return queueMqttPublish(self.conn, self.gpa, ver, 0, false, topic, 0, wire_body);
        }

        if (self.wire_mode == .grpc_unary) {
            const wire_body = if (self.is_head) &[_]u8{} else body;

            const grpc_status: u8 = switch (status_code) {
                200 => 0,
                400 => 3,
                404, 405 => 12,
                413 => 8,
                else => 13,
            };

            var hdr_buf: [128]u8 = undefined;
            const hdr_block = try h2_hpack.encodeResponseHeaders(&hdr_buf, 200, "application/grpc", &.{});

            try queueH2Frame(self.conn, self.gpa, .headers, h2_hpack.FLAG_END_HEADERS, self.grpc_stream_id, hdr_block);
            try queueGrpcData(self.conn, self.gpa, self.grpc_stream_id, self.grpc_max_frame_size, false, wire_body);

            var tr_buf: [256]u8 = undefined;
            const tr_msg = if (grpc_status == 0) "" else status_text;
            const tr_block = try h2_hpack.encodeGrpcTrailers(&tr_buf, grpc_status, tr_msg);

            return queueH2Frame(
                self.conn,
                self.gpa,
                .headers,
                h2_hpack.FLAG_END_STREAM | h2_hpack.FLAG_END_HEADERS,
                self.grpc_stream_id,
                tr_block,
            );
        }

        if (self.wire_mode != .http1) {
            const wire_body = if (self.is_head) &[_]u8{} else body;
            const op: ws_codec.Opcode = if (self.wire_mode == .ws_binary) .binary else .text;
            var ws_hdr: [10]u8 = undefined;
            const hdr_slice = ws_codec.writeFrameHeader(&ws_hdr, true, op, wire_body.len);

            try queueRawBytes(self.conn, self.gpa, hdr_slice, wire_body);

            if (!self.keep_alive or self.conn.close_after_write) {
                const close_frame = [_]u8{ 0x88, 0x02, 0x03, 0xE8 };

                try queueRawBytes(self.conn, self.gpa, &close_frame, &.{});
            }

            return;
        }

        var hdr_buf: [2048]u8 = undefined;
        var pos: usize = 0;
        pos += (std.fmt.bufPrint(hdr_buf[pos..], "HTTP/1.1 {d} {s}\r\n", .{ status_code, status_text }) catch return error.HeaderOverflow).len;

        if (!self.keep_alive) {
            const close_line = "connection: close\r\n";

            if (pos + close_line.len > hdr_buf.len) return error.HeaderOverflow;

            @memcpy(hdr_buf[pos..][0..close_line.len], close_line);

            pos += close_line.len;
        }

        pos += (std.fmt.bufPrint(hdr_buf[pos..], "content-length: {d}\r\n", .{body.len}) catch return error.HeaderOverflow).len;

        for (headers) |h| {
            const line_len = h.name.len + 2 + h.value.len + 2;

            if (pos + line_len > hdr_buf.len) return error.HeaderOverflow;

            @memcpy(hdr_buf[pos..][0..h.name.len], h.name);

            pos += h.name.len;
            hdr_buf[pos] = ':';
            hdr_buf[pos + 1] = ' ';
            pos += 2;

            @memcpy(hdr_buf[pos..][0..h.value.len], h.value);

            pos += h.value.len;
            hdr_buf[pos] = '\r';
            hdr_buf[pos + 1] = '\n';
            pos += 2;
        }

        if (pos + 2 > hdr_buf.len) return error.HeaderOverflow;

        hdr_buf[pos] = '\r';
        hdr_buf[pos + 1] = '\n';
        pos += 2;

        const wire_body = if (self.is_head) &[_]u8{} else body;

        try self.queueBytes(hdr_buf[0..pos], wire_body);
    }
    pub fn sendStatus(self: *HttpResponse, status_code: u16, status_text: []const u8) !void {
        return self.send(status_code, status_text, &.{}, "");
    }

    pub fn closeAfterSend(self: *HttpResponse) void {
        self.keep_alive = false;
        self.conn.close_after_write = true;
    }

    pub fn respond(
        self: *HttpResponse,
        status: std.http.Status,
        body: []const u8,
        headers: []const Header,
    ) !void {
        if (status != .ok and status != .not_found and status != .method_not_allowed) {
            self.closeAfterSend();
        }

        const phrase = status.phrase() orelse "";

        return self.send(@backingInt(status), phrase, headers, body);
    }
    fn queueBytes(self: *HttpResponse, hdr: []const u8, body: []const u8) !void {
        return queueRawBytes(self.conn, self.gpa, hdr, body);
    }
};

/// Appends header + body bytes into `conn`'s write path, using zero-copy scatter when eligible.
pub fn queueRawBytes(conn: *pool.Conn, gpa: std.mem.Allocator, hdr: []const u8, body: []const u8) !void {
    const body_aliases_input = blk: {
        if (body.len == 0) break :blk false;

        const b_start = @intFromPtr(body.ptr);
        const r_start = @intFromPtr(conn.read_buf[0..].ptr);

        if (b_start >= r_start and b_start < r_start + conn.read_buf.len) break :blk true;

        if (conn.dyn_read) |dr| {
            const d_start = @intFromPtr(dr.ptr);

            if (b_start >= d_start and b_start < d_start + dr.len) break :blk true;
        }

        break :blk false;
    };

    if (conn.dyn_write != null or conn.scatter_body != null) {
        if (!conn.spillScatterToDyn(gpa)) return error.OutOfMemory;

        const existing_rem = if (conn.dyn_write) |dw| dw[conn.dyn_write_sent..conn.dyn_write_len] else &[_]u8{};
        const total = existing_rem.len + hdr.len + body.len;
        const merged = try gpa.alloc(u8, total);

        if (existing_rem.len > 0) @memcpy(merged[0..existing_rem.len], existing_rem);
        if (hdr.len > 0) @memcpy(merged[existing_rem.len..][0..hdr.len], hdr);
        if (body.len > 0) @memcpy(merged[existing_rem.len + hdr.len ..], body);
        if (conn.dyn_write) |old| gpa.free(old);

        conn.dyn_write = merged;
        conn.dyn_write_len = total;
        conn.dyn_write_sent = 0;

        return;
    }

    const total = hdr.len + body.len;
    const avail = conn.write_buf.len - conn.write_len;

    if (total <= avail) {
        @memcpy(conn.write_buf[conn.write_len..][0..hdr.len], hdr);

        conn.write_len += hdr.len;

        if (body.len > 0) {
            @memcpy(conn.write_buf[conn.write_len..][0..body.len], body);

            conn.write_len += body.len;
        }

        return;
    }

    if (!body_aliases_input and conn.write_len == 0 and hdr.len <= conn.write_buf.len and body.len > 0) {
        @memcpy(conn.write_buf[0..hdr.len], hdr);

        conn.write_len = hdr.len;
        conn.write_sent = 0;
        conn.scatter_body = body;
        conn.scatter_sent = 0;

        return;
    }

    const pending_hdr = conn.pendingHeaderSlice();
    const combined = pending_hdr.len + total;
    const buf = try gpa.alloc(u8, combined);

    if (pending_hdr.len > 0) @memcpy(buf[0..pending_hdr.len], pending_hdr);
    if (hdr.len > 0) @memcpy(buf[pending_hdr.len..][0..hdr.len], hdr);
    if (body.len > 0) @memcpy(buf[pending_hdr.len + hdr.len ..], body);

    conn.write_sent = 0;
    conn.write_len = 0;
    conn.dyn_write = buf;
    conn.dyn_write_len = combined;
    conn.dyn_write_sent = 0;
}

/// Encodes and queues an MQTT PUBLISH packet onto `conn`'s write path.
pub fn queueMqttPublish(
    conn: *pool.Conn,
    gpa: std.mem.Allocator,
    version: mqtt_codec.ProtocolVersion,
    qos: u2,
    retain: bool,
    topic: []const u8,
    packet_id: u16,
    payload: []const u8,
) !void {
    var prefix_buf: [7]u8 = undefined;
    const prefix = try mqtt_codec.writePublishPrefix(&prefix_buf, version, qos, retain, topic.len, payload.len);
    var meta_buf: [3]u8 = undefined;
    const meta = mqtt_codec.writePublishMeta(&meta_buf, version, qos, packet_id);
    const hdr_len = prefix.len + topic.len + meta.len;

    if (hdr_len <= 512) {
        var hdr_buf: [512]u8 = undefined;

        @memcpy(hdr_buf[0..prefix.len], prefix);
        @memcpy(hdr_buf[prefix.len..][0..topic.len], topic);

        if (meta.len > 0) @memcpy(hdr_buf[prefix.len + topic.len ..][0..meta.len], meta);

        return queueRawBytes(conn, gpa, hdr_buf[0..hdr_len], payload);
    }

    try queueRawBytes(conn, gpa, prefix, topic);

    return queueRawBytes(conn, gpa, meta, payload);
}

/// Encodes and queues a single HTTP/2 frame onto `conn`'s write path.
pub fn queueH2Frame(
    conn: *pool.Conn,
    gpa: std.mem.Allocator,
    frame_type: h2_hpack.FrameType,
    flags: u8,
    stream_id: u31,
    payload: []const u8,
) !void {
    if (payload.len > h2_hpack.MAX_FRAME_SIZE_LIMIT) return error.FrameTooLarge;

    var fh: [h2_hpack.FRAME_HEADER_LEN]u8 = undefined;

    h2_hpack.writeFrameHeader(&fh, frame_type, flags, stream_id, @intCast(payload.len));

    return queueRawBytes(conn, gpa, &fh, payload);
}

/// Frames `payload` with a 5-byte gRPC prefix and splits into peer-bounded HTTP/2 DATA frames.
pub fn queueGrpcData(
    conn: *pool.Conn,
    gpa: std.mem.Allocator,
    stream_id: u31,
    max_frame_size: usize,
    end_stream: bool,
    payload: []const u8,
) !void {
    const cap = @max(max_frame_size, h2_hpack.DEFAULT_MAX_FRAME_SIZE);
    const first_body_cap = cap - h2_hpack.GRPC_HEADER_LEN;
    const first_chunk_len = @min(payload.len, first_body_cap);
    const first_flags: u8 = if (end_stream and first_chunk_len == payload.len) h2_hpack.FLAG_END_STREAM else 0;
    var prefix: [h2_hpack.FRAME_HEADER_LEN + h2_hpack.GRPC_HEADER_LEN]u8 = undefined;

    h2_hpack.writeFrameHeader(
        prefix[0..h2_hpack.FRAME_HEADER_LEN],
        .data,
        first_flags,
        stream_id,
        @intCast(h2_hpack.GRPC_HEADER_LEN + first_chunk_len),
    );

    try h2_hpack.writeGrpcFrameHeader(prefix[h2_hpack.FRAME_HEADER_LEN..], false, payload.len);
    try queueRawBytes(conn, gpa, &prefix, payload[0..first_chunk_len]);

    var offset = first_chunk_len;

    while (offset < payload.len) {
        const chunk_len = @min(payload.len - offset, cap);
        const is_last = offset + chunk_len == payload.len;
        const flags: u8 = if (end_stream and is_last) h2_hpack.FLAG_END_STREAM else 0;

        try queueH2Frame(conn, gpa, .data, flags, stream_id, payload[offset .. offset + chunk_len]);

        offset += chunk_len;
    }
}

pub const DispatchFn = *const fn (
    user_ctx: ?*anyopaque,
    allocator: std.mem.Allocator,
    req: *const HttpRequest,
    res: *HttpResponse,
) anyerror!void;

pub const Http1Config = struct {
    max_header_bytes: usize = 8192,
    max_body_bytes: usize = 1048576,
    dispatch: DispatchFn,
    user_ctx: ?*anyopaque = null,
};

pub const Http1Handler = struct {
    pub const Context = Http1Config;

    pub const ConnStage = enum {
        reading_head,
        reading_fixed_body,
        reading_chunked_body,
    };
    pub const ConnState = struct {
        stage: ConnStage = .reading_head,
        head_len: usize = 0,
        body_len: usize = 0,
        keep_alive: bool = true,
        is_head: bool = false,
        method: Method = .GET,
        target_start: usize = 0,
        target_end: usize = 0,
        path_start: usize = 0,
        path_end: usize = 0,
        query_start: usize = 0,
        query_end: usize = 0,
        chunked_decoder: parse.ChunkedDecoder = .{},
        chunked_buf: std.ArrayList(u8) = .empty,
    };
    pub fn onAccept(_: Context, _: *pool.Conn, state: *ConnState) void {
        state.* = .{};
    }

    pub fn onClose(_: Context, gpa: std.mem.Allocator, _: *pool.Conn, state: *ConnState) void {
        state.chunked_buf.deinit(gpa);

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

            if (hasIncompleteRequest(conn, state)) {
                writeSimpleError(gpa, conn, scratch, 400, "Bad Request");

                return .send_ready;
            }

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
                finishDynamicBody(ctx, gpa, conn, state, scratch);
            }
        } else {
            conn.read_len += bytes_read;

            processBuffered(ctx, gpa, conn, state, scratch);
        }

        if (conn.peer_eof and hasIncompleteRequest(conn, state)) {
            writeSimpleError(gpa, conn, scratch, 400, "Bad Request");

            return .send_ready;
        }

        if (conn.hasPendingWrite()) return .send_ready;
        if (conn.close_after_write or conn.peer_eof) return .close_now;
        if (conn.dyn_read == null and conn.read_len >= conn.read_buf.len) return .close_now;

        return .need_more_read;
    }
    fn hasIncompleteRequest(conn: *const pool.Conn, state: *const ConnState) bool {
        if (conn.close_after_write) return false;
        if (conn.dyn_read != null) return true;
        if (state.stage != .reading_head) return true;

        return conn.read_len > 0;
    }

    fn writeSimpleError(
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        scratch: *pool.WorkerScratch,
        code: u16,
        text: []const u8,
    ) void {
        conn.close_after_write = true;

        var res = HttpResponse{
            .conn = conn,
            .gpa = gpa,
            .scratch = scratch,
            .keep_alive = false,
            .is_head = false,
        };

        res.sendStatus(code, text) catch {};
    }

    fn appendInterimContinue(conn: *pool.Conn) bool {
        const line = "HTTP/1.1 100 Continue\r\n\r\n";

        if (conn.write_len + line.len > conn.write_buf.len) return false;

        @memcpy(conn.write_buf[conn.write_len..][0..line.len], line);

        conn.write_len += line.len;

        return true;
    }
    fn savePendingHead(conn: *const pool.Conn, state: *ConnState, head: parse.ParsedHead, cl: usize) void {
        const base = @intFromPtr(conn.read_buf[0..].ptr);

        state.head_len = head.head_end;
        state.body_len = cl;
        state.keep_alive = head.keep_alive;
        state.is_head = (head.method == .HEAD);
        state.method = head.method;
        state.target_start = @intFromPtr(head.target.ptr) - base;
        state.target_end = state.target_start + head.target.len;
        state.path_start = @intFromPtr(head.path.ptr) - base;
        state.path_end = state.path_start + head.path.len;
        state.query_start = if (head.query.len == 0) 0 else @intFromPtr(head.query.ptr) - base;
        state.query_end = state.query_start + head.query.len;
    }
    fn dispatchFromSlice(
        ctx: Context,
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        scratch: *pool.WorkerScratch,
        req: HttpRequest,
    ) void {
        var res = HttpResponse{
            .conn = conn,
            .gpa = gpa,
            .scratch = scratch,
            .keep_alive = req.keep_alive,
            .is_head = (req.method == .HEAD),
        };

        ctx.dispatch(ctx.user_ctx, scratch.allocator(), &req, &res) catch {
            if (!res.sent) {
                res.keep_alive = false;
                conn.close_after_write = true;

                res.sendStatus(500, "Internal Server Error") catch {};
            }

            return;
        };

        if (!res.sent and !conn.close_after_write) {
            res.sendStatus(200, "OK") catch {};
        }

        if (!req.keep_alive or !res.keep_alive) conn.close_after_write = true;
    }
    fn finishDynamicBody(
        ctx: Context,
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        state: *ConnState,
        scratch: *pool.WorkerScratch,
    ) void {
        const dr = conn.dyn_read orelse return;

        const req = HttpRequest{
            .method = state.method,
            .target = dr[state.target_start..state.target_end],
            .path = dr[state.path_start..state.path_end],
            .query = dr[state.query_start..state.query_end],
            .raw_head = dr[0..state.head_len],
            .body = dr[state.head_len..][0..state.body_len],
            .socket_handle = conn.os_handle,
            .keep_alive = state.keep_alive,
        };

        dispatchFromSlice(ctx, gpa, conn, scratch, req);
        gpa.free(dr);

        conn.dyn_read = null;
        conn.dyn_read_len = 0;
        conn.dyn_read_need = 0;
        state.stage = .reading_head;

        if (!conn.close_after_write and conn.read_len > 0) {
            processBuffered(ctx, gpa, conn, state, scratch);
        }
    }

    fn consumeChunkedFromBuffer(
        ctx: Context,
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        state: *ConnState,
        scratch: *pool.WorkerScratch,
        head_offset: usize,
    ) bool {
        const raw = conn.read_buf[head_offset..conn.read_len];

        const eaten = state.chunked_decoder.feed(gpa, raw, &state.chunked_buf, ctx.max_body_bytes) catch |err| {
            switch (err) {
                error.PayloadTooLarge => writeSimpleError(gpa, conn, scratch, 413, "Payload Too Large"),
                error.InvalidChunk => writeSimpleError(gpa, conn, scratch, 400, "Bad Request"),
                error.OutOfMemory => writeSimpleError(gpa, conn, scratch, 503, "Service Unavailable"),
            }

            return false;
        };

        if (state.chunked_decoder.stage != .done) {
            const unparsed_start = head_offset + eaten;
            const unparsed_len = conn.read_len - unparsed_start;

            if (unparsed_len > 0 and head_offset > state.head_len) {
                std.mem.copyForwards(u8, conn.read_buf[state.head_len..][0..unparsed_len], conn.read_buf[unparsed_start..conn.read_len]);

                conn.read_len = state.head_len + unparsed_len;
            } else if (head_offset > state.head_len and unparsed_len == 0) {
                conn.read_len = state.head_len;
            }

            return false;
        }

        const total_consumed = head_offset + eaten;

        const req = HttpRequest{
            .method = state.method,
            .target = conn.read_buf[state.target_start..state.target_end],
            .path = conn.read_buf[state.path_start..state.path_end],
            .query = conn.read_buf[state.query_start..state.query_end],
            .raw_head = conn.read_buf[0..state.head_len],
            .body = state.chunked_buf.items,
            .socket_handle = conn.os_handle,
            .keep_alive = state.keep_alive,
        };

        dispatchFromSlice(ctx, gpa, conn, scratch, req);
        state.chunked_buf.clearRetainingCapacity();
        state.chunked_decoder.reset();
        state.stage = .reading_head;

        const rem = conn.read_len - total_consumed;

        if (rem > 0) {
            std.mem.copyForwards(u8, conn.read_buf[0..rem], conn.read_buf[total_consumed..conn.read_len]);
        }

        conn.read_len = rem;

        return !conn.close_after_write;
    }

    fn processBuffered(
        ctx: Context,
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        state: *ConnState,
        scratch: *pool.WorkerScratch,
    ) void {
        if (state.stage == .reading_chunked_body) {
            if (!consumeChunkedFromBuffer(ctx, gpa, conn, state, scratch, state.head_len)) return;
        } else if (state.stage == .reading_fixed_body) {
            const total_len = state.head_len + state.body_len;

            if (conn.read_len < total_len) return;

            const req = HttpRequest{
                .method = state.method,
                .target = conn.read_buf[state.target_start..state.target_end],
                .path = conn.read_buf[state.path_start..state.path_end],
                .query = conn.read_buf[state.query_start..state.query_end],
                .raw_head = conn.read_buf[0..state.head_len],
                .body = conn.read_buf[state.head_len..][0..state.body_len],
                .socket_handle = conn.os_handle,
                .keep_alive = state.keep_alive,
            };

            dispatchFromSlice(ctx, gpa, conn, scratch, req);

            state.stage = .reading_head;

            const rem = conn.read_len - total_len;

            if (rem > 0) {
                std.mem.copyForwards(u8, conn.read_buf[0..rem], conn.read_buf[total_len..conn.read_len]);
            }

            conn.read_len = rem;

            if (conn.close_after_write) return;
        }

        while (conn.read_len > 0 and !conn.close_after_write) {
            const head = parse.parseHead(conn.read_buf[0..conn.read_len], ctx.max_header_bytes) catch |err| switch (err) {
                error.Incomplete => break,
                error.HeaderTooLarge => {
                    writeSimpleError(gpa, conn, scratch, 431, "Request Header Fields Too Large");

                    return;
                },
                error.BadRequest => {
                    writeSimpleError(gpa, conn, scratch, 400, "Bad Request");

                    return;
                },
                error.UnsupportedMediaType => {
                    writeSimpleError(gpa, conn, scratch, 415, "Unsupported Media Type");

                    return;
                },
                error.ExpectationFailed => {
                    writeSimpleError(gpa, conn, scratch, 417, "Expectation Failed");

                    return;
                },
                error.PayloadTooLarge => {
                    writeSimpleError(gpa, conn, scratch, 413, "Payload Too Large");

                    return;
                },
            };

            if (head.chunked) {
                if (head.expect_continue) {
                    if (!appendInterimContinue(conn)) {
                        writeSimpleError(gpa, conn, scratch, 503, "Service Unavailable");

                        return;
                    }
                }

                savePendingHead(conn, state, head, 0);
                state.chunked_decoder.reset();
                state.chunked_buf.clearRetainingCapacity();

                state.stage = .reading_chunked_body;

                if (!consumeChunkedFromBuffer(ctx, gpa, conn, state, scratch, head.head_end)) return;

                continue;
            }

            const cl = head.content_length orelse 0;

            if (cl > ctx.max_body_bytes) {
                writeSimpleError(gpa, conn, scratch, 413, "Payload Too Large");

                return;
            }

            if (head.expect_continue and cl > 0) {
                if (!appendInterimContinue(conn)) {
                    writeSimpleError(gpa, conn, scratch, 503, "Service Unavailable");

                    return;
                }
            }

            const total_len = head.head_end + cl;

            if (total_len <= conn.read_len) {
                const req = HttpRequest{
                    .method = head.method,
                    .target = head.target,
                    .path = head.path,
                    .query = head.query,
                    .raw_head = head.raw_head,
                    .body = conn.read_buf[head.head_end..][0..cl],
                    .socket_handle = conn.os_handle,
                    .keep_alive = head.keep_alive,
                };

                dispatchFromSlice(ctx, gpa, conn, scratch, req);

                const rem = conn.read_len - total_len;

                if (rem > 0) {
                    std.mem.copyForwards(u8, conn.read_buf[0..rem], conn.read_buf[total_len..conn.read_len]);
                }

                conn.read_len = rem;

                continue;
            }

            savePendingHead(conn, state, head, cl);

            if (total_len <= conn.read_buf.len) {
                state.stage = .reading_fixed_body;

                break;
            }

            const dr = gpa.alloc(u8, total_len) catch {
                writeSimpleError(gpa, conn, scratch, 503, "Service Unavailable");

                return;
            };

            @memcpy(dr[0..conn.read_len], conn.read_buf[0..conn.read_len]);

            conn.dyn_read = dr;
            conn.dyn_read_len = conn.read_len;
            conn.dyn_read_need = total_len;
            conn.read_len = 0;
            state.stage = .reading_fixed_body;

            break;
        }
    }
};

pub fn serveHttp(
    gpa: std.mem.Allocator,
    listen_cfg: types.ListenConfig,
    http_cfg: Http1Config,
) !void {
    return reactor.Reactor(Http1Handler).serve(gpa, listen_cfg, http_cfg);
}
