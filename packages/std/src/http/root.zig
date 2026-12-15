const std = @import("std");
const api = @import("zxc_abi").native.@"std:http";
const options = @import("options.zig");
const http_headers = @import("headers.zig");
const request_context = @import("../request_context.zig");
pub const transport = @import("transport.zig");
pub const Method = api.Method;
pub const Header = api.Header;
pub const Options = api.Options;
pub const Response = api.Response;

pub fn method(allocator: std.mem.Allocator, io: std.Io) std.mem.Allocator.Error![]const u8 {
    return request_context.requestMethod(allocator, io);
}

pub fn path(allocator: std.mem.Allocator, io: std.Io) std.mem.Allocator.Error![]const u8 {
    return request_context.requestPath(allocator, io);
}

pub fn query(allocator: std.mem.Allocator, io: std.Io) std.mem.Allocator.Error![]const u8 {
    return request_context.requestQuery(allocator, io);
}

pub fn headers(allocator: std.mem.Allocator, io: std.Io) std.mem.Allocator.Error![]const Header {
    return request_context.requestHeaders(allocator, io);
}

pub fn header(allocator: std.mem.Allocator, io: std.Io, name: []const u8) std.mem.Allocator.Error!?[]const u8 {
    return request_context.requestHeader(allocator, io, name);
}

const RedirectTarget = struct {
    status: std.http.Status,
    location: []const u8,
};

const HopOutcome = union(enum) {
    response: Response,
    redirect: RedirectTarget,
};

pub fn request(allocator: std.mem.Allocator, io: std.Io, input: Options) !Response {
    const initial_uri = try options.validate(input);

    if (request_context.isAborted(io)) return error.Canceled;

    const requested_timeout_ms = input.timeout_ms orelse transport.default_timeout_ms;

    const timeout_ms: u64 = if (request_context.remainingMs(io)) |rem| blk: {
        if (rem == 0) return error.Timeout;

        break :blk if (requested_timeout_ms > 0) @min(requested_timeout_ms, rem) else rem;
    } else requested_timeout_ms;

    const inner_io = request_context.unwrapIo(io);

    if (timeout_ms > 0 and transport.canTime(inner_io)) {
        return executeWithTimeout(allocator, io, inner_io, input, initial_uri, timeout_ms);
    }

    return execute(allocator, inner_io, input, initial_uri);
}

fn executeWithTimeout(
    allocator: std.mem.Allocator,
    outer_io: std.Io,
    inner_io: std.Io,
    input: Options,
    initial_uri: std.Uri,
    timeout_ms: u64,
) !Response {
    const Completion = union(enum) {
        done: @typeInfo(@TypeOf(execute)).@"fn".return_type.?,
        timed_out: error{Canceled}!void,
    };

    var completions: [2]Completion = undefined;
    var tasks = std.Io.Select(Completion).init(inner_io, &completions);

    defer tasks.cancelDiscard();

    tasks.concurrent(.done, execute, .{ allocator, inner_io, input, initial_uri }) catch |err| switch (err) {
        error.ConcurrencyUnavailable => return execute(allocator, inner_io, input, initial_uri),
    };

    tasks.concurrent(.timed_out, sleepTimeout, .{ outer_io, inner_io, timeout_ms }) catch |err| switch (err) {
        error.ConcurrencyUnavailable => {
            return switch (try tasks.await()) {
                .done => |res| res,
                .timed_out => unreachable,
            };
        },
    };

    switch (try tasks.await()) {
        .done => |res| return res,
        .timed_out => |timer_result| {
            while (tasks.cancel()) |remaining| switch (remaining) {
                .done => |res| if (res) |resp| releaseResponse(allocator, resp) else |_| {},
                .timed_out => {},
            };

            try timer_result;

            return error.Timeout;
        },
    }
}

