const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const http = std.http;
const core = @import("http_core.zig");

const json_headers = [_]http.Header{
    .{ .name = "content-type", .value = "application/json" },
};

extern "ws2_32" fn setsockopt(
    s: usize,
    level: i32,
    optname: i32,
    optval: *const anyopaque,
    optlen: i32,
) callconv(.winapi) i32;

fn enableNoDelay(handle: Io.net.Socket.Handle) void {
    if (comptime builtin.os.tag == .windows) {
        const one: i32 = 1;

        _ = setsockopt(@intFromPtr(handle), 6, 1, &one, @sizeOf(i32));
    } else {
        const nodelay: c_int = 1;

        _ = std.posix.setsockopt(
            handle,
            std.posix.IPPROTO.TCP,
            std.posix.TCP.NODELAY,
            std.mem.asBytes(&nodelay),
        ) catch {};
    }
}

pub fn main(init: std.process.Init) !void {
    var port: u16 = 18082;
    var args_it = try std.process.Args.Iterator.initAllocator(init.minimal.args, init.gpa);

    defer args_it.deinit();

    _ = args_it.skip();

    while (args_it.next()) |arg| {
        if (std.mem.startsWith(u8, arg, "--port=")) {
            port = try std.fmt.parseInt(u16, arg["--port=".len..], 10);
        } else if (std.mem.eql(u8, arg, "--port")) {
            if (args_it.next()) |v| port = try std.fmt.parseInt(u16, v, 10);
        }
    }

    const io = init.io;
    const addr: Io.net.IpAddress = .{ .ip4 = .{ .bytes = .{ 127, 0, 0, 1 }, .port = port } };

    var listener = try addr.listen(io, .{
        .kernel_backlog = 4096,
        .reuse_address = true,
    });

    defer listener.deinit(io);

    var banner_buf: [96]u8 = undefined;
    const banner = try std.fmt.bufPrint(&banner_buf, "READY backend=zig_std port={d} workers=0\n", .{port});

    try std.Io.File.stdout().writeStreamingAll(io, banner);

    var group: Io.Group = .init;

    defer group.cancel(io);

    while (true) {
        const stream = listener.accept(io) catch continue;

        group.concurrent(io, handleConnection, .{ io, init.gpa, stream }) catch {
            stream.close(io);
        };
    }
}

fn handleConnection(io: Io, gpa: std.mem.Allocator, stream: Io.net.Stream) void {
    defer stream.close(io);
    enableNoDelay(stream.socket.handle);

    var read_buf: [16384]u8 = undefined;
    var write_buf: [16384]u8 = undefined;
    var reader = stream.reader(io, &read_buf);
    var writer = stream.writer(io, &write_buf);
    var server = http.Server.init(&reader.interface, &writer.interface);
    var arena_state = std.heap.ArenaAllocator.init(gpa);

    defer arena_state.deinit();

    while (true) {
        _ = arena_state.reset(.{ .retain_with_limit = core.SCRATCH_RETAIN_LIMIT });
        const alloc = arena_state.allocator();
        var req = server.receiveHead() catch return;
        const target = req.head.target;
        const keep_alive = req.head.keep_alive;
        const method = req.head.method;

        if (method == .GET and std.mem.eql(u8, target, "/plaintext")) {
            req.respond("\"Hello, World!\"", .{
                .keep_alive = keep_alive,
                .extra_headers = &json_headers,
            }) catch return;
        } else if (method == .GET and std.mem.eql(u8, target, "/json")) {
            req.respond("{\"message\":\"Hello, World!\"}", .{
                .keep_alive = keep_alive,
                .extra_headers = &json_headers,
            }) catch return;
        } else if (method == .POST and std.mem.eql(u8, target, "/echo")) {
            var body_buf: [4096]u8 = undefined;
            const body_reader = req.readerExpectContinue(&body_buf) catch return;
            const body = body_reader.allocRemaining(alloc, .limited(4096)) catch return;

            const parsed = std.json.parseFromSliceLeaky(core.EchoPayload, alloc, body, .{ .ignore_unknown_fields = true }) catch {
                req.respond("{\"error\":\"json\"}", .{ .status = .bad_request, .keep_alive = keep_alive, .extra_headers = &json_headers }) catch {};

                if (!keep_alive) return;

                continue;
            };

            const out_json = std.json.Stringify.valueAlloc(alloc, parsed, .{}) catch return;

            req.respond(out_json, .{ .keep_alive = keep_alive, .extra_headers = &json_headers }) catch return;
        } else if (method == .GET and std.mem.eql(u8, target, "/biz/list")) {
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

            const out_json = std.json.Stringify.valueAlloc(alloc, core.BizListResponse{
                .items = &items,
                .page = 1,
                .total = 32,
            }, .{}) catch return;

            req.respond(out_json, .{ .keep_alive = keep_alive, .extra_headers = &json_headers }) catch return;
        } else if (method == .POST and std.mem.eql(u8, target, "/biz/submit")) {
            var body_buf: [8192]u8 = undefined;
            const body_reader = req.readerExpectContinue(&body_buf) catch return;
            const body = body_reader.allocRemaining(alloc, .limited(core.MAX_BODY_SIZE)) catch return;

            const parsed = std.json.parseFromSliceLeaky(core.BizSubmitInput, alloc, body, .{ .ignore_unknown_fields = true }) catch {
                req.respond("{\"error\":\"json\"}", .{ .status = .bad_request, .keep_alive = keep_alive, .extra_headers = &json_headers }) catch {};

                if (!keep_alive) return;

                continue;
            };

            var total_cents: u64 = 0;

            for (parsed.items) |it| {
                total_cents += it.price_cents * it.qty;
            }

            const out_json = std.json.Stringify.valueAlloc(alloc, core.BizSubmitOutput{
                .customer_id = parsed.customer_id,
                .item_count = parsed.items.len,
                .items = parsed.items,
                .order_id = parsed.order_id,
                .status = "accepted",
                .total_cents = total_cents,
            }, .{}) catch return;

            req.respond(out_json, .{ .keep_alive = keep_alive, .extra_headers = &json_headers }) catch return;
        } else if (method == .GET and std.mem.eql(u8, target, "/large")) {
            const out_json = std.json.Stringify.valueAlloc(alloc, core.LargeGetOutput{
                .bytes = core.large_128k.len,
                .data = core.large_128k,
            }, .{}) catch return;

            req.respond(out_json, .{ .keep_alive = keep_alive, .extra_headers = &json_headers }) catch return;
        } else if (method == .POST and std.mem.eql(u8, target, "/large")) {
            var body_buf: [16384]u8 = undefined;
            const body_reader = req.readerExpectContinue(&body_buf) catch return;
            const body = body_reader.allocRemaining(alloc, .limited(core.MAX_BODY_SIZE)) catch return;

            const parsed = std.json.parseFromSliceLeaky(core.LargePostInput, alloc, body, .{ .ignore_unknown_fields = true }) catch {
                req.respond("{\"error\":\"json\"}", .{ .status = .bad_request, .keep_alive = keep_alive, .extra_headers = &json_headers }) catch {};

                if (!keep_alive) return;

                continue;
            };

            const out_json = std.json.Stringify.valueAlloc(alloc, core.LargePostOutput{
                .bytes = parsed.data.len,
                .data = parsed.data,
                .id = parsed.id,
            }, .{}) catch return;

            req.respond(out_json, .{ .keep_alive = keep_alive, .extra_headers = &json_headers }) catch return;
        } else {
            req.respond("Not Found", .{
                .status = .not_found,
                .keep_alive = keep_alive,
            }) catch return;
        }

        if (!keep_alive) return;
    }
}
