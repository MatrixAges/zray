const http1_mod = @import("http1.zig");
const types_mod = @import("types.zig");
pub const types = types_mod;
pub const pool = @import("pool.zig");
pub const reactor = @import("reactor.zig");
pub const http1_parse = @import("http1_parse.zig");
pub const http1 = http1_mod;
pub const ws_codec = @import("ws_codec.zig");
pub const websocket = @import("websocket.zig");
pub const tcp = @import("tcp.zig");
pub const mqtt_codec = @import("mqtt_codec.zig");
pub const mqtt = @import("mqtt.zig");
pub const h2_hpack = @import("h2_hpack.zig");
pub const grpc = @import("grpc.zig");
pub const udp_reactor = @import("udp_reactor.zig");
pub const udp = @import("udp.zig");
pub const kcp = @import("kcp.zig");
pub const quic = @import("quic.zig");
pub const pqc = @import("pqc.zig");
pub const pqc_overlay = @import("pqc_overlay.zig");
pub const tls_pqc = @import("tls_pqc.zig");
pub const ReadAction = types.ReadAction;
pub const WriteAction = types.WriteAction;
pub const BackendMode = types.BackendMode;
pub const ListenAddr = types.ListenAddr;
pub const ServerControl = types.ServerControl;
pub const ListenConfig = types.ListenConfig;
pub const Conn = pool.Conn;
pub const ConnChunk = pool.ConnChunk;
pub const ChunkedConnPool = pool.ChunkedConnPool;
pub const WorkerScratch = pool.WorkerScratch;
pub const LimitedAllocator = pool.LimitedAllocator;
pub const Reactor = reactor.Reactor;
pub const Method = http1.Method;
pub const Header = http1.Header;
pub const WireMode = http1.WireMode;
pub const HttpRequest = http1.HttpRequest;
pub const HttpResponse = http1.HttpResponse;
pub const DispatchFn = http1.DispatchFn;
pub const Http1Config = http1.Http1Config;
pub const Http1Handler = http1.Http1Handler;
pub const serveHttp = http1.serveHttp;
pub const WsOpcode = websocket.Opcode;
pub const WsCloseCode = websocket.CloseCode;
pub const WsMessage = websocket.WsMessage;
pub const WsResponse = websocket.WsResponse;
pub const WsDispatchFn = websocket.WsDispatchFn;
pub const WsConfig = websocket.WsConfig;
pub const WebSocketHandler = websocket.WebSocketHandler;
pub const serveWebSocket = websocket.serveWebSocket;
pub const TcpFraming = tcp.Framing;
pub const TcpChunk = tcp.TcpChunk;
pub const TcpResponse = tcp.TcpResponse;
pub const TcpDispatchFn = tcp.TcpDispatchFn;
pub const TcpConfig = tcp.TcpConfig;
pub const TcpHandler = tcp.TcpHandler;
pub const serveTcp = tcp.serveTcp;
pub const MqttProtocolVersion = mqtt.ProtocolVersion;
pub const MqttPublishMessage = mqtt.PublishMessage;
pub const MqttResponse = mqtt.MqttResponse;
pub const MqttDispatchFn = mqtt.MqttDispatchFn;
pub const MqttConfig = mqtt.MqttConfig;
pub const MqttHandler = mqtt.MqttHandler;
pub const serveMqtt = mqtt.serveMqtt;
pub const GrpcStatus = grpc.GrpcStatus;
pub const GrpcRequest = grpc.GrpcRequest;
pub const GrpcResponse = grpc.GrpcResponse;
pub const GrpcDispatchFn = grpc.GrpcDispatchFn;
pub const GrpcConfig = grpc.GrpcConfig;
pub const GrpcHandler = grpc.GrpcHandler;
pub const serveGrpc = grpc.serveGrpc;
pub const PeerAddr = udp_reactor.PeerAddr;
pub const UdpTx = udp_reactor.UdpTx;
pub const UdpReactor = udp_reactor.UdpReactor;
pub const UdpDatagram = udp.UdpDatagram;
pub const UdpResponse = udp.UdpResponse;
pub const UdpDispatchFn = udp.UdpDispatchFn;
pub const UdpConfig = udp.UdpConfig;
pub const UdpHandler = udp.UdpHandler;
pub const serveUdp = udp.serveUdp;
pub const KcpMessage = kcp.KcpMessage;
pub const KcpResponse = kcp.KcpResponse;
pub const KcpDispatchFn = kcp.KcpDispatchFn;
pub const KcpConfig = kcp.KcpConfig;
pub const KcpHandler = kcp.KcpHandler;
pub const serveKcp = kcp.serveKcp;
pub const QuicEvent = quic.QuicEvent;
pub const QuicResponse = quic.QuicResponse;
pub const QuicDispatchFn = quic.QuicDispatchFn;
pub const QuicConfig = quic.QuicConfig;
pub const QuicHandler = quic.QuicHandler;
pub const serveQuic = quic.serveQuic;
pub const PqcSecurityMode = pqc.SecurityMode;
pub const PqcKemAlgorithm = pqc.KemAlgorithm;
pub const PqcSignatureAlgorithm = pqc.SignatureAlgorithm;
pub const PqcCipherSuite = pqc.CipherSuite;
pub const PqcSessionKeys = pqc.SessionKeys;
pub const OverlayFrameType = pqc_overlay.FrameType;
pub const OverlayConfig = pqc_overlay.OverlayConfig;
pub const ProtocolOverlay = pqc_overlay.ProtocolOverlay;
pub const PqcClient = pqc_overlay.PqcClient;
pub const TlsCipherSuite = tls_pqc.TlsCipherSuite;
pub const TlsServerConfig = tls_pqc.TlsServerConfig;
pub const TlsPqcClient = tls_pqc.TlsPqcClient;
pub const TlsPqcHandler = tls_pqc.TlsPqcHandler;
pub const serveTlsHttp = tls_pqc.serveTlsHttp;