fn sleepTimeout(outer_io: std.Io, inner_io: std.Io, timeout_ms: u64) error{Canceled}!void {
    if (request_context.fromIo(outer_io) == null and !request_context.hasProcessSignalHandler()) {
        const clamped: i64 = @intCast(@min(timeout_ms, @as(u64, std.math.maxInt(i64))));

        inner_io.sleep(std.Io.Duration.fromMilliseconds(clamped), .awake) catch return error.Canceled;

        return;
    }

    var remaining = timeout_ms;

    while (remaining > 0) {
        if (request_context.isAborted(outer_io)) return error.Canceled;

        const step: u64 = @min(remaining, 25);

        inner_io.sleep(std.Io.Duration.fromMilliseconds(@intCast(step)), .awake) catch return error.Canceled;

        remaining -= step;
    }

    if (request_context.isAborted(outer_io)) return error.Canceled;
}

fn releaseResponse(allocator: std.mem.Allocator, resp: Response) void {
    http_headers.deinit(allocator, resp.headers);
    allocator.free(resp.body);
}

fn execute(
    allocator: std.mem.Allocator,
    io: std.Io,
    input: Options,
    initial_uri: std.Uri,
) !Response {
    var temporary = std.heap.ArenaAllocator.init(allocator);

    defer temporary.deinit();

    const temp_allocator = temporary.allocator();
    var current_headers = try http_headers.prepare(temp_allocator, input.headers);
    var current_uri = initial_uri;
    var current_method = options.method(input.method);
    var current_body: ?[]const u8 = input.body;
    const max_redirects: u32 = input.max_redirects orelse 0;
    var redirects_followed: u32 = 0;

    while (true) {
        const outcome = try performHop(
            allocator,
            temp_allocator,
            io,
            current_method,
            current_uri,
            current_headers,
            current_body,
            input.max_header_bytes,
            input.max_body_bytes,
            max_redirects > 0,
        );

        switch (outcome) {
            .response => |resp| return resp,
            .redirect => |redir| {
                if (redirects_followed >= max_redirects) return error.TooManyRedirects;

                const next_uri = try resolveRedirectUri(temp_allocator, current_uri, redir.location);
                const cross_origin = !options.sameOrigin(current_uri, next_uri);

                const rewrite_to_get = redir.status == .see_other or
                    ((redir.status == .moved_permanently or redir.status == .found) and current_method == .POST);

                if (rewrite_to_get) {
                    current_method = .GET;
                    current_body = null;
                }

                if (cross_origin or rewrite_to_get) {
                    current_headers = try http_headers.filterForRedirect(temp_allocator, current_headers, cross_origin, rewrite_to_get);
                }

                current_uri = next_uri;
                redirects_followed += 1;
            },
        }
    }
}

fn isRedirectStatus(status: std.http.Status) bool {
    return switch (status) {
        .moved_permanently, .found, .see_other, .temporary_redirect, .permanent_redirect => true,
        else => false,
    };
}

fn resolveRedirectUri(allocator: std.mem.Allocator, base: std.Uri, location: []const u8) !std.Uri {
    if (location.len == 0) return error.HttpRedirectLocationInvalid;

    for (location) |byte| {
        if (byte <= 0x20 or byte == 0x7f) return error.HttpRedirectLocationInvalid;
    }

    const buf_len = @max(location.len + 1024, 8192);
    var buffer = try allocator.alloc(u8, buf_len);

    @memcpy(buffer[0..location.len], location);

    var next_uri = base.resolveInPlace(location.len, &buffer) catch |err| switch (err) {
        error.UnexpectedCharacter, error.InvalidFormat, error.InvalidPort, error.InvalidHostName => return error.HttpRedirectLocationInvalid,
        error.NoSpaceLeft => return error.HttpRedirectLocationOversize,
    };

    try options.validateUri(&next_uri);

    return next_uri;
}

fn sendRequest(invocation: *std.http.Client.Request, body_payload: ?[]const u8) !void {
    if (invocation.method.requestHasBody()) {
        const payload = body_payload orelse &.{};
        invocation.transfer_encoding = .{ .content_length = payload.len };
        var body = try invocation.sendBodyUnflushed(&.{});

        try body.writer.writeAll(payload);
        try body.end();
        try invocation.connection.?.flush();
    } else {
        try invocation.sendBodiless();
    }
}

fn isRetryablePooledError(err: anyerror) bool {
    return switch (err) {
        error.HttpConnectionClosing,
        error.ConnectionResetByPeer,
        error.WriteFailed,
        error.ReadFailed,
        => true,
        else => false,
    };
}

