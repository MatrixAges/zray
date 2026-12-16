const std = @import("std");
const types = @import("types.zig");
const pool = @import("pool.zig");
const http1 = @import("http1.zig");
const udp_reactor = @import("udp_reactor.zig");
const udp = @import("udp.zig");
pub const QUIC_VERSION_1: u32 = 0x00000001;
pub const MAX_VARINT: u64 = (1 << 62) - 1;
pub const FRAME_PADDING: u64 = 0x00;
pub const FRAME_PING: u64 = 0x01;
pub const FRAME_ACK: u64 = 0x02;
pub const FRAME_ACK_ECN: u64 = 0x03;
pub const FRAME_RESET_STREAM: u64 = 0x04;
pub const FRAME_CRYPTO: u64 = 0x06;
pub const FRAME_STREAM_BASE: u64 = 0x08;
pub const FRAME_MAX_DATA: u64 = 0x10;
pub const FRAME_MAX_STREAM_DATA: u64 = 0x11;
pub const FRAME_CONNECTION_CLOSE: u64 = 0x1C;
pub const FRAME_CONNECTION_CLOSE_APP: u64 = 0x1D;
pub const FRAME_HANDSHAKE_DONE: u64 = 0x1E;
pub const FRAME_DATAGRAM: u64 = 0x30;
pub const FRAME_DATAGRAM_LEN: u64 = 0x31;
// RFC 9114 HTTP/3 frame types.
pub const H3_FRAME_DATA: u64 = 0x00;
pub const H3_FRAME_HEADERS: u64 = 0x01;
pub const H3_FRAME_SETTINGS: u64 = 0x04;

pub const LongPacketType = enum(u2) {
    initial = 0,
    zero_rtt = 1,
    handshake = 2,
    retry = 3,
};

pub const VarInt = struct {
    value: u64,
    bytes: usize,
};

pub fn decodeVarInt(buf: []const u8) !VarInt {
    if (buf.len == 0) return error.TruncatedQuicVarInt;

    const tag: u2 = @intCast(buf[0] >> 6);
    const len: usize = @as(usize, 1) << tag;

    if (buf.len < len) return error.TruncatedQuicVarInt;

    var v: u64 = buf[0] & 0x3F;

    for (1..len) |i| {
        v = (v << 8) | buf[i];
    }

    return .{ .value = v, .bytes = len };
}

pub fn encodeVarInt(out: *[8]u8, value: u64) ![]const u8 {
    if (value <= 63) {
        out[0] = @intCast(value);

        return out[0..1];
    }

    if (value <= 16_383) {
        std.mem.writeInt(u16, out[0..2], @as(u16, @intCast(value)) | 0x4000, .big);

        return out[0..2];
    }

    if (value <= 1_073_741_823) {
        std.mem.writeInt(u32, out[0..4], @as(u32, @intCast(value)) | 0x8000_0000, .big);

        return out[0..4];
    }

    if (value <= MAX_VARINT) {
        std.mem.writeInt(u64, out[0..8], value | 0xC000_0000_0000_0000, .big);

        return out[0..8];
    }

    return error.QuicVarIntOverflow;
}

pub fn encodeH3FrameHeader(out: *[16]u8, frame_type: u64, payload_len: u64) ![]const u8 {
    var tmp: [8]u8 = undefined;
    const t = try encodeVarInt(&tmp, frame_type);

    @memcpy(out[0..t.len], t);

    const l = try encodeVarInt(&tmp, payload_len);

    @memcpy(out[t.len..][0..l.len], l);

    return out[0 .. t.len + l.len];
}

pub fn decodeH3FrameHeader(buf: []const u8) !struct { frame_type: u64, payload_len: u64, header_len: usize } {
    const t = try decodeVarInt(buf);
    const l = try decodeVarInt(buf[t.bytes..]);

    return .{
        .frame_type = t.value,
        .payload_len = l.value,
        .header_len = t.bytes + l.bytes,
    };
}

