const std = @import("std");
const builtin = @import("builtin");
const gateway = @import("zxc_gateway");
const core = @import("http_core.zig");

const json_headers = [_]gateway.Header{
    .{ .name = "content-type", .value = "application/json" },
};

fn announceReady(ctx: ?*anyopaque, actual_port: u16, backend_name: []const u8, workers: usize) void {
    const io_ptr: *const std.Io = @ptrCast(@alignCast(ctx.?));
    var buf: [128]u8 = undefined;

    const msg = std.fmt.bufPrint(&buf, "READY backend={s} port={d} workers={d}\n", .{
        backend_name,
        actual_port,
        workers,
    }) catch return;

    std.Io.File.stdout().writeStreamingAll(io_ptr.*, msg) catch {};
}

fn benchDispatch(
    _: ?*anyopaque,
    allocator: std.mem.Allocator,
    req: *const gateway.HttpRequest,
    res: *gateway.HttpResponse,
) !void {
    if ((req.method == .GET or req.method == .POST) and std.mem.eql(u8, req.path, "/plaintext")) {
        return res.send(200, "OK", &json_headers, "\"Hello, World!\"");
    }

    if ((req.method == .GET or req.method == .POST) and std.mem.eql(u8, req.path, "/json")) {
        return res.send(200, "OK", &json_headers, "{\"message\":\"Hello, World!\"}");
    }

    if (req.method == .POST and std.mem.eql(u8, req.path, "/echo")) {
        const parsed = std.json.parseFromSliceLeaky(core.EchoPayload, allocator, req.body, .{ .ignore_unknown_fields = true }) catch {
            return res.respond(.bad_request, "{\"error\":\"json\"}", &json_headers);
        };

        const out_json = try std.json.Stringify.valueAlloc(allocator, parsed, .{});

        return res.send(200, "OK", &json_headers, out_json);
    }

    if (req.method == .GET and std.mem.eql(u8, req.path, "/biz/list")) {
        var items: [32]core.OrderItem = undefined;

        for (&items, 0..) |*slot, idx| {
            const id: u64 = idx + 1;

            slot.* = .{
                .active = (idx % 2) == 0,
                .category = core.categories[idx % 4],
                .id = id,
                .price_cents = 1000 + id * 125,
                .qty = (idx % 4) + 1,
                .sku = "SKU-BENCH-ITEM-0001",
                .title = "High-performance zray Gateway cloud compute instance unit",
            };
        }

        const out_json = try std.json.Stringify.valueAlloc(allocator, core.BizListResponse{
            .items = &items,
            .page = 1,
            .total = 32,
        }, .{});

        return res.send(200, "OK", &json_headers, out_json);
    }

    if (req.method == .POST and std.mem.eql(u8, req.path, "/biz/submit")) {
        const parsed = std.json.parseFromSliceLeaky(core.BizSubmitInput, allocator, req.body, .{ .ignore_unknown_fields = true }) catch {
            return res.respond(.bad_request, "{\"error\":\"json\"}", &json_headers);
        };

        var total_cents: u64 = 0;

        for (parsed.items) |it| {
            total_cents += it.price_cents * it.qty;
        }

        const out_json = try std.json.Stringify.valueAlloc(allocator, core.BizSubmitOutput{
            .customer_id = parsed.customer_id,
            .item_count = parsed.items.len,
            .items = parsed.items,
            .order_id = parsed.order_id,
            .status = "accepted",
            .total_cents = total_cents,
        }, .{});

        return res.send(200, "OK", &json_headers, out_json);
    }

    if (req.method == .GET and std.mem.eql(u8, req.path, "/large")) {
        const out_json = try std.json.Stringify.valueAlloc(allocator, core.LargeGetOutput{
            .bytes = core.large_128k.len,
            .data = core.large_128k,
        }, .{});

        return res.send(200, "OK", &json_headers, out_json);
    }

    if (req.method == .POST and std.mem.eql(u8, req.path, "/large")) {
        const parsed = std.json.parseFromSliceLeaky(core.LargePostInput, allocator, req.body, .{ .ignore_unknown_fields = true }) catch {
            return res.respond(.bad_request, "{\"error\":\"json\"}", &json_headers);
        };

        const out_json = try std.json.Stringify.valueAlloc(allocator, core.LargePostOutput{
            .bytes = parsed.data.len,
            .data = parsed.data,
            .id = parsed.id,
        }, .{});

        return res.send(200, "OK", &json_headers, out_json);
    }

    return res.send(404, "Not Found", &.{}, "Not Found");
}