/// Statically dispatches Gateway execution for comptime `protocol` ("http", "websocket", "tcp", "mqtt", "grpc", "udp", "kcp", or "quic").
pub fn serve(
    gpa: @import("std").mem.Allocator,
    listen_cfg: types_mod.ListenConfig,
    comptime protocol: []const u8,
    http_cfg: http1_mod.Http1Config,
) !void {
    if (comptime @import("std").mem.eql(u8, protocol, "websocket")) {
        return websocket.serveHttpAdapter(gpa, listen_cfg, http_cfg);
    }

    if (comptime @import("std").mem.eql(u8, protocol, "tcp")) {
        return tcp.serveHttpAdapter(gpa, listen_cfg, http_cfg);
    }

    if (comptime @import("std").mem.eql(u8, protocol, "mqtt")) {
        return mqtt.serveHttpAdapter(gpa, listen_cfg, http_cfg);
    }

    if (comptime @import("std").mem.eql(u8, protocol, "grpc")) {
        return grpc.serveHttpAdapter(gpa, listen_cfg, http_cfg);
    }

    if (comptime @import("std").mem.eql(u8, protocol, "udp")) {
        return udp.serveHttpAdapter(gpa, listen_cfg, http_cfg);
    }

    if (comptime @import("std").mem.eql(u8, protocol, "kcp")) {
        return kcp.serveHttpAdapter(gpa, listen_cfg, http_cfg);
    }

    if (comptime @import("std").mem.eql(u8, protocol, "quic")) {
        return quic.serveHttpAdapter(gpa, listen_cfg, http_cfg);
    }

    return http1_mod.serveHttp(gpa, listen_cfg, http_cfg);
}

/// Statically dispatches Gateway execution with optional comptime `security` mode.
/// When `security == .none`, routes directly to `serve` with zero overlay overhead.
pub fn serveWithOverlay(
    gpa: @import("std").mem.Allocator,
    listen_cfg: types_mod.ListenConfig,
    comptime protocol: []const u8,
    comptime security: pqc.SecurityMode,
    http_cfg: http1_mod.Http1Config,
    overlay_cfg: pqc_overlay.OverlayConfig,
) !void {
    if (comptime security == .none) {
        return serve(gpa, listen_cfg, protocol, http_cfg);
    }

    if (comptime security == .pqc_envelope) {
        var overlay = try pqc_overlay.ProtocolOverlay.init(gpa, overlay_cfg, http_cfg);

        defer overlay.deinit();

        return serve(gpa, listen_cfg, protocol, overlay.wrappedHttpConfig());
    }

    if (comptime @import("std").mem.eql(u8, protocol, "http")) {
        return tls_pqc.serveTlsHttp(gpa, listen_cfg, http_cfg, .{});
    }

    var resolved_overlay_cfg = overlay_cfg;

    resolved_overlay_cfg.ordered_replay = !(comptime @import("std").mem.eql(u8, protocol, "udp") or
        @import("std").mem.eql(u8, protocol, "kcp") or
        @import("std").mem.eql(u8, protocol, "quic"));

    var overlay = try pqc_overlay.ProtocolOverlay.init(gpa, resolved_overlay_cfg, http_cfg);

    defer overlay.deinit();

    return serve(gpa, listen_cfg, protocol, overlay.wrappedHttpConfig());
}

/// Compiler-facing entry dispatching Gateway statically by `protocol` and `security`
/// ("none" | "pqc_envelope" | "tls_pqc_hybrid").
pub fn serveSecured(
    gpa: @import("std").mem.Allocator,
    listen_cfg: types_mod.ListenConfig,
    comptime protocol: []const u8,
    comptime security: []const u8,
    http_cfg: http1_mod.Http1Config,
) !void {
    if (comptime @import("std").mem.eql(u8, security, "none")) {
        return serve(gpa, listen_cfg, protocol, http_cfg);
    }

    if (comptime @import("std").mem.eql(u8, security, "pqc_envelope")) {
        return serveWithOverlay(gpa, listen_cfg, protocol, .pqc_envelope, http_cfg, .{});
    }

    if (comptime @import("std").mem.eql(u8, security, "tls_pqc_hybrid")) {
        return serveWithOverlay(gpa, listen_cfg, protocol, .tls_pqc_hybrid, http_cfg, .{});
    }

    @compileError("unsupported gateway security mode: " ++ security);
}
