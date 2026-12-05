const std = @import("std");
const api = @import("zxc_abi").native.@"std:http";
const fast = @import("bytes_backend");

pub fn validate(input: api.Options) !std.Uri {
    if (!fast.isValidUtf8(input.url)) return error.InvalidUtf8;

    for (input.url) |byte| if (byte <= 0x20 or byte == 0x7f) return error.InvalidUrl;
    if (input.max_header_bytes == 0 or input.max_header_bytes > 16 * 1024 * 1024) return error.InvalidHeaderLimit;
    if (!method(input.method).requestHasBody() and input.body != null) return error.UnsupportedRequestBody;

    var uri = try std.Uri.parse(input.url);

    try validateUri(&uri);

    return uri;
}

pub fn validateUri(uri: *std.Uri) !void {
    if (!std.ascii.eqlIgnoreCase(uri.scheme, "http") and !std.ascii.eqlIgnoreCase(uri.scheme, "https")) return error.UnsupportedUriScheme;
    if (std.http.Client.disable_tls and std.ascii.eqlIgnoreCase(uri.scheme, "https")) return error.TlsDisabled;
    if (uri.user != null or uri.password != null) return error.UrlCredentialsUnsupported;
    if (uri.host == null) return error.UriMissingHost;

    if (switch (uri.host.?) {
        .raw => |host| host.len == 0,
        .percent_encoded => |host| host.len == 0,
    }) return error.UriMissingHost;

    uri.scheme = if (std.ascii.eqlIgnoreCase(uri.scheme, "https")) "https" else "http";
}

pub fn effectivePort(uri: std.Uri) u16 {
    if (uri.port) |port| return port;

    return if (std.ascii.eqlIgnoreCase(uri.scheme, "https")) 443 else 80;
}

pub fn sameOrigin(a: std.Uri, b: std.Uri) bool {
    if (!std.ascii.eqlIgnoreCase(a.scheme, b.scheme)) return false;
    if (effectivePort(a) != effectivePort(b)) return false;

    var buf_a: [std.Io.net.HostName.max_len]u8 = undefined;
    var buf_b: [std.Io.net.HostName.max_len]u8 = undefined;
    const host_a = std.Io.net.HostName.fromUri(a, &buf_a) catch return false;
    const host_b = std.Io.net.HostName.fromUri(b, &buf_b) catch return false;

    return host_a.eql(host_b);
}

pub fn method(value: api.Method) std.http.Method {
    return switch (value) {
        .Get => .GET,
        .Head => .HEAD,
        .Post => .POST,
        .Put => .PUT,
        .Patch => .PATCH,
        .Delete => .DELETE,
        .Options => .OPTIONS,
    };
}