pub fn encodeWebTransportDatagram(out: []u8, quarter_stream_id: u64, payload: []const u8) ![]const u8 {
    var tmp: [8]u8 = undefined;
    const q = try encodeVarInt(&tmp, quarter_stream_id);

    if (q.len + payload.len > out.len) return error.BufferTooSmall;

    @memcpy(out[0..q.len], q);

    if (payload.len > 0) @memcpy(out[q.len..][0..payload.len], payload);

    return out[0 .. q.len + payload.len];
}

pub fn decodeWebTransportDatagram(buf: []const u8) !struct { quarter_stream_id: u64, payload: []const u8 } {
    const q = try decodeVarInt(buf);

    return .{
        .quarter_stream_id = q.value,
        .payload = buf[q.bytes..],
    };
}

pub const ParsedPacket = struct {
    is_long: bool,
    long_type: LongPacketType = .initial,
    version: u32 = QUIC_VERSION_1,
    dcid: []const u8,
    scid: []const u8 = &.{},
    pn: u32,
    frames_payload: []const u8,
};

pub fn parsePacket(pkt: []const u8, dcid_len: usize) !ParsedPacket {
    if (pkt.len == 0) return error.TruncatedQuicPacket;

    const first = pkt[0];

    if ((first & 0x80) != 0) {
        if (pkt.len < 7) return error.TruncatedQuicPacket;

        const ltype: LongPacketType = @fromBackingInt(@intCast(@as(u2, @intCast((first >> 4) & 0x03))));
        const pn_len: usize = @as(usize, (first & 0x03)) + 1;
        const version = std.mem.readInt(u32, pkt[1..5], .big);
        var pos: usize = 5;
        const dlen: usize = pkt[pos];
        pos += 1;

        if (dlen > 20 or pos + dlen >= pkt.len) return error.InvalidQuicPacket;

        const dcid = pkt[pos .. pos + dlen];

        pos += dlen;

        const slen: usize = pkt[pos];

        pos += 1;

        if (slen > 20 or pos + slen > pkt.len) return error.InvalidQuicPacket;

        const scid = pkt[pos .. pos + slen];

        pos += slen;

        if (ltype == .initial) {
            const tok = try decodeVarInt(pkt[pos..]);

            pos += tok.bytes;

            if (pos + tok.value > pkt.len) return error.InvalidQuicPacket;

            pos += @intCast(tok.value);
        }

        if (ltype == .retry) {
            return .{
                .is_long = true,
                .long_type = ltype,
                .version = version,
                .dcid = dcid,
                .scid = scid,
                .pn = 0,
                .frames_payload = pkt[pos..],
            };
        }

        const rem = try decodeVarInt(pkt[pos..]);

        pos += rem.bytes;

        if (rem.value < pn_len or pos + rem.value > pkt.len) return error.InvalidQuicPacket;

        const end: usize = pos + @as(usize, @intCast(rem.value));
        var pn: u32 = 0;

        for (0..pn_len) |i| {
            pn = (pn << 8) | pkt[pos + i];
        }

        pos += pn_len;

        return .{
            .is_long = true,
            .long_type = ltype,
            .version = version,
            .dcid = dcid,
            .scid = scid,
            .pn = pn,
            .frames_payload = pkt[pos..end],
        };
    }

    const pn_len: usize = @as(usize, (first & 0x03)) + 1;

    if (1 + dcid_len + pn_len > pkt.len) return error.TruncatedQuicPacket;

    const dcid = pkt[1 .. 1 + dcid_len];
    var pn: u32 = 0;

    for (0..pn_len) |i| {
        pn = (pn << 8) | pkt[1 + dcid_len + i];
    }

    return .{
        .is_long = false,
        .dcid = dcid,
        .pn = pn,
        .frames_payload = pkt[1 + dcid_len + pn_len ..],
    };
}