fn performHop(
    allocator: std.mem.Allocator,
    temp_allocator: std.mem.Allocator,
    io: std.Io,
    req_method: std.http.Method,
    uri: std.Uri,
    extra_headers: []const std.http.Header,
    body_payload: ?[]const u8,
    max_header_bytes: u64,
    max_body_bytes: u64,
    follow_redirects: bool,
) !HopOutcome {
    const use_pool = transport.canPool(io);
    const protocol = std.http.Client.Protocol.fromUri(uri) orelse return error.UnsupportedUriScheme;
    var host_buf: [std.Io.net.HostName.max_len]u8 = undefined;

    const host_name = std.Io.net.HostName.fromUri(uri, &host_buf) catch |err| switch (err) {
        error.UriMissingHost => return error.UriMissingHost,
        error.NameTooLong, error.InvalidHostName => return error.InvalidHostName,
    };

    const port = options.effectivePort(uri);
    var attempt: usize = 0;

    while (attempt < 2) : (attempt += 1) {
        const pooled = if (use_pool and attempt == 0)
            transport.globalPool().acquire(io, protocol, host_name, port)

        else
            null;

        const conn_from_pool = pooled != null;

        var client = std.http.Client{
            .allocator = if (use_pool) std.heap.smp_allocator else temp_allocator,
            .io = io,
            .read_buffer_size = transport.initial_head_buffer_size,
            .write_buffer_size = 1024,
        };

        if (protocol == .tls) {
            if (std.http.Client.disable_tls) {
                if (pooled) |conn| conn.destroy(io);

                return error.TlsDisabled;
            }

            client.ca_bundle = transport.getRootCaBundle(io) catch |err| {
                if (pooled) |conn| conn.destroy(io);

                return err;
            };

            client.now = std.Io.Clock.real.now(io);
        }

        defer {
            if (!std.http.Client.disable_tls) client.ca_bundle = .empty;

            client.deinit();
        }

        var invocation = client.request(req_method, uri, .{
            .redirect_behavior = .unhandled,
            .handle_continue = false,
            .keep_alive = use_pool,
            .connection = pooled,
            .headers = .{ .user_agent = .omit, .accept_encoding = .omit, .authorization = .omit },
            .extra_headers = extra_headers,
        }) catch |err| {
            if (pooled) |conn| conn.destroy(io);

            return err;
        };

        var completed_cleanly = false;

        defer {
            if (invocation.connection) |conn| {
                if (!conn_from_pool) {
                    client.connection_pool.used.remove(&conn.pool_node);
                }

                invocation.connection = null;

                if (use_pool and completed_cleanly and !conn.closing) {
                    transport.globalPool().release(io, conn);
                } else {
                    conn.destroy(io);
                }
            }

            invocation.deinit();
        }

        if (!use_pool) {
            invocation.connection.?.closing = true;
        }

        if (sendRequest(&invocation, body_payload)) |_| {} else |err| {
            invocation.connection.?.closing = true;

            if (conn_from_pool and isRetryablePooledError(err)) continue;

            return err;
        }

        var head_stack: [transport.initial_head_buffer_size]u8 = undefined;
        var head_heap: std.ArrayList(u8) = .empty;

        defer head_heap.deinit(temp_allocator);

        var head: std.http.Client.Response.Head = undefined;
        var head_bytes: u64 = 0;
        var retry_pooled = false;

        while (true) {
            head_heap.clearRetainingCapacity();

            head = receiveHeadStackFirst(temp_allocator, &invocation, max_header_bytes, &head_stack, &head_heap) catch |err| {
                invocation.connection.?.closing = true;

                if (conn_from_pool and head_bytes == 0 and isRetryablePooledError(err)) {
                    retry_pooled = true;

                    break;
                }

                return err;
            };

            head_bytes +|= head.bytes.len;

            if (head_bytes > max_header_bytes) {
                invocation.connection.?.closing = true;

                return error.HttpHeadersTooLarge;
            }

            if (head.status == .switching_protocols) {
                invocation.connection.?.closing = true;

                return error.HttpUpgradeUnsupported;
            }

            if (head.status.class() != .informational) break;

            invocation.reader.state = .ready;
        }

        if (retry_pooled) continue;

        if (!use_pool) {
            invocation.connection.?.closing = true;
        }

        var response: std.http.Client.Response = .{
            .request = &invocation,
            .head = head,
        };

        const no_body = invocation.method == .HEAD or head.status == .no_content or head.status == .not_modified;

        if (follow_redirects and isRedirectStatus(head.status)) {
            const raw_location = head.location orelse return error.HttpRedirectLocationMissing;
            const location = try temp_allocator.dupe(u8, raw_location);

            if (!no_body) {
                var drain_buf: [4096]u8 = undefined;

                _ = response.reader(&drain_buf).discardRemaining() catch {
                    invocation.connection.?.closing = true;
                };
            }

            if (no_body or invocation.reader.state == .ready or invocation.reader.state == .body_none) {
                completed_cleanly = true;
            }

            return .{ .redirect = .{ .status = head.status, .location = location } };
        }

        const copied_headers = try http_headers.copy(allocator, head);

        errdefer http_headers.deinit(allocator, copied_headers);

        var buffer: [8192]u8 = undefined;

        const body = if (no_body)
            try allocator.alloc(u8, 0)
        else
            try response.reader(&buffer).allocRemaining(allocator, .limited64(max_body_bytes +| 1));

        errdefer allocator.free(body);

        if (body.len > max_body_bytes) {
            invocation.connection.?.closing = true;

            return error.StreamTooLong;
        }

        if (!no_body) switch (invocation.reader.state) {
            .ready, .body_none => {},
            else => {
                invocation.connection.?.closing = true;

                return error.ReadFailed;
            },
        };

        completed_cleanly = true;

        return .{ .response = .{
            .status = @backingInt(head.status),
            .headers = copied_headers,
            .body = body,
        } };
    }

    return error.HttpConnectionClosing;
}

