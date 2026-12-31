const std = @import("std");
const http = @import("http.zig");
const http_headers = @import("http_headers.zig");
const http_options = @import("http_options.zig");
const transport = @import("http_transport.zig");
const request_context = @import("../request_context.zig");
const Allocator = std.mem.Allocator;

fn abi() type {
    return @import("zxc_abi").native.@"std:sys/http";
}

pub const RequestError = error{
    BrokenPipe,
    AccessDenied,
    AddressFamilyUnsupported,
    AddressInUse,
    AddressUnavailable,
    Canceled,
    CertificateBundleLoadFailure,
    ConnectionPending,
    ConnectionRefused,
    ConnectionResetByPeer,
    DetectingNetworkConfigurationFailed,
    HostUnreachable,
    HttpChunkInvalid,
    HttpChunkTruncated,
    HttpConnectionClosing,
    HttpContentEncodingUnsupported,
    HttpHeadersInvalid,
    HttpHeadersOversize,
    HttpHeadersTooLarge,
    HttpRequestTruncated,
    HttpUpgradeUnsupported,
    InvalidDnsAAAARecord,
    InvalidDnsARecord,
    InvalidDnsCnameRecord,
    InvalidFormat,
    InvalidHeaderLimit,
    InvalidHostName,
    InvalidHttpHeader,
    InvalidPort,
    InvalidUrl,
    InvalidUtf8,
    ManagedHttpHeader,
    NameServerFailure,
    NetworkDown,
    NetworkUnreachable,
    NoAddressReturned,
    OptionUnsupported,
    OutOfMemory,
    ProcessFdQuotaExceeded,
    ProtocolUnsupportedByAddressFamily,
    ProtocolUnsupportedBySystem,
    ReadFailed,
    RedirectRequiresResend,
    ResolvConfParseFailed,
    SocketModeUnsupported,
    StreamTooLong,
    SystemFdQuotaExceeded,
    SystemResources,
    Timeout,
    TlsDisabled,
    TlsInitializationFailed,
    TooManyHttpRedirects,
    Unexpected,
    UnexpectedCharacter,
    UnknownHostName,
    UnsupportedRequestBody,
    UnsupportedUriScheme,
    UriMissingHost,
    UrlCredentialsUnsupported,
    WouldBlock,
    WriteFailed,
};

fn narrowRequestError(err: anyerror) RequestError {
    inline for (@typeInfo(RequestError).error_set.error_names.?) |name| {
        if (err == @field(RequestError, name)) return @field(RequestError, name);
    }

    return error.Unexpected;
}

pub fn request(allocator: Allocator, io: std.Io, input: abi().RequestOptions) RequestError!abi().Response {
    return requestImpl(allocator, io, input) catch |err| return narrowRequestError(err);
}

fn requestImpl(allocator: Allocator, io: std.Io, input: abi().RequestOptions) !abi().Response {
    const uri = try http_options.validate(input);

    if (request_context.isAborted(io)) return error.Canceled;

    const requested_timeout_ms = input.timeout_ms orelse transport.default_timeout_ms;

    const timeout_ms: u64 = if (request_context.remainingMs(io)) |rem| blk: {
        if (rem == 0) return error.Timeout;

        break :blk if (requested_timeout_ms > 0) @min(requested_timeout_ms, rem) else rem;
    } else requested_timeout_ms;

    const inner_io = request_context.unwrapIo(io);

    if (timeout_ms > 0 and transport.canTime(inner_io)) {
        return executeRequestWithTimeout(allocator, io, inner_io, input, uri, timeout_ms);
    }

    return executeRequest(allocator, inner_io, input, uri);
}

fn executeRequestWithTimeout(
    allocator: Allocator,
    outer_io: std.Io,
    inner_io: std.Io,
    input: abi().RequestOptions,
    uri: std.Uri,
    timeout_ms: u64,
) !abi().Response {
    const Completion = union(enum) {
        done: @typeInfo(@TypeOf(executeRequest)).@"fn".return_type.?,
        timed_out: error{Canceled}!void,
    };

    var completions: [2]Completion = undefined;
    var tasks = std.Io.Select(Completion).init(inner_io, &completions);

    defer tasks.cancelDiscard();

    tasks.concurrent(.done, executeRequest, .{ allocator, inner_io, input, uri }) catch |err| switch (err) {
        error.ConcurrencyUnavailable => return executeRequest(allocator, inner_io, input, uri),
    };

    tasks.concurrent(.timed_out, http.sleepTimeout, .{ outer_io, inner_io, timeout_ms }) catch |err| switch (err) {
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
                .done => |res| if (res) |resp| http_headers.releaseResponse(allocator, resp) else |_| {},
                .timed_out => {},
            };

            try timer_result;

            return error.Timeout;
        },
    }
}

fn executeRequest(
    allocator: Allocator,
    io: std.Io,
    input: abi().RequestOptions,
    uri: std.Uri,
) !abi().Response {
    var temporary = std.heap.ArenaAllocator.init(allocator);

    defer temporary.deinit();

    const temp_allocator = temporary.allocator();
    const extra_headers = try http_headers.prepare(temp_allocator, input.headers);

    return performOneShot(
        allocator,
        temp_allocator,
        io,
        http_options.method(input.method),
        uri,
        extra_headers,
        input.body,
        input.max_header_bytes,
        input.max_body_bytes,
        input.discard_redirect_body orelse false,
    );
}

fn sendRequestPayload(invocation: *std.http.Client.Request, body_payload: ?[]const u8) !void {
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

fn isRedirectStatus(status: std.http.Status) bool {
    return switch (status) {
        .moved_permanently, .found, .see_other, .temporary_redirect, .permanent_redirect => true,
        else => false,
    };
}

fn performOneShot(
    allocator: Allocator,
    temp_allocator: Allocator,
    io: std.Io,
    req_method: std.http.Method,
    uri: std.Uri,
    extra_headers: []const std.http.Header,
    body_payload: ?[]const u8,
    max_header_bytes: u64,
    max_body_bytes: u64,
    discard_redirect_body: bool,
) !abi().Response {
    const use_pool = transport.canPool(io);
    const protocol = std.http.Client.Protocol.fromUri(uri) orelse return error.UnsupportedUriScheme;
    var host_buf: [std.Io.net.HostName.max_len]u8 = undefined;

    const host_name = std.Io.net.HostName.fromUri(uri, &host_buf) catch |err| switch (err) {
        error.UriMissingHost => return error.UriMissingHost,
        error.NameTooLong, error.InvalidHostName => return error.InvalidHostName,
    };

    const port = http_options.effectivePort(uri);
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

        if (sendRequestPayload(&invocation, body_payload)) |_| {} else |err| {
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
        const copied_headers = try http_headers.copy(allocator, head);

        errdefer http_headers.deinit(allocator, copied_headers);

        if (discard_redirect_body and isRedirectStatus(head.status)) {
            if (!no_body) {
                var drain_buf: [4096]u8 = undefined;

                _ = response.reader(&drain_buf).discardRemaining() catch {
                    invocation.connection.?.closing = true;
                };
            }

            if (no_body or invocation.reader.state == .ready or invocation.reader.state == .body_none) {
                completed_cleanly = true;
            }

            return .{
                .status = @backingInt(head.status),
                .headers = copied_headers,
                .body = &.{},
            };
        }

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

        return .{
            .status = @backingInt(head.status),
            .headers = copied_headers,
            .body = body,
        };
    }

    return error.HttpConnectionClosing;
}

fn receiveHeadStackFirst(
    temp_allocator: Allocator,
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
