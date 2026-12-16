const std = @import("std");
const builtin = @import("builtin");
const types = @import("types.zig");
const pool = @import("pool.zig");
const reactor = @import("reactor.zig");
const http1 = @import("http1.zig");

pub const Framing = union(enum) {
    raw,
    length_prefixed_u32,
    delimiter: u8,
};

pub const TcpChunk = struct {
    payload: []const u8,
    socket_handle: usize,
    pub fn socketHandle(self: *const TcpChunk) ?std.Io.net.Socket.Handle {
        if (comptime builtin.os.tag == .windows) return null;

        return @intCast(self.socket_handle);
    }
};

pub const TcpResponse = struct {
    conn: *pool.Conn,
    gpa: std.mem.Allocator,
    pub fn sendRaw(self: *TcpResponse, data: []const u8) !void {
        if (data.len == 0) return;

        return http1.queueRawBytes(self.conn, self.gpa, &.{}, data);
    }
    pub fn sendLengthPrefixed(self: *TcpResponse, payload: []const u8) !void {
        var hdr: [4]u8 = undefined;

        std.mem.writeInt(u32, &hdr, @intCast(payload.len), .big);

        return http1.queueRawBytes(self.conn, self.gpa, &hdr, payload);
    }
    pub fn sendDelimited(self: *TcpResponse, payload: []const u8, delim: u8) !void {
        const tail = [_]u8{delim};

        try http1.queueRawBytes(self.conn, self.gpa, &.{}, payload);

        return http1.queueRawBytes(self.conn, self.gpa, &tail, &.{});
    }
    pub fn close(self: *TcpResponse) void {
        self.conn.close_after_write = true;
    }
};

pub const TcpDispatchFn = *const fn (
    user_ctx: ?*anyopaque,
    allocator: std.mem.Allocator,
    chunk: *const TcpChunk,
    res: *TcpResponse,
) anyerror!void;

pub const TcpConfig = struct {
    framing: Framing = .raw,
    max_frame_bytes: usize = 1048576,
    max_write_backlog_bytes: usize = 16 * 1048576,
    dispatch: ?TcpDispatchFn = null,
    http_dispatch: ?http1.DispatchFn = null,
    user_ctx: ?*anyopaque = null,
};

fn pendingWriteBytes(conn: *const pool.Conn) usize {
    const dyn = if (conn.dyn_write != null) conn.dyn_write_len - conn.dyn_write_sent else 0;
    const hdr = conn.write_len - conn.write_sent;
    const scat = if (conn.scatter_body) |sb| sb.len - conn.scatter_sent else 0;

    return dyn + hdr + scat;
}