fn appendVarInt(list: *std.ArrayList(u8), alloc: std.mem.Allocator, value: u64) !void {
    var tmp: [8]u8 = undefined;
    const enc = try encodeVarInt(&tmp, value);

    try list.appendSlice(alloc, enc);
}

pub fn buildLongPacket(
    alloc: std.mem.Allocator,
    ltype: LongPacketType,
    dcid: []const u8,
    scid: []const u8,
    pn: u32,
    frames: []const u8,
) ![]u8 {
    var out = std.ArrayList(u8).empty;

    errdefer out.deinit(alloc);

    // Fixed bit (0x40) | Long header (0x80) | type << 4 | 4-byte PN (0x03)
    try out.append(alloc, 0xC3 | (@as(u8, @backingInt(ltype)) << 4));

    var ver: [4]u8 = undefined;

    std.mem.writeInt(u32, &ver, QUIC_VERSION_1, .big);

    try out.appendSlice(alloc, &ver);
    try out.append(alloc, @intCast(dcid.len));
    try out.appendSlice(alloc, dcid);
    try out.append(alloc, @intCast(scid.len));
    try out.appendSlice(alloc, scid);
    if (ltype == .initial) try out.append(alloc, 0x00);
    try appendVarInt(&out, alloc, 4 + frames.len);

    var pn_buf: [4]u8 = undefined;

    std.mem.writeInt(u32, &pn_buf, pn, .big);

    try out.appendSlice(alloc, &pn_buf);
    try out.appendSlice(alloc, frames);

    return out.toOwnedSlice(alloc);
}

pub fn buildShortPacket(
    alloc: std.mem.Allocator,
    dcid: []const u8,
    pn: u32,
    frames: []const u8,
) ![]u8 {
    var out = std.ArrayList(u8).empty;

    errdefer out.deinit(alloc);

    // Fixed bit (0x40) | 4-byte PN (0x03)
    try out.append(alloc, 0x43);
    try out.appendSlice(alloc, dcid);

    var pn_buf: [4]u8 = undefined;

    std.mem.writeInt(u32, &pn_buf, pn, .big);

    try out.appendSlice(alloc, &pn_buf);
    try out.appendSlice(alloc, frames);

    return out.toOwnedSlice(alloc);
}

pub fn appendStreamFrame(
    out: *std.ArrayList(u8),
    alloc: std.mem.Allocator,
    stream_id: u64,
    offset: u64,
    fin: bool,
    payload: []const u8,
) !void {
    // Frame type 0x08 | LEN(0x02) | OFF(0x04 if offset > 0) | FIN(0x01)
    var ft: u8 = 0x0A;

    if (offset > 0) ft |= 0x04;
    if (fin) ft |= 0x01;
    try out.append(alloc, ft);
    try appendVarInt(out, alloc, stream_id);
    if (offset > 0) try appendVarInt(out, alloc, offset);
    try appendVarInt(out, alloc, payload.len);
    if (payload.len > 0) try out.appendSlice(alloc, payload);
}

pub fn appendDatagramFrame(out: *std.ArrayList(u8), alloc: std.mem.Allocator, payload: []const u8) !void {
    try out.append(alloc, 0x31);
    try appendVarInt(out, alloc, payload.len);
    if (payload.len > 0) try out.appendSlice(alloc, payload);
}

pub const QuicEvent = struct {
    stream_id: ?u64,
    is_datagram: bool,
    fin: bool,
    payload: []const u8,
    peer: udp_reactor.PeerAddr,
};

