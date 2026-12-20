const std = @import("std");
const transport = @import("../http/transport.zig");
const request_context = @import("../request_context.zig");
const Allocator = std.mem.Allocator;

pub const FetchError = error{
    Canceled,
    ConnectionRefused,
    ConnectionResetByPeer,
    ConnectionTimedOut,
    HttpHeadersOversize,
    InvalidHttpHeader,
    InvalidUrl,
    NetworkUnreachable,
    OutOfMemory,
    ResponseTooBig,
    Timeout,
    TlsFailure,
    Unexpected,
};

pub const StatusError = error{
    Canceled,
    ConnectionRefused,
    ConnectionResetByPeer,
    ConnectionTimedOut,
    HttpHeadersOversize,
    InvalidHttpHeader,
    InvalidUrl,
    NetworkUnreachable,
    OutOfMemory,
    Timeout,
    TlsFailure,
    Unexpected,
};

const FetchResult = struct {
    status: u16,
    body: ?[]const u8,
};

fn mapFetchError(err: anyerror) FetchError {
    return switch (err) {
        error.Canceled => error.Canceled,
        error.ConnectionRefused => error.ConnectionRefused,
        error.ConnectionResetByPeer => error.ConnectionResetByPeer,
        error.ConnectionTimedOut => error.ConnectionTimedOut,
        error.HttpHeadersOversize, error.HttpHeadersTooLarge => error.HttpHeadersOversize,
        error.InvalidHttpHeader, error.ManagedHttpHeader, error.HttpHeadersInvalid => error.InvalidHttpHeader,
        error.InvalidUrl,
        error.UnsupportedUriScheme,
        error.UriMissingHost,
        error.InvalidHostName,
        error.InvalidPort,
        error.InvalidFormat,
        error.UnexpectedCharacter,
        error.UrlCredentialsUnsupported,
        => error.InvalidUrl,
        error.NetworkUnreachable, error.NetworkDown, error.HostUnreachable => error.NetworkUnreachable,
        error.OutOfMemory => error.OutOfMemory,
        error.ResponseTooBig, error.StreamTooLong => error.ResponseTooBig,
        error.Timeout => error.Timeout,
        error.TlsFailure,
        error.TlsDisabled,
        error.TlsInitializationFailed,
        error.CertificateBundleLoadFailure,
        => error.TlsFailure,
        else => error.Unexpected,
    };
}

fn mapStatusError(err: anyerror) StatusError {
    return switch (mapFetchError(err)) {
        error.Canceled => error.Canceled,
        error.ConnectionRefused => error.ConnectionRefused,
        error.ConnectionResetByPeer => error.ConnectionResetByPeer,
        error.ConnectionTimedOut => error.ConnectionTimedOut,
        error.HttpHeadersOversize => error.HttpHeadersOversize,
        error.InvalidHttpHeader => error.InvalidHttpHeader,
        error.InvalidUrl => error.InvalidUrl,
        error.NetworkUnreachable => error.NetworkUnreachable,
        error.OutOfMemory => error.OutOfMemory,
        error.Timeout => error.Timeout,
        error.TlsFailure => error.TlsFailure,
        else => error.Unexpected,
    };
}

fn parseMethod(raw: []const u8) FetchError!std.http.Method {
    if (std.ascii.eqlIgnoreCase(raw, "GET")) return .GET;
    if (std.ascii.eqlIgnoreCase(raw, "HEAD")) return .HEAD;
    if (std.ascii.eqlIgnoreCase(raw, "POST")) return .POST;
    if (std.ascii.eqlIgnoreCase(raw, "PUT")) return .PUT;
    if (std.ascii.eqlIgnoreCase(raw, "DELETE")) return .DELETE;
    if (std.ascii.eqlIgnoreCase(raw, "PATCH")) return .PATCH;
    if (std.ascii.eqlIgnoreCase(raw, "OPTIONS")) return .OPTIONS;
    if (std.ascii.eqlIgnoreCase(raw, "CONNECT")) return .CONNECT;
    if (std.ascii.eqlIgnoreCase(raw, "TRACE")) return .TRACE;
    if (std.ascii.eqlIgnoreCase(raw, "QUERY")) return .QUERY;

    return error.Unexpected;
}

fn parseUrl(raw: []const u8) FetchError!std.Uri {
    if (raw.len == 0) return error.InvalidUrl;

    for (raw) |byte| {
        if (byte <= 0x20 or byte == 0x7f) return error.InvalidUrl;
    }

    var uri = std.Uri.parse(raw) catch return error.InvalidUrl;

    if (!std.ascii.eqlIgnoreCase(uri.scheme, "http") and !std.ascii.eqlIgnoreCase(uri.scheme, "https")) {
        return error.InvalidUrl;
    }

    if (uri.user != null or uri.password != null) return error.InvalidUrl;
    if (uri.host == null) return error.InvalidUrl;

    const empty_host = switch (uri.host.?) {
        .raw => |host| host.len == 0,
        .percent_encoded => |host| host.len == 0,
    };

    if (empty_host) return error.InvalidUrl;

    uri.scheme = if (std.ascii.eqlIgnoreCase(uri.scheme, "https")) "https" else "http";

    return uri;
}

fn validateHeader(name: []const u8, value: []const u8) FetchError!void {
    if (name.len == 0) return error.InvalidHttpHeader;

    for (name) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and std.mem.indexOfScalar(u8, "!#$%&'*+-.^_`|~", byte) == null) {
            return error.InvalidHttpHeader;
        }
    }

    for (value) |byte| {
        if (byte == '\r' or byte == '\n' or byte == 0) return error.InvalidHttpHeader;
        if ((byte < 0x20 and byte != '\t') or byte == 0x7f) return error.InvalidHttpHeader;
    }
}

