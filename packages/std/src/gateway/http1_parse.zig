const std = @import("std");
pub const max_header_count: usize = 128;
pub const max_trailer_bytes: usize = 8192;

pub const Method = enum {
    GET,
    HEAD,
    POST,
    PUT,
    DELETE,
    CONNECT,
    OPTIONS,
    TRACE,
    PATCH,
    pub fn parse(bytes: []const u8) ?Method {
        if (bytes.len < 3 or bytes.len > 7) return null;

        return switch (bytes[0]) {
            'G' => if (std.mem.eql(u8, bytes, "GET")) .GET else null,
            'H' => if (std.mem.eql(u8, bytes, "HEAD")) .HEAD else null,
            'P' => switch (bytes.len) {
                3 => if (std.mem.eql(u8, bytes, "PUT")) .PUT else null,
                4 => if (std.mem.eql(u8, bytes, "POST")) .POST else null,
                5 => if (std.mem.eql(u8, bytes, "PATCH")) .PATCH else null,
                else => null,
            },
            'D' => if (std.mem.eql(u8, bytes, "DELETE")) .DELETE else null,
            'C' => if (std.mem.eql(u8, bytes, "CONNECT")) .CONNECT else null,
            'O' => if (std.mem.eql(u8, bytes, "OPTIONS")) .OPTIONS else null,
            'T' => if (std.mem.eql(u8, bytes, "TRACE")) .TRACE else null,
            else => null,
        };
    }

    pub fn name(self: Method) []const u8 {
        return @tagName(self);
    }
};

pub const HeaderError = error{
    Incomplete,
    HeaderTooLarge,
    BadRequest,
    UnsupportedMediaType,
    ExpectationFailed,
    PayloadTooLarge,
};

pub const ParsedHead = struct {
    method: Method,
    target: []const u8,
    path: []const u8,
    query: []const u8,
    raw_head: []const u8,
    head_end: usize,
    keep_alive: bool,
    content_length: ?usize,
    chunked: bool,
    expect_continue: bool,
};

fn isTchar(b: u8) bool {
    return switch (b) {
        '0'...'9', 'A'...'Z', 'a'...'z', '!', '#', '$', '%', '&', '\'', '*', '+', '-', '.', '^', '_', '`', '|', '~' => true,
        else => false,
    };
}

pub fn isValidTarget(target: []const u8) bool {
    for (target) |b| {
        if (b < 0x21 or b >= 0x7f) return false;
    }

    return target.len != 0;
}

pub fn isValidHeaderName(name: []const u8) bool {
    for (name) |b| {
        if (!isTchar(b)) return false;
    }

    return name.len != 0;
}

pub fn isValidHeaderValue(val: []const u8) bool {
    for (val) |b| {
        if (b == 0 or b == '\r' or b == '\n') return false;
        if (b < 0x20 and b != '\t') return false;
        if (b == 0x7f) return false;
    }

    return true;
}

fn trimOws(slice: []const u8) []const u8 {
    var start: usize = 0;
    var end: usize = slice.len;

    while (start < end and (slice[start] == ' ' or slice[start] == '\t')) start += 1;
    while (end > start and (slice[end - 1] == ' ' or slice[end - 1] == '\t')) end -= 1;

    return slice[start..end];
}