fn receiveHeadStackFirst(
    temp_allocator: std.mem.Allocator,
    invocation: *std.http.Client.Request,
    max_header_bytes: u64,
    head_stack: *[transport.initial_head_buffer_size]u8,
    head_heap: *std.ArrayList(u8),
) !std.http.Client.Response.Head {
    invocation.reader.trailers = &.{};

    const in = invocation.reader.in;
    const max_len: usize = @intCast(max_header_bytes);
    var hp: std.http.HeadParser = .{};
    var head_len: usize = 0;

    while (true) {
        if (head_len >= max_len) return error.HttpHeadersOversize;

        const available = in.buffered();

        if (available.len == 0) {
            in.fillMore() catch |err| switch (err) {
                error.EndOfStream => return if (head_len == 0) error.HttpConnectionClosing else error.HttpRequestTruncated,
                error.ReadFailed => return error.ReadFailed,
            };

            continue;
        }

        const consumed = hp.feed(available);

        if (head_len + consumed > max_len) return error.HttpHeadersOversize;
        if (head_len + consumed == max_len and hp.state != .finished) return error.HttpHeadersOversize;

        if (head_heap.items.len == 0 and head_len + consumed <= head_stack.len) {
            @memcpy(head_stack[head_len..][0..consumed], available[0..consumed]);
        } else {
            if (head_heap.items.len == 0 and head_len > 0) {
                try head_heap.appendSlice(temp_allocator, head_stack[0..head_len]);
            }

            try head_heap.appendSlice(temp_allocator, available[0..consumed]);
        }

        head_len += consumed;

        in.toss(consumed);

        if (hp.state == .finished) {
            invocation.reader.state = .received_head;
            const raw = if (head_heap.items.len > 0) head_heap.items[0..head_len] else head_stack[0..head_len];
            const parsed = std.http.Client.Response.Head.parse(raw) catch return error.HttpHeadersInvalid;
            invocation.connection.?.closing = !parsed.keep_alive or !invocation.keep_alive;
            invocation.response_transfer_encoding = parsed.transfer_encoding;
            invocation.response_content_length = parsed.content_length;

            return parsed;
        }
    }
}