pub const QuicResponse = struct {
    gpa: std.mem.Allocator,
    scratch: std.mem.Allocator,
    tx: *udp_reactor.UdpTx,
    peer: udp_reactor.PeerAddr,
    conn: *QuicConnection,
    pub fn sendStream(self: *QuicResponse, stream_id: u64, payload: []const u8, fin: bool) !void {
        return self.conn.sendStreamReply(self.scratch, self.tx, self.peer, stream_id, payload, fin);
    }
    pub fn sendDatagram(self: *QuicResponse, payload: []const u8) !void {
        return self.conn.sendDatagramReply(self.scratch, self.tx, self.peer, payload);
    }
    pub fn close(self: *QuicResponse, err_code: u64) !void {
        var frames = std.ArrayList(u8).empty;

        try appendVarInt(&frames, self.scratch, FRAME_CONNECTION_CLOSE);
        try appendVarInt(&frames, self.scratch, err_code);
        try appendVarInt(&frames, self.scratch, 0);
        try appendVarInt(&frames, self.scratch, 0);

        self.conn.next_pn += 1;
        const pkt = try buildShortPacket(self.scratch, self.conn.peer_cid[0..self.conn.peer_cid_len], self.conn.next_pn, frames.items);

        try self.tx.send(self.peer, pkt);

        self.conn.closed = true;
    }
};

pub const QuicDispatchFn = *const fn (
    user_ctx: ?*anyopaque,
    allocator: std.mem.Allocator,
    ev: *const QuicEvent,
    res: *QuicResponse,
) anyerror!void;

pub const QuicConfig = struct {
    max_stream_bytes: usize = 256 * 1024,
    idle_timeout_ms: u64 = 30_000,
    dispatch: ?QuicDispatchFn = null,
    http_dispatch: ?http1.DispatchFn = null,
    user_ctx: ?*anyopaque = null,
};

const ByteRange = struct {
    start: usize,
    end: usize,
};

const StreamAsm = struct {
    buf: std.ArrayList(u8) = .empty,
    ranges: std.ArrayList(ByteRange) = .empty,
    fin_offset: ?usize = null,
    send_offset: usize = 0,
    dispatched: bool = false,
    fn deinit(self: *StreamAsm, gpa: std.mem.Allocator) void {
        self.buf.deinit(gpa);
        self.ranges.deinit(gpa);

        self.* = undefined;
    }
    fn insertChunk(self: *StreamAsm, gpa: std.mem.Allocator, offset: usize, data: []const u8, fin: bool, max_bytes: usize) !void {
        const end = std.math.add(usize, offset, data.len) catch return error.QuicStreamOverflow;

        if (end > max_bytes) return error.QuicStreamOverflow;

        if (end > self.buf.items.len) {
            const prev_len = self.buf.items.len;

            try self.buf.resize(gpa, end);

            @memset(self.buf.items[prev_len..], 0);
        }

        if (data.len > 0) {
            @memcpy(self.buf.items[offset..end], data);

            var new_r = ByteRange{ .start = offset, .end = end };
            var idx: usize = 0;

            while (idx < self.ranges.items.len) {
                const cur = self.ranges.items[idx];

                if (new_r.end < cur.start) break;

                if (new_r.start <= cur.end) {
                    new_r.start = @min(new_r.start, cur.start);
                    new_r.end = @max(new_r.end, cur.end);
                    _ = self.ranges.orderedRemove(idx);

                    continue;
                }

                idx += 1;
            }

            try self.ranges.insert(gpa, idx, new_r);
        }

        if (fin) {
            self.fin_offset = if (self.fin_offset) |prev| @max(prev, end) else end;
        }
    }
    fn isComplete(self: *const StreamAsm) bool {
        const foff = self.fin_offset orelse return false;

        if (foff == 0) return true;
        if (self.ranges.items.len == 0) return false;

        const first = self.ranges.items[0];

        return first.start == 0 and first.end >= foff;
    }
};