fn parseBackendMode(backend_arg: []const u8) !gateway.BackendMode {
    if (std.mem.eql(u8, backend_arg, "auto")) return .auto;

    if (comptime builtin.os.tag.isDarwin() or builtin.os.tag == .freebsd) {
        if (std.mem.eql(u8, backend_arg, "kqueue")) return .primary;

        return error.UnsupportedBackend;
    } else if (comptime builtin.os.tag == .linux) {
        if (std.mem.eql(u8, backend_arg, "io_uring")) return .primary;
        if (std.mem.eql(u8, backend_arg, "epoll")) return .fallback;

        return error.UnsupportedBackend;
    } else if (comptime builtin.os.tag == .windows) {
        if (std.mem.eql(u8, backend_arg, "rio")) return .primary;
        if (std.mem.eql(u8, backend_arg, "iocp")) return .fallback;

        return error.UnsupportedBackend;
    } else {
        @compileError("Unsupported operating system for zray_reactor");
    }
}

fn runPqcBench(allocator: std.mem.Allocator, io: std.Io) !void {
    const pqc = gateway.pqc;
    const kem768_iters: usize = 300;
    const t0 = std.Io.Timestamp.now(io, .awake).nanoseconds;
    var checksum: u8 = 0;

    for (0..kem768_iters) |_| {
        var kp = try pqc.X25519MlKem768.KeyPair.generate(io);
        const enc = try kp.public_key.encapsulate(io);
        const ss = try kp.secret_key.decapsulate(&enc.ciphertext);
        checksum ^= ss[0];

        kp.zeroize();
    }

    const t1 = std.Io.Timestamp.now(io, .awake).nanoseconds;
    const kem768_us = @as(f64, @floatFromInt(t1 - t0)) / 1000.0 / @as(f64, kem768_iters);
    const kem1024_iters: usize = 200;
    const t2 = std.Io.Timestamp.now(io, .awake).nanoseconds;

    for (0..kem1024_iters) |_| {
        var kp = try pqc.X25519MlKem1024.KeyPair.generate(io);
        const enc = try kp.public_key.encapsulate(io);
        const ss = try kp.secret_key.decapsulate(&enc.ciphertext);
        checksum ^= ss[0];

        kp.zeroize();
    }

    const t3 = std.Io.Timestamp.now(io, .awake).nanoseconds;
    const kem1024_us = @as(f64, @floatFromInt(t3 - t2)) / 1000.0 / @as(f64, kem1024_iters);
    const sig_iters: usize = 100;
    const sig_msg = "zray-gateway-pqc-bench-v1";
    const sig_kp = pqc.MlDsa65.KeyPair.generate(io);
    const t4 = std.Io.Timestamp.now(io, .awake).nanoseconds;

    for (0..sig_iters) |_| {
        const s = try sig_kp.sign(io, sig_msg, "zray");
        checksum ^= s.toBytes()[0];
    }

    const t5 = std.Io.Timestamp.now(io, .awake).nanoseconds;
    const sample_sig = try sig_kp.sign(io, sig_msg, "zray");
    const t6 = std.Io.Timestamp.now(io, .awake).nanoseconds;

    for (0..sig_iters) |_| {
        try sample_sig.verify(sig_msg, sig_kp.public_key, "zray");
    }

    const t7 = std.Io.Timestamp.now(io, .awake).nanoseconds;
    const sign_us = @as(f64, @floatFromInt(t5 - t4)) / 1000.0 / @as(f64, sig_iters);
    const verify_us = @as(f64, @floatFromInt(t7 - t6)) / 1000.0 / @as(f64, sig_iters);
    const buf_len: usize = 16 * 1024;
    const buf = try allocator.alloc(u8, buf_len);

    defer allocator.free(buf);

    @memset(buf, 0x5A);

    const aead_iters: usize = 2048;
    const th: [32]u8 = @splat(0x11);
    const ss: [32]u8 = @splat(0x22);
    const total_mb = @as(f64, @floatFromInt(buf_len * aead_iters * 2)) / (1024.0 * 1024.0);
    var c_aegis = pqc.SessionKeys.derive(.client, .aegis256, &ss, &th);
    var s_aegis = pqc.SessionKeys.derive(.server, .aegis256, &ss, &th);
    c_aegis.rekey_max_bytes = std.math.maxInt(u64);
    const ta0 = std.Io.Timestamp.now(io, .awake).nanoseconds;

    for (0..aead_iters) |_| {
        const meta = try c_aegis.sealInPlace(buf, "ad");

        try s_aegis.openInPlace(buf, "ad", meta.seq, meta.tag, true);
    }

    const ta1 = std.Io.Timestamp.now(io, .awake).nanoseconds;
    const aegis_mbps = total_mb / (@as(f64, @floatFromInt(ta1 - ta0)) / 1e9);
    var c_gcm = pqc.SessionKeys.derive(.client, .aes256_gcm, &ss, &th);
    var s_gcm = pqc.SessionKeys.derive(.server, .aes256_gcm, &ss, &th);
    c_gcm.rekey_max_bytes = std.math.maxInt(u64);
    const tg0 = std.Io.Timestamp.now(io, .awake).nanoseconds;

    for (0..aead_iters) |_| {
        const meta = try c_gcm.sealInPlace(buf, "ad");

        try s_gcm.openInPlace(buf, "ad", meta.seq, meta.tag, true);
    }

    const tg1 = std.Io.Timestamp.now(io, .awake).nanoseconds;
    const gcm_mbps = total_mb / (@as(f64, @floatFromInt(tg1 - tg0)) / 1e9);
    var out_buf: [1024]u8 = undefined;

    const line = try std.fmt.bufPrint(
        &out_buf,
        "PQC_BENCH checksum={d} kem768_us={d:.1} kem1024_us={d:.1} mldsa65_sign_us={d:.1} mldsa65_verify_us={d:.1} aegis256_mbps={d:.1} aes256gcm_mbps={d:.1}\n",
        .{ checksum, kem768_us, kem1024_us, sign_us, verify_us, aegis_mbps, gcm_mbps },
    );

    try std.Io.File.stdout().writeStreamingAll(io, line);
}