pub const TcpHandler = struct {
    pub const Context = TcpConfig;

    pub const ConnState = struct {
        line_buf: std.ArrayList(u8) = .empty,
    };
    pub fn onAccept(_: Context, _: *pool.Conn, state: *ConnState) void {
        state.* = .{};
    }

    pub fn onClose(_: Context, gpa: std.mem.Allocator, _: *pool.Conn, state: *ConnState) void {
        state.line_buf.deinit(gpa);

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

        dispatchPayload(ctx, gpa, conn, scratch, dr[4..]);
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
        switch (ctx.framing) {
            .raw => {
                if (conn.read_len == 0 or conn.close_after_write) return;

                dispatchPayload(ctx, gpa, conn, scratch, conn.read_buf[0..conn.read_len]);

                conn.read_len = 0;
            },
            .length_prefixed_u32 => {
                while (conn.read_len >= 4 and !conn.close_after_write) {
                    const plen: usize = @intCast(std.mem.readInt(u32, conn.read_buf[0..4], .big));

                    if (plen > ctx.max_frame_bytes) {
                        conn.close_after_write = true;

                        return;
                    }

                    const total_len = std.math.add(usize, 4, plen) catch {
                        conn.close_after_write = true;

                        return;
                    };

                    if (total_len <= conn.read_len) {
                        dispatchPayload(ctx, gpa, conn, scratch, conn.read_buf[4..total_len]);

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

                    break;
                }
            },
            .delimiter => |delim| {
                while (conn.read_len > 0 and !conn.close_after_write) {
                    const buf = conn.read_buf[0..conn.read_len];

                    if (std.mem.indexOfScalar(u8, buf, delim)) |idx| {
                        if (state.line_buf.items.len > 0) {
                            if (idx > ctx.max_frame_bytes or state.line_buf.items.len > ctx.max_frame_bytes - idx) {
                                conn.close_after_write = true;

                                return;
                            }

                            state.line_buf.appendSlice(gpa, buf[0..idx]) catch {
                                conn.close_after_write = true;

                                return;
                            };

                            dispatchPayload(ctx, gpa, conn, scratch, state.line_buf.items);
                            state.line_buf.clearRetainingCapacity();
                        } else {
                            if (idx > ctx.max_frame_bytes) {
                                conn.close_after_write = true;

                                return;
                            }

                            dispatchPayload(ctx, gpa, conn, scratch, buf[0..idx]);
                        }

                        const rem = conn.read_len - (idx + 1);

                        if (rem > 0) {
                            std.mem.copyForwards(u8, conn.read_buf[0..rem], conn.read_buf[idx + 1 .. conn.read_len]);
                        }

                        conn.read_len = rem;

                        continue;
                    }

                    if (buf.len > ctx.max_frame_bytes or state.line_buf.items.len > ctx.max_frame_bytes - buf.len) {
                        conn.close_after_write = true;

                        return;
                    }

                    if (conn.read_len >= conn.read_buf.len) {
                        state.line_buf.appendSlice(gpa, buf) catch {
                            conn.close_after_write = true;

                            return;
                        };

                        conn.read_len = 0;
                    }

                    break;
                }
            },
        }
    }
    fn dispatchPayload(
        ctx: Context,
        gpa: std.mem.Allocator,
        conn: *pool.Conn,
        scratch: *pool.WorkerScratch,
        payload: []const u8,
    ) void {
        if (ctx.http_dispatch) |http_fn| {
            var path: []const u8 = "/";
            var body: []const u8 = payload;

            if (payload.len > 0 and payload[0] == '/') {
                if (std.mem.indexOfScalar(u8, payload, '\n')) |sep| {
                    path = payload[0..sep];
                    body = payload[sep + 1 ..];
                }
            }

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
                .wire_mode = .tcp_framed,
            };

            http_fn(ctx.user_ctx, scratch.allocator(), &req, &res) catch {
                conn.close_after_write = true;

                return;
            };

            if (!res.sent and !conn.close_after_write) {
                res.sendStatus(200, "OK") catch {};
            }

            if (!res.keep_alive) conn.close_after_write = true;

            return;
        }

        if (ctx.dispatch) |tcp_fn| {
            const chunk = TcpChunk{
                .payload = payload,
                .socket_handle = conn.os_handle,
            };

            var res = TcpResponse{
                .conn = conn,
                .gpa = gpa,
            };

            tcp_fn(ctx.user_ctx, scratch.allocator(), &chunk, &res) catch {
                conn.close_after_write = true;
            };
        }
    }
};

pub fn serveTcp(
    gpa: std.mem.Allocator,
    listen_cfg: types.ListenConfig,
    tcp_cfg: TcpConfig,
) !void {
    return reactor.Reactor(TcpHandler).serve(gpa, listen_cfg, tcp_cfg);
}

pub fn serveHttpAdapter(
    gpa: std.mem.Allocator,
    listen_cfg: types.ListenConfig,
    http_cfg: http1.Http1Config,
) !void {
    return serveTcp(gpa, listen_cfg, .{
        .framing = .length_prefixed_u32,
        .max_frame_bytes = http_cfg.max_body_bytes,
        .http_dispatch = http_cfg.dispatch,
        .user_ctx = http_cfg.user_ctx,
    });
}
