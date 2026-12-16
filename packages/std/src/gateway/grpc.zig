const std = @import("std");
const builtin = @import("builtin");
const types = @import("types.zig");
const pool = @import("pool.zig");
const reactor = @import("reactor.zig");
const http1 = @import("http1.zig");
const h2_hpack = @import("h2_hpack.zig");

pub const GrpcStatus = enum(u8) {
    ok = 0,
    cancelled = 1,
    unknown = 2,
    invalid_argument = 3,
    deadline_exceeded = 4,
    not_found = 5,
    already_exists = 6,
    permission_denied = 7,
    resource_exhausted = 8,
    failed_precondition = 9,
    aborted = 10,
    out_of_range = 11,
    unimplemented = 12,
    internal = 13,
    unavailable = 14,
    data_loss = 15,
    unauthenticated = 16,
};

pub const GrpcRequest = struct {
    stream_id: u31,
    method: []const u8,
    path: []const u8,
    authority: []const u8,
    content_type: []const u8,
    payload: []const u8,
    has_message: bool,
    end_stream: bool,
    socket_handle: usize,
    pub fn socketHandle(self: *const GrpcRequest) ?std.Io.net.Socket.Handle {
        if (comptime builtin.os.tag == .windows) return null;

        return @intCast(self.socket_handle);
    }
};

pub const GrpcResponse = struct {
    conn: *pool.Conn,
    gpa: std.mem.Allocator,
    stream_id: u31,
    max_frame_size: usize,
    headers_sent: *bool,
    finished: *bool,
    pub fn sendHeaders(self: *GrpcResponse, extra: []const h2_hpack.HeaderField) !void {
        if (self.headers_sent.* or self.finished.*) return;

        self.headers_sent.* = true;

        var hdr_buf: [512]u8 = undefined;
        const block = try h2_hpack.encodeResponseHeaders(&hdr_buf, 200, "application/grpc", extra);

        return http1.queueH2Frame(self.conn, self.gpa, .headers, h2_hpack.FLAG_END_HEADERS, self.stream_id, block);
    }
    pub fn sendMessage(self: *GrpcResponse, payload: []const u8) !void {
        if (self.finished.*) return;
        if (!self.headers_sent.*) try self.sendHeaders(&.{});

        return http1.queueGrpcData(self.conn, self.gpa, self.stream_id, self.max_frame_size, false, payload);
    }
    pub fn finish(self: *GrpcResponse, status: GrpcStatus, message: []const u8) !void {
        if (self.finished.*) return;
        if (!self.headers_sent.*) try self.sendHeaders(&.{});

        self.finished.* = true;

        var tr_buf: [256]u8 = undefined;
        const tr_block = try h2_hpack.encodeGrpcTrailers(&tr_buf, @backingInt(status), message);

        return http1.queueH2Frame(
            self.conn,
            self.gpa,
            .headers,
            h2_hpack.FLAG_END_STREAM | h2_hpack.FLAG_END_HEADERS,
            self.stream_id,
            tr_block,
        );
    }
};

pub const GrpcDispatchFn = *const fn (
    user_ctx: ?*anyopaque,
    allocator: std.mem.Allocator,
    req: *const GrpcRequest,
    res: *GrpcResponse,
) anyerror!void;

pub const GrpcConfig = struct {
    max_message_bytes: usize = 4 * 1024 * 1024,
    max_concurrent_streams: u32 = 128,
    max_write_backlog_bytes: usize = 16 * 1048576,
    dispatch: ?GrpcDispatchFn = null,
    http_dispatch: ?http1.DispatchFn = null,
    user_ctx: ?*anyopaque = null,
};

const StreamState = struct {
    id: u31,
    method: []u8 = &.{},
    path: []u8 = &.{},
    authority: []u8 = &.{},
    content_type: []u8 = &.{},
    data_buf: std.ArrayList(u8) = .empty,
    end_stream_received: bool = false,
    headers_sent: bool = false,
    finished: bool = false,
    dispatched_any: bool = false,
    fn deinit(self: *StreamState, gpa: std.mem.Allocator) void {
        if (self.method.len > 0) gpa.free(self.method);
        if (self.path.len > 0) gpa.free(self.path);
        if (self.authority.len > 0) gpa.free(self.authority);
        if (self.content_type.len > 0) gpa.free(self.content_type);

        self.data_buf.deinit(gpa);

        self.* = undefined;
    }
};