fn prepareHeaders(allocator: Allocator, names: []const []const u8, values: []const []const u8) FetchError![]std.http.Header {
    if (names.len != values.len) return error.InvalidHttpHeader;
    if (names.len == 0) return &.{};

    const headers = allocator.alloc(std.http.Header, names.len) catch return error.OutOfMemory;

    errdefer allocator.free(headers);

    for (names, values, headers) |name, value, *out| {
        try validateHeader(name, value);

        out.* = .{ .name = name, .value = value };
    }

    return headers;
}

fn executeOnce(
    allocator: Allocator,
    io: std.Io,
    method: std.http.Method,
    uri: std.Uri,
    body_payload: []const u8,
    extra_headers: []const std.http.Header,
    want_body: bool,
    max_body_bytes: u64,
) FetchError!FetchResult {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const temp = arena.allocator();
    const is_tls = std.ascii.eqlIgnoreCase(uri.scheme, "https");

    var client = std.http.Client{
        .allocator = temp,
        .io = io,
        .read_buffer_size = transport.initial_head_buffer_size,
        .write_buffer_size = 1024,
    };

    if (is_tls) {
        if (std.http.Client.disable_tls) return error.TlsFailure;

        client.ca_bundle = transport.getRootCaBundle(io) catch |err| return mapFetchError(err);
        client.now = std.Io.Clock.real.now(io);
    }

    defer {
        if (!std.http.Client.disable_tls) client.ca_bundle = .empty;

        client.deinit();
    }

    var req = client.request(method, uri, .{
        .redirect_behavior = .unhandled,
        .handle_continue = false,
        .keep_alive = false,
        .extra_headers = extra_headers,
    }) catch |err| return mapFetchError(err);

    defer req.deinit();

    if (method.requestHasBody()) {
        req.transfer_encoding = .{ .content_length = body_payload.len };

        var body = req.sendBodyUnflushed(&.{}) catch |err| return mapFetchError(err);

        body.writer.writeAll(body_payload) catch |err| return mapFetchError(err);
        body.end() catch |err| return mapFetchError(err);
        req.connection.?.flush() catch |err| return mapFetchError(err);
    } else {
        req.sendBodiless() catch |err| return mapFetchError(err);
    }

    var response = req.receiveHead(&.{}) catch |err| return mapFetchError(err);
    const status: u16 = @backingInt(response.head.status);

    if (!want_body) {
        return .{ .status = status, .body = null };
    }

    const no_body = method == .HEAD or response.head.status == .no_content or response.head.status == .not_modified;

    if (no_body) {
        const empty = allocator.alloc(u8, 0) catch return error.OutOfMemory;

        return .{ .status = status, .body = empty };
    }

    var buf: [8192]u8 = undefined;
    var reader = response.reader(&buf);
    const bytes = reader.allocRemaining(allocator, .limited64(max_body_bytes)) catch |err| return mapFetchError(err);

    return .{ .status = status, .body = bytes };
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

fn perform(
    allocator: Allocator,
    io: std.Io,
    method_raw: []const u8,
    url_raw: []const u8,
    body_payload: []const u8,
    header_names: []const []const u8,
    header_values: []const []const u8,
    requested_timeout_ms: u64,
    want_body: bool,
    max_body_bytes: u64,
) FetchError!FetchResult {
    const method = try parseMethod(method_raw);
    const uri = try parseUrl(url_raw);
    const extra_headers = try prepareHeaders(allocator, header_names, header_values);

    defer if (extra_headers.len > 0) allocator.free(extra_headers);

    if (request_context.isAborted(io)) return error.Canceled;

    const timeout_ms: u64 = if (request_context.remainingMs(io)) |rem| blk: {
        if (rem == 0) return error.Timeout;

        break :blk if (requested_timeout_ms > 0) @min(requested_timeout_ms, rem) else rem;
    } else requested_timeout_ms;

    const inner_io = request_context.unwrapIo(io);

    if (timeout_ms == 0 or !transport.canTime(inner_io)) {
        return executeOnce(allocator, inner_io, method, uri, body_payload, extra_headers, want_body, max_body_bytes);
    }

    const Completion = union(enum) {
        done: FetchError!FetchResult,
        timed_out: error{Canceled}!void,
    };

    var completions: [2]Completion = undefined;
    var tasks = std.Io.Select(Completion).init(inner_io, &completions);

    defer tasks.cancelDiscard();

    tasks.concurrent(.done, executeOnce, .{ allocator, inner_io, method, uri, body_payload, extra_headers, want_body, max_body_bytes }) catch |err| switch (err) {
        error.ConcurrencyUnavailable => return executeOnce(allocator, inner_io, method, uri, body_payload, extra_headers, want_body, max_body_bytes),
    };

    tasks.concurrent(.timed_out, sleepTimeout, .{ io, inner_io, timeout_ms }) catch |err| switch (err) {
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
                .done => |res| if (res) |ok| {
                    if (ok.body) |b| allocator.free(b);
                } else |_| {},
                .timed_out => {},
            };

            try timer_result;

            return error.Timeout;
        },
    }
}

pub fn fetch(allocator: Allocator, io: std.Io, input: anytype) FetchError![]const u8 {
    const result = try perform(
        allocator,
        io,
        input.method,
        input.url,
        input.body,
        input.header_names,
        input.header_values,
        input.timeout_ms,
        true,
        input.max_body_bytes,
    );

    return result.body.?;
}

pub fn fetchStatus(allocator: Allocator, io: std.Io, input: anytype) StatusError!u16 {
    const result = perform(
        allocator,
        io,
        input.method,
        input.url,
        input.body,
        input.header_names,
        input.header_values,
        input.timeout_ms,
        false,
        0,
    ) catch |err| return mapStatusError(err);

    return result.status;
}