pub fn parseHead(buf: []const u8, max_header_bytes: usize) HeaderError!ParsedHead {
    const search_end = @min(buf.len, max_header_bytes);
    const hdr_boundary = std.mem.indexOf(u8, buf[0..search_end], "\r\n\r\n");

    if (hdr_boundary == null) {
        if (buf.len >= max_header_bytes) return error.HeaderTooLarge;

        return error.Incomplete;
    }

    const boundary = hdr_boundary.?;
    const head_end = boundary + 4;

    if (head_end > max_header_bytes) return error.HeaderTooLarge;

    const raw_head = buf[0..head_end];
    const req_line_end = std.mem.indexOf(u8, buf[0..boundary], "\r\n") orelse boundary;
    const req_line = buf[0..req_line_end];
    const sp1 = std.mem.indexOfScalar(u8, req_line, ' ') orelse return error.BadRequest;

    if (sp1 == 0) return error.BadRequest;

    const method = Method.parse(req_line[0..sp1]) orelse return error.BadRequest;
    const after_m = req_line[sp1 + 1 ..];
    const sp2 = std.mem.indexOfScalar(u8, after_m, ' ') orelse return error.BadRequest;
    const target = after_m[0..sp2];
    const version = after_m[sp2 + 1 ..];

    if (!isValidTarget(target)) return error.BadRequest;

    var keep_alive = if (std.mem.eql(u8, version, "HTTP/1.1"))
        true

    else if (std.mem.eql(u8, version, "HTTP/1.0"))
        false
    else
        return error.BadRequest;

    const q_idx = std.mem.indexOfScalar(u8, target, '?');
    const path = if (q_idx) |q| target[0..q] else target;
    const query = if (q_idx) |q| target[q + 1 ..] else target[target.len..target.len];
    var content_length: ?usize = null;
    var chunked = false;
    var seen_host = false;
    var seen_te = false;
    var header_count: usize = 0;
    var expect_continue = false;
    var pos = if (req_line_end < boundary) req_line_end + 2 else boundary;

    while (pos < boundary) {
        if (header_count >= max_header_count) return error.HeaderTooLarge;

        header_count += 1;
        const line_end = std.mem.indexOfPos(u8, buf[0..boundary], pos, "\r\n") orelse boundary;
        const line = buf[pos..line_end];
        pos = if (line_end < boundary) line_end + 2 else boundary;

        const colon = std.mem.indexOfScalar(u8, line, ':') orelse return error.BadRequest;
        const hname = line[0..colon];

        if (!isValidHeaderName(hname)) return error.BadRequest;

        const hval = trimOws(line[colon + 1 ..]);

        if (!isValidHeaderValue(hval)) return error.BadRequest;

        if (std.ascii.eqlIgnoreCase(hname, "host")) {
            if (seen_host or hval.len == 0) return error.BadRequest;

            seen_host = true;
        } else if (std.ascii.eqlIgnoreCase(hname, "connection")) {
            var tok_it = std.mem.splitScalar(u8, hval, ',');

            while (tok_it.next()) |raw_tok| {
                const tok = trimOws(raw_tok);

                if (std.ascii.eqlIgnoreCase(tok, "close")) {
                    keep_alive = false;
                } else if (std.ascii.eqlIgnoreCase(tok, "keep-alive")) {
                    keep_alive = true;
                }
            }
        } else if (std.ascii.eqlIgnoreCase(hname, "content-length")) {
            if (hval.len == 0) return error.BadRequest;

            for (hval) |d| {
                if (d < '0' or d > '9') return error.BadRequest;
            }

            const parsed_cl = std.fmt.parseInt(usize, hval, 10) catch return error.PayloadTooLarge;

            if (content_length) |prev| {
                if (prev != parsed_cl) return error.BadRequest;
            } else {
                content_length = parsed_cl;
            }
        } else if (std.ascii.eqlIgnoreCase(hname, "transfer-encoding")) {
            if (seen_te or !std.ascii.eqlIgnoreCase(hval, "chunked")) return error.BadRequest;

            seen_te = true;
            chunked = true;
        } else if (std.ascii.eqlIgnoreCase(hname, "content-encoding")) {
            if (hval.len > 0 and !std.ascii.eqlIgnoreCase(hval, "identity")) {
                return error.UnsupportedMediaType;
            }
        } else if (std.ascii.eqlIgnoreCase(hname, "expect")) {
            if (hval.len > 0) {
                if (!std.ascii.eqlIgnoreCase(hval, "100-continue")) {
                    return error.ExpectationFailed;
                }

                expect_continue = true;
            }
        }
    }

    if (chunked and content_length != null) return error.BadRequest;

    return .{
        .method = method,
        .target = target,
        .path = path,
        .query = query,
        .raw_head = raw_head,
        .head_end = head_end,
        .keep_alive = keep_alive,
        .content_length = content_length,
        .chunked = chunked,
        .expect_continue = expect_continue,
    };
}

