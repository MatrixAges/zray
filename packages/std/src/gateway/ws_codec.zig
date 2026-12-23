const std = @import("std");
const http = @import("http1_parse.zig");
pub const max_header_count: usize = http.max_header_count;
pub const WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";

pub const Opcode = enum(u4) {
    continuation = 0x0,
    text = 0x1,
    binary = 0x2,
    close = 0x8,
    ping = 0x9,
    pong = 0xA,
    pub fn fromU4(v: u4) ?Opcode {
        return switch (v) {
            0x0 => .continuation,
            0x1 => .text,
            0x2 => .binary,
            0x8 => .close,
            0x9 => .ping,
            0xA => .pong,
            else => null,
        };
    }

    pub fn isControl(self: Opcode) bool {
        return (@backingInt(self) & 0x8) != 0;
    }
};

pub const CloseCode = enum(u16) {
    normal = 1000,
    going_away = 1001,
    protocol_error = 1002,
    unsupported_data = 1003,
    invalid_payload = 1007,
    policy_violation = 1008,
    message_too_big = 1009,
    internal_error = 1011,
};

pub const UpgradeError = error{
    Incomplete,
    HeaderTooLarge,
    MethodNotAllowed,
    BadRequest,
    UpgradeRequired,
};

pub const UpgradeRequest = struct {
    target: []const u8,
    path: []const u8,
    query: []const u8,
    raw_head: []const u8,
    head_end: usize,
    sec_key: [24]u8,
};

pub const FrameError = error{
    Incomplete,
    ProtocolError,
};

pub const FrameHeader = struct {
    fin: bool,
    opcode: Opcode,
    masked: bool,
    payload_len: usize,
    mask_key: [4]u8,
    hdr_len: usize,
};

fn trimOws(slice: []const u8) []const u8 {
    var start: usize = 0;
    var end: usize = slice.len;

    while (start < end and (slice[start] == ' ' or slice[start] == '\t')) start += 1;
    while (end > start and (slice[end - 1] == ' ' or slice[end - 1] == '\t')) end -= 1;

    return slice[start..end];
}

fn containsCsvTokenIgnoreCase(value: []const u8, expected: []const u8) bool {
    var it = std.mem.splitScalar(u8, value, ',');

    while (it.next()) |part| {
        if (std.ascii.eqlIgnoreCase(trimOws(part), expected)) return true;
    }

    return false;
}

fn isValidBase64Key16(key: []const u8) bool {
    if (key.len != 24) return false;
    if (key[22] != '=' or key[23] != '=') return false;

    for (key[0..22]) |b| {
        const ok = (b >= 'A' and b <= 'Z') or
            (b >= 'a' and b <= 'z') or
            (b >= '0' and b <= '9') or
            b == '+' or b == '/';

        if (!ok) return false;
    }

    var decoded: [16]u8 = undefined;

    std.base64.standard.Decoder.decode(&decoded, key) catch return false;

    return true;
}

/// Validates and extracts an RFC 6455 HTTP/1.1 WebSocket Upgrade request head.
pub fn parseUpgradeRequest(buf: []const u8, max_header_bytes: usize) UpgradeError!UpgradeRequest {
    const search_end = @min(buf.len, max_header_bytes);
    const hdr_boundary = std.mem.indexOf(u8, buf[0..search_end], "\r\n\r\n");

    if (hdr_boundary == null) {
        if (buf.len >= max_header_bytes) return error.HeaderTooLarge;

        return error.Incomplete;
    }

    const boundary = hdr_boundary.?;
    const head_end = boundary + 4;

    if (head_end > max_header_bytes) return error.HeaderTooLarge;

    const head_bytes = buf[0..boundary];
    const line_end = std.mem.indexOf(u8, head_bytes, "\r\n") orelse return error.BadRequest;
    const req_line = head_bytes[0..line_end];
    const sp1 = std.mem.indexOfScalar(u8, req_line, ' ') orelse return error.BadRequest;
    const method_bytes = req_line[0..sp1];

    if (!std.mem.eql(u8, method_bytes, "GET")) return error.MethodNotAllowed;

    const rest_line = req_line[sp1 + 1 ..];
    const sp2 = std.mem.indexOfScalar(u8, rest_line, ' ') orelse return error.BadRequest;
    const target = rest_line[0..sp2];
    const version = rest_line[sp2 + 1 ..];

    if (!http.isValidTarget(target) or target[0] != '/') return error.BadRequest;
    if (!std.mem.eql(u8, version, "HTTP/1.1")) return error.BadRequest;

    const q_idx = std.mem.indexOfScalar(u8, target, '?');
    const path = if (q_idx) |qi| target[0..qi] else target;
    const query = if (q_idx) |qi| target[qi + 1 ..] else &[_]u8{};
    var has_host = false;
    var has_upgrade_ws = false;
    var has_conn_upgrade = false;
    var has_version_13 = false;
    var sec_key: ?[24]u8 = null;
    var pos: usize = line_end + 2;
    var header_count: usize = 0;

    while (pos <= boundary) {
        if (header_count >= max_header_count) return error.HeaderTooLarge;

        header_count += 1;
        const next_rel = std.mem.indexOf(u8, head_bytes[pos..], "\r\n");
        const hdr_line = if (next_rel) |rel| head_bytes[pos .. pos + rel] else head_bytes[pos..];

        if (next_rel) |rel| {
            pos += rel + 2;
        } else {
            pos = boundary + 1;
        }

        const colon = std.mem.indexOfScalar(u8, hdr_line, ':') orelse return error.BadRequest;
        const name = hdr_line[0..colon];

        if (!http.isValidHeaderName(name)) return error.BadRequest;

        const val = trimOws(hdr_line[colon + 1 ..]);

        if (!http.isValidHeaderValue(val)) return error.BadRequest;

        if (std.ascii.eqlIgnoreCase(name, "host")) {
            if (has_host or val.len == 0) return error.BadRequest;

            has_host = true;
        } else if (std.ascii.eqlIgnoreCase(name, "upgrade")) {
            if (std.ascii.eqlIgnoreCase(val, "websocket")) has_upgrade_ws = true;
        } else if (std.ascii.eqlIgnoreCase(name, "connection")) {
            if (containsCsvTokenIgnoreCase(val, "upgrade")) has_conn_upgrade = true;
        } else if (std.ascii.eqlIgnoreCase(name, "sec-websocket-version")) {
            if (std.mem.eql(u8, val, "13")) has_version_13 = true;
        } else if (std.ascii.eqlIgnoreCase(name, "sec-websocket-key")) {
            if (!isValidBase64Key16(val)) return error.BadRequest;

            var copied: [24]u8 = undefined;

            @memcpy(&copied, val);

            sec_key = copied;
        }
    }

    if (!has_host) return error.BadRequest;
    if (!has_upgrade_ws or !has_conn_upgrade) return error.UpgradeRequired;
    if (!has_version_13 or sec_key == null) return error.BadRequest;

    return .{
        .target = target,
        .path = path,
        .query = query,
        .raw_head = head_bytes,
        .head_end = head_end,
        .sec_key = sec_key.?,
    };
}