fn pendingWriteBytes(conn: *const pool.Conn) usize {
    const dyn = if (conn.dyn_write != null) conn.dyn_write_len - conn.dyn_write_sent else 0;
    const hdr = conn.write_len - conn.write_sent;
    const scat = if (conn.scatter_body) |sb| sb.len - conn.scatter_sent else 0;

    return dyn + hdr + scat;
}

pub const GrpcHandler = struct {
    pub const Context = GrpcConfig;

    pub const ConnState = struct {
        preface_done: bool = false,
        hpack: h2_hpack.DynamicTable = .{},
        peer_max_frame_size: usize = h2_hpack.DEFAULT_MAX_FRAME_SIZE,
        last_stream_id: u31 = 0,
        continuation_stream: u31 = 0,
        continuation_end_stream: bool = false,
        continuation_buf: std.ArrayList(u8) = .empty,
        streams: std.ArrayList(StreamState) = .empty,
        large_hdr: h2_hpack.FrameHeader = undefined,
    };

    pub fn onAccept(_: Context, _: *pool.Conn, state: *ConnState) void {
        state.* = .{};
    }
    pub fn onClose(_: Context, gpa: std.mem.Allocator, _: *pool.Conn, state: *ConnState) void {
        state.hpack.deinit(gpa);
        state.continuation_buf.deinit(gpa);

        for (state.streams.items) |*st| st.deinit(gpa);

        state.streams.deinit(gpa);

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
    fn finishLargeFrame(
        ctx: Context,
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        state: *ConnState,
        scratch: *pool.WorkerScratch,
    ) void {
        const dr = conn.dyn_read orelse return;

        if (dr.len >= h2_hpack.FRAME_HEADER_LEN) {
            handleFrame(ctx, gpa, conn, state, scratch, state.large_hdr, dr[h2_hpack.FRAME_HEADER_LEN..]);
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
    fn sendGoaway(gpa: std.mem.Allocator, conn: *pool.Conn, last_stream_id: u31, err_code: u32) void {
        var payload: [8]u8 = undefined;

        std.mem.writeInt(u32, payload[0..4], @as(u32, last_stream_id), .big);
        std.mem.writeInt(u32, payload[4..8], err_code, .big);
        http1.queueH2Frame(conn, gpa, .goaway, 0, 0, &payload) catch {};

        conn.close_after_write = true;
    }

    fn processBuffered(
        ctx: Context,
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        state: *ConnState,
        scratch: *pool.WorkerScratch,
    ) void {
        if (!state.preface_done) {
            if (conn.read_len < h2_hpack.CLIENT_PREFACE.len) return;

            if (!std.mem.eql(u8, conn.read_buf[0..h2_hpack.CLIENT_PREFACE.len], h2_hpack.CLIENT_PREFACE)) {
                conn.close_after_write = true;

                return;
            }

            const rem = conn.read_len - h2_hpack.CLIENT_PREFACE.len;

            if (rem > 0) {
                std.mem.copyForwards(u8, conn.read_buf[0..rem], conn.read_buf[h2_hpack.CLIENT_PREFACE.len..conn.read_len]);
            }

            conn.read_len = rem;
            state.preface_done = true;
            var settings_payload: [18]u8 = undefined;

            std.mem.writeInt(u16, settings_payload[0..2], 0x0003, .big);
            std.mem.writeInt(u32, settings_payload[2..6], ctx.max_concurrent_streams, .big);
            std.mem.writeInt(u16, settings_payload[6..8], 0x0004, .big);
            std.mem.writeInt(u32, settings_payload[8..12], 1048576, .big);
            std.mem.writeInt(u16, settings_payload[12..14], 0x0005, .big);
            std.mem.writeInt(u32, settings_payload[14..18], h2_hpack.DEFAULT_MAX_FRAME_SIZE, .big);

            http1.queueH2Frame(conn, gpa, .settings, 0, 0, &settings_payload) catch {
                conn.close_after_write = true;

                return;
            };

            var win_payload: [4]u8 = undefined;

            std.mem.writeInt(u32, &win_payload, 1048576 - @as(u32, h2_hpack.DEFAULT_WINDOW_SIZE), .big);

            http1.queueH2Frame(conn, gpa, .window_update, 0, 0, &win_payload) catch {
                conn.close_after_write = true;

                return;
            };
        }

        while (conn.read_len >= h2_hpack.FRAME_HEADER_LEN and !conn.close_after_write) {
            const fh = h2_hpack.parseFrameHeader(conn.read_buf[0..conn.read_len]) orelse break;

            if (fh.length > h2_hpack.DEFAULT_MAX_FRAME_SIZE) {
                sendGoaway(gpa, conn, state.last_stream_id, 0x6);

                return;
            }

            const total_len = h2_hpack.FRAME_HEADER_LEN + @as(usize, fh.length);

            if (total_len <= conn.read_len) {
                handleFrame(ctx, gpa, conn, state, scratch, fh, conn.read_buf[h2_hpack.FRAME_HEADER_LEN..total_len]);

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
            state.large_hdr = fh;

            break;
        }
    }
    fn findStreamIndex(state: *const ConnState, stream_id: u31) ?usize {
        for (state.streams.items, 0..) |st, idx| {
            if (st.id == stream_id) return idx;
        }

        return null;
    }
    fn removeStream(gpa: std.mem.Allocator, state: *ConnState, idx: usize) void {
        var removed = state.streams.swapRemove(idx);

        removed.deinit(gpa);
    }
    fn stripPadding(flags: u8, payload: []const u8) ![]const u8 {
        if ((flags & h2_hpack.FLAG_PADDED) == 0) return payload;
        if (payload.len == 0) return error.ProtocolError;

        const pad_len: usize = payload[0];

        if (1 + pad_len > payload.len) return error.ProtocolError;

        return payload[1 .. payload.len - pad_len];
    }
    fn handleFrame(
        ctx: Context,
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        state: *ConnState,
        scratch: *pool.WorkerScratch,
        fh: h2_hpack.FrameHeader,
        payload: []const u8,
    ) void {
        if (state.continuation_stream != 0 and
            (fh.frame_type != .continuation or fh.stream_id != state.continuation_stream))
        {
            sendGoaway(gpa, conn, state.last_stream_id, 0x1);

            return;
        }

        switch (fh.frame_type) {
            .settings => {
                if (fh.stream_id != 0) {
                    sendGoaway(gpa, conn, state.last_stream_id, 0x1);

                    return;
                }

                if ((fh.flags & h2_hpack.FLAG_ACK) != 0) {
                    if (payload.len != 0) sendGoaway(gpa, conn, state.last_stream_id, 0x6);

                    return;
                }

                if (payload.len % 6 != 0) {
                    sendGoaway(gpa, conn, state.last_stream_id, 0x6);

                    return;
                }

                var i: usize = 0;

                while (i < payload.len) : (i += 6) {
                    const id = std.mem.readInt(u16, payload[i..][0..2], .big);
                    const val = std.mem.readInt(u32, payload[i + 2 ..][0..4], .big);

                    if (id == 0x0005) {
                        if (val < h2_hpack.DEFAULT_MAX_FRAME_SIZE or val > h2_hpack.MAX_FRAME_SIZE_LIMIT) {
                            sendGoaway(gpa, conn, state.last_stream_id, 0x1);

                            return;
                        }

                        state.peer_max_frame_size = val;
                    }
                }

                http1.queueH2Frame(conn, gpa, .settings, h2_hpack.FLAG_ACK, 0, &.{}) catch {
                    conn.close_after_write = true;
                };
            },
            .ping => {
                if (fh.stream_id != 0 or payload.len != 8) {
                    sendGoaway(gpa, conn, state.last_stream_id, 0x6);

                    return;
                }

                if ((fh.flags & h2_hpack.FLAG_ACK) == 0) {
                    http1.queueH2Frame(conn, gpa, .ping, h2_hpack.FLAG_ACK, 0, payload) catch {
                        conn.close_after_write = true;
                    };
                }
            },
            .window_update => {
                if (payload.len != 4) {
                    sendGoaway(gpa, conn, state.last_stream_id, 0x6);

                    return;
                }

                const inc = std.mem.readInt(u32, payload[0..4], .big) & 0x7FFF_FFFF;

                if (inc == 0) sendGoaway(gpa, conn, state.last_stream_id, 0x1);
            },
            .priority => {
                if (fh.stream_id == 0 or payload.len != 5) {
                    sendGoaway(gpa, conn, state.last_stream_id, 0x6);
                }
            },
            .rst_stream => {
                if (fh.stream_id == 0 or payload.len != 4) {
                    sendGoaway(gpa, conn, state.last_stream_id, 0x6);

                    return;
                }

                if (findStreamIndex(state, fh.stream_id)) |idx| {
                    removeStream(gpa, state, idx);
                }
            },
            .goaway => {
                conn.close_after_write = true;
            },
            .headers => {
                if (fh.stream_id == 0 or (fh.stream_id & 1) == 0) {
                    sendGoaway(gpa, conn, state.last_stream_id, 0x1);

                    return;
                }

                var frag = stripPadding(fh.flags, payload) catch {
                    sendGoaway(gpa, conn, state.last_stream_id, 0x1);

                    return;
                };

                if ((fh.flags & h2_hpack.FLAG_PRIORITY) != 0) {
                    if (frag.len < 5) {
                        sendGoaway(gpa, conn, state.last_stream_id, 0x6);

                        return;
                    }

                    frag = frag[5..];
                }

                const end_headers = (fh.flags & h2_hpack.FLAG_END_HEADERS) != 0;
                const end_stream = (fh.flags & h2_hpack.FLAG_END_STREAM) != 0;

                if (!end_headers) {
                    state.continuation_stream = fh.stream_id;
                    state.continuation_end_stream = end_stream;

                    state.continuation_buf.clearRetainingCapacity();

                    state.continuation_buf.appendSlice(gpa, frag) catch {
                        conn.close_after_write = true;
                    };

                    return;
                }

                finishHeaderBlock(ctx, gpa, conn, state, scratch, fh.stream_id, end_stream, frag);
            },
            .continuation => {
                state.continuation_buf.appendSlice(gpa, payload) catch {
                    conn.close_after_write = true;

                    return;
                };

                if ((fh.flags & h2_hpack.FLAG_END_HEADERS) == 0) return;

                const sid = state.continuation_stream;
                const es = state.continuation_end_stream;
                state.continuation_stream = 0;

                finishHeaderBlock(ctx, gpa, conn, state, scratch, sid, es, state.continuation_buf.items);
                state.continuation_buf.clearRetainingCapacity();
            },
            .data => {
                handleDataFrame(ctx, gpa, conn, state, scratch, fh, payload);
            },
            else => {},
        }
    }

    fn finishHeaderBlock(
        ctx: Context,
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        state: *ConnState,
        scratch: *pool.WorkerScratch,
        stream_id: u31,
        end_stream: bool,
        block: []const u8,
    ) void {
        var fields = std.ArrayList(h2_hpack.HeaderField).empty;

        h2_hpack.decodeHeaderBlock(gpa, scratch.allocator(), &state.hpack, block, &fields) catch {
            sendGoaway(gpa, conn, state.last_stream_id, 0x9);

            return;
        };

        const idx = findStreamIndex(state, stream_id) orelse blk: {
            if (stream_id <= state.last_stream_id or state.streams.items.len >= ctx.max_concurrent_streams) {
                var rst: [4]u8 = undefined;

                std.mem.writeInt(u32, &rst, 0x7, .big);

                http1.queueH2Frame(conn, gpa, .rst_stream, 0, stream_id, &rst) catch {
                    conn.close_after_write = true;
                };

                return;
            }

            state.last_stream_id = stream_id;

            state.streams.append(gpa, .{ .id = stream_id }) catch {
                conn.close_after_write = true;

                return;
            };

            break :blk state.streams.items.len - 1;
        };

        const st = &state.streams.items[idx];

        for (fields.items) |f| {
            if (std.mem.eql(u8, f.name, ":method") and st.method.len == 0) {
                st.method = gpa.dupe(u8, f.value) catch {
                    conn.close_after_write = true;

                    return;
                };
            } else if (std.mem.eql(u8, f.name, ":path") and st.path.len == 0) {
                st.path = gpa.dupe(u8, f.value) catch {
                    conn.close_after_write = true;

                    return;
                };
            } else if (std.mem.eql(u8, f.name, ":authority") and st.authority.len == 0) {
                st.authority = gpa.dupe(u8, f.value) catch {
                    conn.close_after_write = true;

                    return;
                };
            } else if (std.mem.eql(u8, f.name, "content-type") and st.content_type.len == 0) {
                st.content_type = gpa.dupe(u8, f.value) catch {
                    conn.close_after_write = true;

                    return;
                };
            }
        }

        if (end_stream) {
            st.end_stream_received = true;

            dispatchStream(ctx, gpa, conn, state, scratch, idx);
        }
    }
    fn handleDataFrame(
        ctx: Context,
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        state: *ConnState,
        scratch: *pool.WorkerScratch,
        fh: h2_hpack.FrameHeader,
        payload: []const u8,
    ) void {
        if (fh.stream_id == 0) {
            sendGoaway(gpa, conn, state.last_stream_id, 0x1);

            return;
        }

        const data_slice = stripPadding(fh.flags, payload) catch {
            sendGoaway(gpa, conn, state.last_stream_id, 0x1);

            return;
        };

        const end_stream = (fh.flags & h2_hpack.FLAG_END_STREAM) != 0;

        if (payload.len > 0) {
            var win: [4]u8 = undefined;

            std.mem.writeInt(u32, &win, @intCast(payload.len), .big);

            http1.queueH2Frame(conn, gpa, .window_update, 0, 0, &win) catch {
                conn.close_after_write = true;

                return;
            };

            if (!end_stream) {
                http1.queueH2Frame(conn, gpa, .window_update, 0, fh.stream_id, &win) catch {
                    conn.close_after_write = true;

                    return;
                };
            }
        }

        const idx = findStreamIndex(state, fh.stream_id) orelse {
            var rst: [4]u8 = undefined;

            std.mem.writeInt(u32, &rst, 0x5, .big);

            http1.queueH2Frame(conn, gpa, .rst_stream, 0, fh.stream_id, &rst) catch {
                conn.close_after_write = true;
            };

            return;
        };

        const st = &state.streams.items[idx];

        if (st.data_buf.items.len + data_slice.len > ctx.max_message_bytes) {
            removeStream(gpa, state, idx);

            var rst: [4]u8 = undefined;

            std.mem.writeInt(u32, &rst, 0xB, .big);

            http1.queueH2Frame(conn, gpa, .rst_stream, 0, fh.stream_id, &rst) catch {
                conn.close_after_write = true;
            };

            return;
        }

        if (data_slice.len > 0) {
            st.data_buf.appendSlice(gpa, data_slice) catch {
                conn.close_after_write = true;

                return;
            };
        }

        if (end_stream) st.end_stream_received = true;

        dispatchStream(ctx, gpa, conn, state, scratch, idx);
    }

    fn dispatchStream(
        ctx: Context,
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        state: *ConnState,
        scratch: *pool.WorkerScratch,
        stream_idx: usize,
    ) void {
        const st = &state.streams.items[stream_idx];

        if (ctx.http_dispatch) |http_fn| {
            if (!st.end_stream_received) return;

            var body: []const u8 = &.{};

            if (st.data_buf.items.len > 0) {
                const frame = (h2_hpack.parseGrpcFrame(st.data_buf.items, ctx.max_message_bytes) catch {
                    var res = http1.HttpResponse{
                        .conn = conn,
                        .gpa = gpa,
                        .scratch = scratch,
                        .keep_alive = true,
                        .is_head = false,
                        .wire_mode = .grpc_unary,
                        .grpc_stream_id = st.id,
                        .grpc_max_frame_size = state.peer_max_frame_size,
                    };

                    res.send(400, "Bad Request", &.{}, "invalid grpc frame") catch {};
                    removeStream(gpa, state, stream_idx);

                    return;
                }) orelse {
                    var res = http1.HttpResponse{
                        .conn = conn,
                        .gpa = gpa,
                        .scratch = scratch,
                        .keep_alive = true,
                        .is_head = false,
                        .wire_mode = .grpc_unary,
                        .grpc_stream_id = st.id,
                        .grpc_max_frame_size = state.peer_max_frame_size,
                    };

                    res.send(400, "Bad Request", &.{}, "truncated grpc frame") catch {};
                    removeStream(gpa, state, stream_idx);

                    return;
                };

                body = frame.payload;
            }

            const path = if (st.path.len > 0) st.path else "/";

            const req = http1.HttpRequest{
                .method = .POST,
                .target = path,
                .path = path,
                .query = &.{},
                .raw_head = &.{},
                .body = body,
                .socket_handle = conn.os_handle,
                .keep_alive = true,
            };

            var res = http1.HttpResponse{
                .conn = conn,
                .gpa = gpa,
                .scratch = scratch,
                .keep_alive = true,
                .is_head = false,
                .wire_mode = .grpc_unary,
                .grpc_stream_id = st.id,
                .grpc_max_frame_size = state.peer_max_frame_size,
            };

            http_fn(ctx.user_ctx, scratch.allocator(), &req, &res) catch {
                if (!res.sent) {
                    res.send(500, "Internal Error", &.{}, "internal error") catch {};
                }

                removeStream(gpa, state, stream_idx);

                return;
            };

            if (!res.sent and !conn.close_after_write) {
                res.sendStatus(200, "OK") catch {};
            }

            removeStream(gpa, state, stream_idx);

            return;
        }

        if (ctx.dispatch) |grpc_fn| {
            var consumed: usize = 0;

            while (consumed < st.data_buf.items.len) {
                const frame = (h2_hpack.parseGrpcFrame(st.data_buf.items[consumed..], ctx.max_message_bytes) catch {
                    var res = GrpcResponse{
                        .conn = conn,
                        .gpa = gpa,
                        .stream_id = st.id,
                        .max_frame_size = state.peer_max_frame_size,
                        .headers_sent = &st.headers_sent,
                        .finished = &st.finished,
                    };

                    res.finish(.invalid_argument, "invalid grpc frame") catch {};
                    removeStream(gpa, state, stream_idx);

                    return;
                }) orelse break;

                consumed += frame.total_len;
                st.dispatched_any = true;
                const is_final = st.end_stream_received and consumed == st.data_buf.items.len;

                const req = GrpcRequest{
                    .stream_id = st.id,
                    .method = st.method,
                    .path = st.path,
                    .authority = st.authority,
                    .content_type = st.content_type,
                    .payload = frame.payload,
                    .has_message = true,
                    .end_stream = is_final,
                    .socket_handle = conn.os_handle,
                };

                var res = GrpcResponse{
                    .conn = conn,
                    .gpa = gpa,
                    .stream_id = st.id,
                    .max_frame_size = state.peer_max_frame_size,
                    .headers_sent = &st.headers_sent,
                    .finished = &st.finished,
                };

                grpc_fn(ctx.user_ctx, scratch.allocator(), &req, &res) catch {
                    if (!st.finished) res.finish(.internal, "internal error") catch {};

                    removeStream(gpa, state, stream_idx);

                    return;
                };
            }

            if (consumed > 0) {
                const rem = st.data_buf.items.len - consumed;

                if (rem > 0) {
                    std.mem.copyForwards(u8, st.data_buf.items[0..rem], st.data_buf.items[consumed..]);
                }

                st.data_buf.items.len = rem;
            }

            if (st.end_stream_received) {
                if (!st.finished and (!st.dispatched_any or st.data_buf.items.len == 0)) {
                    const req = GrpcRequest{
                        .stream_id = st.id,
                        .method = st.method,
                        .path = st.path,
                        .authority = st.authority,
                        .content_type = st.content_type,
                        .payload = &.{},
                        .has_message = false,
                        .end_stream = true,
                        .socket_handle = conn.os_handle,
                    };

                    var res = GrpcResponse{
                        .conn = conn,
                        .gpa = gpa,
                        .stream_id = st.id,
                        .max_frame_size = state.peer_max_frame_size,
                        .headers_sent = &st.headers_sent,
                        .finished = &st.finished,
                    };

                    grpc_fn(ctx.user_ctx, scratch.allocator(), &req, &res) catch {
                        if (!st.finished) res.finish(.internal, "internal error") catch {};
                    };

                    if (!st.finished) res.finish(.ok, "") catch {};
                }

                removeStream(gpa, state, stream_idx);
            }
        }
    }
};

pub fn serveGrpc(
    gpa: std.mem.Allocator,
    listen_cfg: types.ListenConfig,
    grpc_cfg: GrpcConfig,
) !void {
    return reactor.Reactor(GrpcHandler).serve(gpa, listen_cfg, grpc_cfg);
}

pub fn serveHttpAdapter(
    gpa: std.mem.Allocator,
    listen_cfg: types.ListenConfig,
    http_cfg: http1.Http1Config,
) !void {
    return serveGrpc(gpa, listen_cfg, .{
        .max_message_bytes = @max(http_cfg.max_body_bytes + 64, 65536),
        .http_dispatch = http_cfg.dispatch,
        .user_ctx = http_cfg.user_ctx,
    });
}
