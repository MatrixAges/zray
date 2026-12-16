const std = @import("std");
const types = @import("types.zig");
const pool = @import("pool.zig");
const http1 = @import("http1.zig");
const udp_reactor = @import("udp_reactor.zig");
pub const PeerAddr = udp_reactor.PeerAddr;

pub const UdpDatagram = struct {
    peer: PeerAddr,
    payload: []const u8,
};

pub const UdpResponse = struct {
    tx: *udp_reactor.UdpTx,
    peer: PeerAddr,
    pub fn send(self: *UdpResponse, payload: []const u8) !void {
        return self.tx.send(self.peer, payload);
    }
};

pub const UdpDispatchFn = *const fn (
    user_ctx: ?*anyopaque,
    allocator: std.mem.Allocator,
    dgram: *const UdpDatagram,
    res: *UdpResponse,
) anyerror!void;

pub const UdpConfig = struct {
    dispatch: ?UdpDispatchFn = null,
    http_dispatch: ?http1.DispatchFn = null,
    user_ctx: ?*anyopaque = null,
};

pub const RouteParts = struct {
    path: []const u8,
    body: []const u8,
};

pub fn splitRoutePayload(payload: []const u8) RouteParts {
    if (payload.len > 0 and payload[0] == '/') {
        if (std.mem.indexOfScalar(u8, payload, '\n')) |sep| {
            return .{
                .path = payload[0..sep],
                .body = payload[sep + 1 ..],
            };
        }
    }

    return .{
        .path = "/",
        .body = payload,
    };
}

const HttpSinkCtx = struct {
    tx: *udp_reactor.UdpTx,
    peer: PeerAddr,
};

fn datagramHttpSink(
    raw_ctx: ?*anyopaque,
    _: u16,
    _: []const u8,
    body: []const u8,
) !void {
    const sctx: *HttpSinkCtx = @ptrCast(@alignCast(raw_ctx.?));

    return sctx.tx.send(sctx.peer, body);
}

pub fn dispatchHttpPayload(
    http_fn: http1.DispatchFn,
    user_ctx: ?*anyopaque,
    scratch: *pool.WorkerScratch,
    tx: *udp_reactor.UdpTx,
    peer: PeerAddr,
    payload: []const u8,
) void {
    const parts = splitRoutePayload(payload);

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

    var sink_ctx = HttpSinkCtx{ .tx = tx, .peer = peer };

    var res = http1.HttpResponse{
        .conn = undefined,
        .gpa = scratch.gpa,
        .scratch = scratch,
        .keep_alive = true,
        .is_head = false,
        .datagram_sink = datagramHttpSink,
        .datagram_ctx = &sink_ctx,
    };

    http_fn(user_ctx, scratch.allocator(), &req, &res) catch return;

    if (!res.sent) {
        res.sendStatus(200, "OK") catch {};
    }
}

pub const UdpHandler = struct {
    pub const Context = UdpConfig;
    pub const State = struct {};

    pub fn init(_: Context, _: std.mem.Allocator) State {
        return .{};
    }

    pub fn deinit(_: Context, _: std.mem.Allocator, _: *State) void {}

    pub fn onDatagram(
        ctx: Context,
        _: std.mem.Allocator,
        _: *State,
        peer: PeerAddr,
        payload: []const u8,
        _: u64,
        tx: *udp_reactor.UdpTx,
        scratch: *pool.WorkerScratch,
    ) void {
        if (ctx.http_dispatch) |http_fn| {
            dispatchHttpPayload(http_fn, ctx.user_ctx, scratch, tx, peer, payload);

            return;
        }

        if (ctx.dispatch) |udp_fn| {
            const dgram = UdpDatagram{
                .peer = peer,
                .payload = payload,
            };

            var res = UdpResponse{
                .tx = tx,
                .peer = peer,
            };

            udp_fn(ctx.user_ctx, scratch.allocator(), &dgram, &res) catch {};
        }
    }
    pub fn onTick(
        _: Context,
        _: std.mem.Allocator,
        _: *State,
        _: u64,
        _: *udp_reactor.UdpTx,
        _: *pool.WorkerScratch,
    ) void {}
};

pub fn serveUdp(
    gpa: std.mem.Allocator,
    listen_cfg: types.ListenConfig,
    udp_cfg: UdpConfig,
) !void {
    return udp_reactor.UdpReactor(UdpHandler).serve(gpa, listen_cfg, udp_cfg);
}

pub fn serveHttpAdapter(
    gpa: std.mem.Allocator,
    listen_cfg: types.ListenConfig,
    http_cfg: http1.Http1Config,
) !void {
    return serveUdp(gpa, listen_cfg, .{
        .http_dispatch = http_cfg.dispatch,
        .user_ctx = http_cfg.user_ctx,
    });
}