/// Computes the 28-byte base64 RFC 6455 Sec-WebSocket-Accept digest from `sec_key`.
pub fn computeAcceptKey(sec_key: []const u8, out: *[28]u8) void {
    var hasher = std.crypto.hash.Sha1.init(.{});

    hasher.update(sec_key);
    hasher.update(WS_GUID);

    var digest: [20]u8 = undefined;

    hasher.final(&digest);

    _ = std.base64.standard.Encoder.encode(out, &digest);
}

/// Formats a complete HTTP/1.1 101 Switching Protocols response into `out`.
pub fn formatHandshakeResponse(sec_key: []const u8, out: *[256]u8) []const u8 {
    var accept: [28]u8 = undefined;

    computeAcceptKey(sec_key, &accept);

    return std.fmt.bufPrint(
        out,
        "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {s}\r\n\r\n",
        .{accept[0..]},
    ) catch unreachable;
}

/// Parses an RFC 6455 frame header from `buf`, returning `error.Incomplete` until full header bytes arrive.
pub fn parseFrameHeader(buf: []const u8) FrameError!FrameHeader {
    if (buf.len < 2) return error.Incomplete;

    const b0 = buf[0];
    const b1 = buf[1];
    const rsv = (b0 >> 4) & 0x07;

    if (rsv != 0) return error.ProtocolError;

    const opcode = Opcode.fromU4(@truncate(b0 & 0x0F)) orelse return error.ProtocolError;
    const fin = (b0 & 0x80) != 0;
    const masked = (b1 & 0x80) != 0;
    const len7: u7 = @truncate(b1 & 0x7F);

    if (opcode.isControl() and (!fin or len7 > 125)) return error.ProtocolError;

    var offset: usize = 2;
    var payload_len: usize = len7;

    if (len7 == 126) {
        if (buf.len < 4) return error.Incomplete;

        payload_len = std.mem.readInt(u16, buf[2..4], .big);
        offset = 4;
    } else if (len7 == 127) {
        if (buf.len < 10) return error.Incomplete;

        const len64 = std.mem.readInt(u64, buf[2..10], .big);

        if ((len64 & (@as(u64, 1) << 63)) != 0) return error.ProtocolError;
        if (len64 > std.math.maxInt(usize)) return error.ProtocolError;

        payload_len = @intCast(len64);
        offset = 10;
    }

    var mask_key: [4]u8 = .{ 0, 0, 0, 0 };

    if (masked) {
        if (buf.len < offset + 4) return error.Incomplete;

        @memcpy(&mask_key, buf[offset..][0..4]);

        offset += 4;
    }

    return .{
        .fin = fin,
        .opcode = opcode,
        .masked = masked,
        .payload_len = payload_len,
        .mask_key = mask_key,
        .hdr_len = offset,
    };
}

/// Unmasks `data` in place starting at frame payload byte `offset` mod 4.
pub fn unmaskInPlace(data: []u8, mask_key: [4]u8, offset: usize) void {
    var i: usize = 0;

    if ((offset & 3) == 0) {
        const m32 = @as(u32, mask_key[0]) |
            (@as(u32, mask_key[1]) << 8) |
            (@as(u32, mask_key[2]) << 16) |
            (@as(u32, mask_key[3]) << 24);

        const aligned_end = data.len & ~@as(usize, 3);

        while (i < aligned_end) : (i += 4) {
            const word = std.mem.readInt(u32, data[i..][0..4], .little);

            std.mem.writeInt(u32, data[i..][0..4], word ^ m32, .little);
        }
    }

    while (i < data.len) : (i += 1) {
        data[i] ^= mask_key[(offset + i) & 3];
    }
}

/// Writes an unmasked server-to-client RFC 6455 frame header into `out`.
pub fn writeFrameHeader(out: *[10]u8, fin: bool, opcode: Opcode, payload_len: usize) []const u8 {
    out[0] = (if (fin) @as(u8, 0x80) else 0) | @backingInt(opcode);

    if (payload_len <= 125) {
        out[1] = @intCast(payload_len);

        return out[0..2];
    } else if (payload_len <= 65535) {
        out[1] = 126;

        std.mem.writeInt(u16, out[2..4], @intCast(payload_len), .big);

        return out[0..4];
    } else {
        out[1] = 127;

        std.mem.writeInt(u64, out[2..10], @intCast(payload_len), .big);

        return out[0..10];
    }
}