fn dispatchSecured(
    gpa: std.mem.Allocator,
    listen_cfg: gateway.ListenConfig,
    comptime protocol: []const u8,
    security_arg: []const u8,
    http_cfg: gateway.Http1Config,
) !void {
    if (std.mem.eql(u8, security_arg, "none")) {
        return gateway.serve(gpa, listen_cfg, protocol, http_cfg);
    }

    if (std.mem.eql(u8, security_arg, "pqc_envelope")) {
        return gateway.serveSecured(gpa, listen_cfg, protocol, "pqc_envelope", http_cfg);
    }

    if (std.mem.eql(u8, security_arg, "tls_pqc_hybrid")) {
        return gateway.serveSecured(gpa, listen_cfg, protocol, "tls_pqc_hybrid", http_cfg);
    }

    return error.UnsupportedSecurityMode;
}

pub fn main(init: std.process.Init) !void {
    var port: u16 = 18086;
    var workers: usize = 0;
    var backend_arg: []const u8 = "auto";
    var protocol_arg: []const u8 = "http";
    var security_arg: []const u8 = "none";
    var pqc_bench = false;
    var args_it = try std.process.Args.Iterator.initAllocator(init.minimal.args, init.gpa);

    defer args_it.deinit();

    _ = args_it.skip();

    while (args_it.next()) |arg| {
        if (std.mem.startsWith(u8, arg, "--port=")) {
            port = try std.fmt.parseInt(u16, arg["--port=".len..], 10);
        } else if (std.mem.eql(u8, arg, "--port")) {
            if (args_it.next()) |v| port = try std.fmt.parseInt(u16, v, 10);
        } else if (std.mem.startsWith(u8, arg, "--workers=")) {
            workers = try std.fmt.parseInt(usize, arg["--workers=".len..], 10);
        } else if (std.mem.eql(u8, arg, "--workers")) {
            if (args_it.next()) |v| workers = try std.fmt.parseInt(usize, v, 10);
        } else if (std.mem.startsWith(u8, arg, "--backend=")) {
            backend_arg = try init.arena.allocator().dupe(u8, arg["--backend=".len..]);
        } else if (std.mem.eql(u8, arg, "--backend")) {
            if (args_it.next()) |v| backend_arg = try init.arena.allocator().dupe(u8, v);
        } else if (std.mem.startsWith(u8, arg, "--protocol=")) {
            protocol_arg = try init.arena.allocator().dupe(u8, arg["--protocol=".len..]);
        } else if (std.mem.eql(u8, arg, "--protocol")) {
            if (args_it.next()) |v| protocol_arg = try init.arena.allocator().dupe(u8, v);
        } else if (std.mem.startsWith(u8, arg, "--security=")) {
            security_arg = try init.arena.allocator().dupe(u8, arg["--security=".len..]);
        } else if (std.mem.eql(u8, arg, "--security")) {
            if (args_it.next()) |v| security_arg = try init.arena.allocator().dupe(u8, v);
        } else if (std.mem.eql(u8, arg, "--pqc-bench")) {
            pqc_bench = true;
        }
    }

    if (pqc_bench) {
        return runPqcBench(init.gpa, init.io);
    }

    if (workers == 0) {
        const cpus = std.Thread.getCpuCount() catch 4;

        workers = @min(@max(cpus, 2), 8);
    }

    const mode = try parseBackendMode(backend_arg);
    const listen_addr = try std.fmt.allocPrint(init.arena.allocator(), "127.0.0.1:{d}", .{port});
    const io_val = init.io;

    const listen_cfg = gateway.ListenConfig{
        .listen = listen_addr,
        .worker_count = workers,
        .backend_mode = mode,
        .ready_cb = announceReady,
        .ready_ctx = @ptrCast(@constCast(&io_val)),
    };

    const http_cfg = gateway.Http1Config{
        .max_header_bytes = 8192,
        .max_body_bytes = core.MAX_BODY_SIZE,
        .dispatch = benchDispatch,
    };

    if (std.mem.eql(u8, protocol_arg, "http")) {
        return dispatchSecured(init.gpa, listen_cfg, "http", security_arg, http_cfg);
    } else if (std.mem.eql(u8, protocol_arg, "websocket")) {
        return dispatchSecured(init.gpa, listen_cfg, "websocket", security_arg, http_cfg);
    } else if (std.mem.eql(u8, protocol_arg, "tcp")) {
        return dispatchSecured(init.gpa, listen_cfg, "tcp", security_arg, http_cfg);
    } else if (std.mem.eql(u8, protocol_arg, "mqtt")) {
        return dispatchSecured(init.gpa, listen_cfg, "mqtt", security_arg, http_cfg);
    } else if (std.mem.eql(u8, protocol_arg, "grpc")) {
        return dispatchSecured(init.gpa, listen_cfg, "grpc", security_arg, http_cfg);
    } else if (std.mem.eql(u8, protocol_arg, "udp")) {
        return dispatchSecured(init.gpa, listen_cfg, "udp", security_arg, http_cfg);
    } else if (std.mem.eql(u8, protocol_arg, "kcp")) {
        return dispatchSecured(init.gpa, listen_cfg, "kcp", security_arg, http_cfg);
    } else if (std.mem.eql(u8, protocol_arg, "quic")) {
        return dispatchSecured(init.gpa, listen_cfg, "quic", security_arg, http_cfg);
    } else {
        return error.UnsupportedProtocol;
    }
}