pub const ChunkedError = error{
    InvalidChunk,
    PayloadTooLarge,
    OutOfMemory,
};

pub const ChunkedDecoder = struct {
    pub const Stage = enum {
        size_line,
        chunk_data,
        chunk_cr,
        chunk_lf,
        trailer_line,
        done,
    };

    stage: Stage = .size_line,
    chunk_rem: usize = 0,
    trailer_bytes: usize = 0,
    line_len: usize = 0,
    line_buf: [256]u8 = undefined,
    saw_cr: bool = false,
    pub fn reset(self: *ChunkedDecoder) void {
        self.stage = .size_line;
        self.chunk_rem = 0;
        self.trailer_bytes = 0;
        self.line_len = 0;
        self.saw_cr = false;
    }

    pub fn feed(
        self: *ChunkedDecoder,
        gpa: std.mem.Allocator,
        input: []const u8,
        out: *std.ArrayList(u8),
        max_body_bytes: usize,
    ) ChunkedError!usize {
        var pos: usize = 0;

        while (pos < input.len and self.stage != .done) {
            if (self.stage == .size_line or self.stage == .trailer_line) {
                if (self.stage == .trailer_line) {
                    self.trailer_bytes += 1;

                    if (self.trailer_bytes > max_trailer_bytes) return error.InvalidChunk;
                }

                const b = input[pos];

                pos += 1;

                if (self.saw_cr) {
                    if (b != '\n') return error.InvalidChunk;

                    self.saw_cr = false;

                    const line = self.line_buf[0..self.line_len];
                    self.line_len = 0;

                    if (self.stage == .size_line) {
                        const semi = std.mem.indexOfScalar(u8, line, ';');
                        const size_part = trimOws(if (semi) |s| line[0..s] else line);

                        if (size_part.len == 0) return error.InvalidChunk;

                        const sz = std.fmt.parseInt(usize, size_part, 16) catch return error.InvalidChunk;

                        if (sz == 0) {
                            self.stage = .trailer_line;
                        } else {
                            if (sz > max_body_bytes or out.items.len > max_body_bytes - sz) {
                                return error.PayloadTooLarge;
                            }

                            try out.ensureUnusedCapacity(gpa, sz);

                            self.chunk_rem = sz;
                            self.stage = .chunk_data;
                        }
                    } else {
                        if (line.len == 0) {
                            self.stage = .done;

                            break;
                        }
                    }

                    continue;
                }

                if (b == '\r') {
                    self.saw_cr = true;

                    continue;
                }

                if (b == '\n') return error.InvalidChunk;
                if (self.line_len >= self.line_buf.len) return error.InvalidChunk;

                self.line_buf[self.line_len] = b;
                self.line_len += 1;
            } else if (self.stage == .chunk_data) {
                const avail = input.len - pos;
                const take = @min(avail, self.chunk_rem);

                try out.appendSlice(gpa, input[pos .. pos + take]);

                pos += take;
                self.chunk_rem -= take;

                if (self.chunk_rem == 0) self.stage = .chunk_cr;
            } else if (self.stage == .chunk_cr) {
                if (input[pos] != '\r') return error.InvalidChunk;

                pos += 1;
                self.stage = .chunk_lf;
            } else if (self.stage == .chunk_lf) {
                if (input[pos] != '\n') return error.InvalidChunk;

                pos += 1;
                self.stage = .size_line;
            }
        }

        return pos;
    }
};