pub const QuicConnection = struct {
    peer_cid: [20]u8 = @splat(0),
    peer_cid_len: u8 = 0,
    server_cid: [8]u8 = @splat(0),
    handshake_done: bool = false,
    closed: bool = false,
    next_pn: u32 = 0,
    last_active_ms: u64 = 0,
    streams: std.AutoHashMapUnmanaged(u64, StreamAsm) = .{},
    fn init(peer: udp_reactor.PeerAddr, peer_cid: []const u8, now_ms: u64) QuicConnection {
        var c = QuicConnection{ .last_active_ms = now_ms };
        const copy_len = @min(peer_cid.len, c.peer_cid.len);

        c.peer_cid_len = @intCast(copy_len);

        if (copy_len > 0) @memcpy(c.peer_cid[0..copy_len], peer_cid[0..copy_len]);

        std.mem.writeInt(u64, &c.server_cid, peer.hash() ^ (now_ms *% 0x9E3779B97F4A7C15), .big);

        return c;
    }
    fn deinit(self: *QuicConnection, gpa: std.mem.Allocator) void {
        var it = self.streams.valueIterator();

        while (it.next()) |st| st.deinit(gpa);

        self.streams.deinit(gpa);

        self.* = undefined;
    }

    fn sendStreamReply(
        self: *QuicConnection,
        scratch: std.mem.Allocator,
        tx: *udp_reactor.UdpTx,
        peer: udp_reactor.PeerAddr,
        stream_id: u64,
        payload: []const u8,
        fin: bool,
    ) !void {
        const chunk_max: usize = 1150;
        var offset: usize = 0;

        while (true) {
            const take = @min(payload.len - offset, chunk_max);
            const is_last = offset + take == payload.len;
            var frames = std.ArrayList(u8).empty;

            const stream_off = if (self.streams.getPtr(stream_id)) |st| blk: {
                const cur = st.send_offset;
                st.send_offset += take;

                break :blk cur;
            } else offset;

            try appendStreamFrame(&frames, scratch, stream_id, stream_off, fin and is_last, payload[offset .. offset + take]);

            self.next_pn += 1;
            const pkt = try buildShortPacket(scratch, self.peer_cid[0..self.peer_cid_len], self.next_pn, frames.items);

            try tx.send(peer, pkt);

            offset += take;

            if (is_last) break;
        }
    }

    fn sendDatagramReply(
        self: *QuicConnection,
        scratch: std.mem.Allocator,
        tx: *udp_reactor.UdpTx,
        peer: udp_reactor.PeerAddr,
        payload: []const u8,
    ) !void {
        var frames = std.ArrayList(u8).empty;

        try appendDatagramFrame(&frames, scratch, payload);

        self.next_pn += 1;

        const pkt = try buildShortPacket(scratch, self.peer_cid[0..self.peer_cid_len], self.next_pn, frames.items);

        return tx.send(peer, pkt);
    }
};

const QuicStreamSinkCtx = struct {
    scratch: std.mem.Allocator,
    tx: *udp_reactor.UdpTx,
    peer: udp_reactor.PeerAddr,
    conn: *QuicConnection,
    stream_id: ?u64,
};

fn quicHttpSink(raw_ctx: ?*anyopaque, _: u16, _: []const u8, body: []const u8) !void {
    const qctx: *QuicStreamSinkCtx = @ptrCast(@alignCast(raw_ctx.?));

    if (qctx.stream_id) |sid| {
        return qctx.conn.sendStreamReply(qctx.scratch, qctx.tx, qctx.peer, sid, body, true);
    }

    return qctx.conn.sendDatagramReply(qctx.scratch, qctx.tx, qctx.peer, body);
}

