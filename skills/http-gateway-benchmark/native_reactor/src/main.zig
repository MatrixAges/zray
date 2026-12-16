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

pub fn main(init: std.process.Init) !void {
    var port: u16 = 18086;
    var workers: usize = 0;
    var backend_arg: []const u8 = "auto";
    var protocol_arg: []const u8 = "http";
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
        }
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
        return gateway.serve(init.gpa, listen_cfg, "http", http_cfg);
    } else if (std.mem.eql(u8, protocol_arg, "websocket")) {
        return gateway.serve(init.gpa, listen_cfg, "websocket", http_cfg);
    } else if (std.mem.eql(u8, protocol_arg, "tcp")) {
        return gateway.serve(init.gpa, listen_cfg, "tcp", http_cfg);
    } else if (std.mem.eql(u8, protocol_arg, "mqtt")) {
        return gateway.serve(init.gpa, listen_cfg, "mqtt", http_cfg);
    } else if (std.mem.eql(u8, protocol_arg, "grpc")) {
        return gateway.serve(init.gpa, listen_cfg, "grpc", http_cfg);
    } else if (std.mem.eql(u8, protocol_arg, "udp")) {
        return gateway.serve(init.gpa, listen_cfg, "udp", http_cfg);
    } else if (std.mem.eql(u8, protocol_arg, "kcp")) {
        return gateway.serve(init.gpa, listen_cfg, "kcp", http_cfg);
    } else if (std.mem.eql(u8, protocol_arg, "quic")) {
        return gateway.serve(init.gpa, listen_cfg, "quic", http_cfg);
    } else {
        return error.UnsupportedProtocol;
    }
}