pub const QuicHandler = struct {
    pub const Context = QuicConfig;

    pub const State = struct {
        conns: std.HashMapUnmanaged(udp_reactor.PeerAddr, QuicConnection, udp_reactor.PeerAddrContext, std.hash_map.default_max_load_percentage) = .{},
    };
    pub fn init(_: Context, _: std.mem.Allocator) State {
        return .{};
    }
    pub fn deinit(_: Context, gpa: std.mem.Allocator, state: *State) void {
        var it = state.conns.valueIterator();

        while (it.next()) |conn| conn.deinit(gpa);

        state.conns.deinit(gpa);

        state.* = .{};
    }
    fn dispatchEvent(
        ctx: Context,
        gpa: std.mem.Allocator,
        scratch: *pool.WorkerScratch,
        tx: *udp_reactor.UdpTx,
        peer: udp_reactor.PeerAddr,
        conn: *QuicConnection,
        stream_id: ?u64,
        is_datagram: bool,
        fin: bool,
        payload: []const u8,
    ) void {
        const s_alloc = scratch.allocator();

        if (ctx.http_dispatch) |http_fn| {
            const parts = udp.splitRoutePayload(payload);

            const req = http1.HttpRequest{
                .method = .POST,
                .target = parts.path,
                .path = parts.path,
                .query = &.{},
                .raw_head = &.{},
                .body = parts.body,
                .socket_handle = 0,
                .keep_alive = true,
            };

            var sink_ctx = QuicStreamSinkCtx{
                .scratch = s_alloc,
                .tx = tx,
                .peer = peer,
                .conn = conn,
                .stream_id = if (is_datagram) null else stream_id,
            };

            var res = http1.HttpResponse{
                .conn = undefined,
                .gpa = gpa,
                .scratch = scratch,
                .keep_alive = true,
                .is_head = false,
                .datagram_sink = quicHttpSink,
                .datagram_ctx = &sink_ctx,
            };

            http_fn(ctx.user_ctx, s_alloc, &req, &res) catch {};

            if (!res.sent) {
                res.sendStatus(200, "OK") catch {};
            }

            return;
        }

        if (ctx.dispatch) |quic_fn| {
            const ev = QuicEvent{
                .stream_id = stream_id,
                .is_datagram = is_datagram,
                .fin = fin,
                .payload = payload,
                .peer = peer,
            };

            var res = QuicResponse{
                .gpa = gpa,
                .scratch = s_alloc,
                .tx = tx,
                .peer = peer,
                .conn = conn,
            };

            quic_fn(ctx.user_ctx, s_alloc, &ev, &res) catch {};
        }
    }
    pub fn onDatagram(
        ctx: Context,
        gpa: std.mem.Allocator,
        state: *State,
        peer: udp_reactor.PeerAddr,
        payload: []const u8,
        now_ms: u64,
        tx: *udp_reactor.UdpTx,
        scratch: *pool.WorkerScratch,
    ) void {
        const existing_dcid_len: usize = if (state.conns.get(peer)) |c| c.server_cid.len else 8;
        const pkt = parsePacket(payload, existing_dcid_len) catch return;
        const gop = state.conns.getOrPut(gpa, peer) catch return;

        if (!gop.found_existing) {
            if (!pkt.is_long) {
                _ = state.conns.remove(peer);

                return;
            }

            gop.value_ptr.* = QuicConnection.init(peer, pkt.scid, now_ms);
        }

        const conn = gop.value_ptr;

        conn.last_active_ms = now_ms;

        if (pkt.is_long and pkt.scid.len > 0 and conn.peer_cid_len == 0) {
            const cl = @min(pkt.scid.len, conn.peer_cid.len);

            conn.peer_cid_len = @intCast(cl);

            @memcpy(conn.peer_cid[0..cl], pkt.scid[0..cl]);
        }

        const s_alloc = scratch.allocator();
        var ack_sent_in_hs = false;

        if (pkt.is_long and pkt.long_type == .initial and !conn.handshake_done) {
            conn.handshake_done = true;
            ack_sent_in_hs = true;

            var hs_frames = std.ArrayList(u8).empty;

            // ACK received packet number + HANDSHAKE_DONE
            hs_frames.append(s_alloc, @intCast(FRAME_ACK)) catch return;
            appendVarInt(&hs_frames, s_alloc, pkt.pn) catch return;
            appendVarInt(&hs_frames, s_alloc, 0) catch return; // ack delay
            appendVarInt(&hs_frames, s_alloc, 0) catch return; // ack range count
            appendVarInt(&hs_frames, s_alloc, 0) catch return; // first ack range
            hs_frames.append(s_alloc, @intCast(FRAME_HANDSHAKE_DONE)) catch return;

            conn.next_pn += 1;

            const reply = buildLongPacket(
                s_alloc,
                .handshake,
                conn.peer_cid[0..conn.peer_cid_len],
                &conn.server_cid,
                conn.next_pn,
                hs_frames.items,
            ) catch return;

            tx.send(peer, reply) catch {};
        }

        var pos: usize = 0;
        const frames = pkt.frames_payload;
        var send_ack = false;

        while (pos < frames.len and !conn.closed) {
            const ft_var = decodeVarInt(frames[pos..]) catch break;
            pos += ft_var.bytes;
            const ft = ft_var.value;

            if (ft == FRAME_PADDING) continue;

            if (ft == FRAME_PING) {
                send_ack = true;

                continue;
            }

            if (ft == FRAME_ACK or ft == FRAME_ACK_ECN) {
                const largest = decodeVarInt(frames[pos..]) catch break;
                pos += largest.bytes;

                const delay = decodeVarInt(frames[pos..]) catch break;
                pos += delay.bytes;

                const rcount = decodeVarInt(frames[pos..]) catch break;

                pos += rcount.bytes;

                const first_r = decodeVarInt(frames[pos..]) catch break;

                pos += first_r.bytes;

                for (0..@as(usize, @intCast(rcount.value))) |_| {
                    const gap = decodeVarInt(frames[pos..]) catch break;
                    pos += gap.bytes;

                    const ar = decodeVarInt(frames[pos..]) catch break;

                    pos += ar.bytes;
                }

                if (ft == FRAME_ACK_ECN) {
                    for (0..3) |_| {
                        const ecn = decodeVarInt(frames[pos..]) catch break;

                        pos += ecn.bytes;
                    }
                }

                continue;
            }

            if (ft == FRAME_CRYPTO) {
                const off = decodeVarInt(frames[pos..]) catch break;
                pos += off.bytes;

                const clen = decodeVarInt(frames[pos..]) catch break;

                pos += clen.bytes;

                if (pos + clen.value > frames.len) break;

                pos += @intCast(clen.value);
                send_ack = true;

                continue;
            }

            if (ft == FRAME_MAX_DATA) {
                const md = decodeVarInt(frames[pos..]) catch break;

                pos += md.bytes;

                continue;
            }

            if (ft == FRAME_MAX_STREAM_DATA) {
                const sid = decodeVarInt(frames[pos..]) catch break;

                pos += sid.bytes;

                const msd = decodeVarInt(frames[pos..]) catch break;

                pos += msd.bytes;

                continue;
            }

            if (ft == FRAME_RESET_STREAM) {
                const sid = decodeVarInt(frames[pos..]) catch break;

                pos += sid.bytes;

                const err_c = decodeVarInt(frames[pos..]) catch break;

                pos += err_c.bytes;

                const fs = decodeVarInt(frames[pos..]) catch break;

                pos += fs.bytes;

                if (conn.streams.fetchRemove(sid.value)) |removed| {
                    var st = removed.value;

                    st.deinit(gpa);
                }

                continue;
            }

            if (ft == FRAME_CONNECTION_CLOSE or ft == FRAME_CONNECTION_CLOSE_APP) {
                conn.closed = true;

                break;
            }

            if (ft == FRAME_HANDSHAKE_DONE) continue;

            if (ft >= FRAME_STREAM_BASE and ft <= 0x0F) {
                const sid_v = decodeVarInt(frames[pos..]) catch break;
                pos += sid_v.bytes;
                const has_off = (ft & 0x04) != 0;
                const has_len = (ft & 0x02) != 0;
                const fin = (ft & 0x01) != 0;

                const off: usize = if (has_off) blk: {
                    const ov = decodeVarInt(frames[pos..]) catch break;
                    pos += ov.bytes;

                    break :blk @intCast(ov.value);
                } else 0;

                const dlen: usize = if (has_len) blk: {
                    const lv = decodeVarInt(frames[pos..]) catch break;

                    pos += lv.bytes;

                    break :blk @intCast(lv.value);
                } else frames.len - pos;

                if (pos + dlen > frames.len) break;

                const chunk = frames[pos .. pos + dlen];

                pos += dlen;

                const sgop = conn.streams.getOrPut(gpa, sid_v.value) catch break;

                if (!sgop.found_existing) sgop.value_ptr.* = .{};

                sgop.value_ptr.insertChunk(gpa, off, chunk, fin, ctx.max_stream_bytes) catch {
                    conn.closed = true;

                    break;
                };

                if (sgop.value_ptr.isComplete() and !sgop.value_ptr.dispatched) {
                    sgop.value_ptr.dispatched = true;

                    const foff = sgop.value_ptr.fin_offset.?;

                    dispatchEvent(ctx, gpa, scratch, tx, peer, conn, sid_v.value, false, true, sgop.value_ptr.buf.items[0..foff]);
                }

                continue;
            }

            if (ft == FRAME_DATAGRAM or ft == FRAME_DATAGRAM_LEN) {
                const dlen: usize = if (ft == FRAME_DATAGRAM_LEN) blk: {
                    const lv = decodeVarInt(frames[pos..]) catch break;

                    pos += lv.bytes;

                    break :blk @intCast(lv.value);
                } else frames.len - pos;

                if (pos + dlen > frames.len) break;

                const dgram = frames[pos .. pos + dlen];

                pos += dlen;

                dispatchEvent(ctx, gpa, scratch, tx, peer, conn, null, true, false, dgram);

                continue;
            }

            break;
        }

        if (send_ack and !ack_sent_in_hs and !conn.closed) {
            var ack_frames = std.ArrayList(u8).empty;

            ack_frames.append(s_alloc, @intCast(FRAME_ACK)) catch return;
            appendVarInt(&ack_frames, s_alloc, pkt.pn) catch return;
            appendVarInt(&ack_frames, s_alloc, 0) catch return;
            appendVarInt(&ack_frames, s_alloc, 0) catch return;
            appendVarInt(&ack_frames, s_alloc, 0) catch return;

            conn.next_pn += 1;

            const ack_pkt = buildShortPacket(s_alloc, conn.peer_cid[0..conn.peer_cid_len], conn.next_pn, ack_frames.items) catch return;

            tx.send(peer, ack_pkt) catch {};
        }

        if (conn.closed) {
            if (state.conns.fetchRemove(peer)) |removed| {
                var c = removed.value;

                c.deinit(gpa);
            }
        }
    }
    pub fn onTick(
        ctx: Context,
        gpa: std.mem.Allocator,
        state: *State,
        now_ms: u64,
        _: *udp_reactor.UdpTx,
        scratch: *pool.WorkerScratch,
    ) void {
        if (state.conns.count() == 0) return;

        const s_alloc = scratch.allocator();
        var expired = std.ArrayList(udp_reactor.PeerAddr).empty;
        var it = state.conns.iterator();

        while (it.next()) |entry| {
            if (now_ms -| entry.value_ptr.last_active_ms > ctx.idle_timeout_ms) {
                expired.append(s_alloc, entry.key_ptr.*) catch {};
            }
        }

        for (expired.items) |k| {
            if (state.conns.fetchRemove(k)) |removed| {
                var c = removed.value;

                c.deinit(gpa);
            }
        }
    }
};

pub fn serveQuic(
    gpa: std.mem.Allocator,
    listen_cfg: types.ListenConfig,
    quic_cfg: QuicConfig,
) !void {
    return udp_reactor.UdpReactor(QuicHandler).serve(gpa, listen_cfg, quic_cfg);
}

pub fn serveHttpAdapter(
    gpa: std.mem.Allocator,
    listen_cfg: types.ListenConfig,
    http_cfg: http1.Http1Config,
) !void {
    return serveQuic(gpa, listen_cfg, .{
        .max_stream_bytes = @max(http_cfg.max_body_bytes, 65536),
        .http_dispatch = http_cfg.dispatch,
        .user_ctx = http_cfg.user_ctx,
    });
}
