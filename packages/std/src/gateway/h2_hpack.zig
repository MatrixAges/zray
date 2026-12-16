const std = @import("std");
pub const CLIENT_PREFACE = "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n";
pub const FRAME_HEADER_LEN: usize = 9;
pub const DEFAULT_MAX_FRAME_SIZE: usize = 16384;
pub const MAX_FRAME_SIZE_LIMIT: usize = 16_777_215;
pub const DEFAULT_WINDOW_SIZE: u31 = 65535;
pub const GRPC_HEADER_LEN: usize = 5;
pub const FLAG_END_STREAM: u8 = 0x01;
pub const FLAG_ACK: u8 = 0x01;
pub const FLAG_END_HEADERS: u8 = 0x04;
pub const FLAG_PADDED: u8 = 0x08;
pub const FLAG_PRIORITY: u8 = 0x20;

pub const FrameType = enum(u8) {
    data = 0x0,
    headers = 0x1,
    priority = 0x2,
    rst_stream = 0x3,
    settings = 0x4,
    push_promise = 0x5,
    ping = 0x6,
    goaway = 0x7,
    window_update = 0x8,
    continuation = 0x9,
    _,
};

pub const FrameHeader = struct {
    length: u24,
    frame_type: FrameType,
    flags: u8,
    stream_id: u31,
};

pub const GrpcFrame = struct {
    compressed: bool,
    payload: []const u8,
    total_len: usize,
};

pub const HeaderField = struct {
    name: []const u8,
    value: []const u8,
};

pub fn parseFrameHeader(buf: []const u8) ?FrameHeader {
    if (buf.len < FRAME_HEADER_LEN) return null;

    const len: u24 = (@as(u24, buf[0]) << 16) | (@as(u24, buf[1]) << 8) | @as(u24, buf[2]);
    const ft: FrameType = @fromBackingInt(@intCast(buf[3]));
    const flags = buf[4];
    const sid: u31 = @intCast(std.mem.readInt(u32, buf[5..9], .big) & 0x7FFF_FFFF);

    return .{
        .length = len,
        .frame_type = ft,
        .flags = flags,
        .stream_id = sid,
    };
}

pub fn writeFrameHeader(out: *[FRAME_HEADER_LEN]u8, frame_type: FrameType, flags: u8, stream_id: u31, length: u24) void {
    out[0] = @intCast((length >> 16) & 0xFF);
    out[1] = @intCast((length >> 8) & 0xFF);
    out[2] = @intCast(length & 0xFF);
    out[3] = @backingInt(frame_type);
    out[4] = flags;

    std.mem.writeInt(u32, out[5..9], @as(u32, stream_id), .big);
}

pub fn parseGrpcFrame(buf: []const u8, max_msg_bytes: usize) !?GrpcFrame {
    if (buf.len < GRPC_HEADER_LEN) return null;

    const comp_flag = buf[0];

    if (comp_flag > 1) return error.InvalidGrpcCompression;

    const msg_len: usize = @intCast(std.mem.readInt(u32, buf[1..5], .big));

    if (msg_len > max_msg_bytes) return error.GrpcMessageTooLarge;

    const total = std.math.add(usize, GRPC_HEADER_LEN, msg_len) catch return error.GrpcMessageTooLarge;

    if (buf.len < total) return null;

    return .{
        .compressed = comp_flag == 1,
        .payload = buf[GRPC_HEADER_LEN..total],
        .total_len = total,
    };
}

pub fn writeGrpcFrameHeader(out: *[GRPC_HEADER_LEN]u8, compressed: bool, payload_len: usize) !void {
    if (payload_len > std.math.maxInt(u32)) return error.GrpcMessageTooLarge;

    out[0] = if (compressed) 1 else 0;

    std.mem.writeInt(u32, out[1..5], @intCast(payload_len), .big);
}

pub const STATIC_TABLE = [_]HeaderField{
    .{ .name = ":authority", .value = "" },
    .{ .name = ":method", .value = "GET" },
    .{ .name = ":method", .value = "POST" },
    .{ .name = ":path", .value = "/" },
    .{ .name = ":path", .value = "/index.html" },
    .{ .name = ":scheme", .value = "http" },
    .{ .name = ":scheme", .value = "https" },
    .{ .name = ":status", .value = "200" },
    .{ .name = ":status", .value = "204" },
    .{ .name = ":status", .value = "206" },
    .{ .name = ":status", .value = "304" },
    .{ .name = ":status", .value = "400" },
    .{ .name = ":status", .value = "404" },
    .{ .name = ":status", .value = "500" },
    .{ .name = "accept-charset", .value = "" },
    .{ .name = "accept-encoding", .value = "gzip, deflate" },
    .{ .name = "accept-language", .value = "" },
    .{ .name = "accept-ranges", .value = "" },
    .{ .name = "accept", .value = "" },
    .{ .name = "access-control-allow-origin", .value = "" },
    .{ .name = "age", .value = "" },
    .{ .name = "allow", .value = "" },
    .{ .name = "authorization", .value = "" },
    .{ .name = "cache-control", .value = "" },
    .{ .name = "content-disposition", .value = "" },
    .{ .name = "content-encoding", .value = "" },
    .{ .name = "content-language", .value = "" },
    .{ .name = "content-length", .value = "" },
    .{ .name = "content-location", .value = "" },
    .{ .name = "content-range", .value = "" },
    .{ .name = "content-type", .value = "" },
    .{ .name = "cookie", .value = "" },
    .{ .name = "date", .value = "" },
    .{ .name = "etag", .value = "" },
    .{ .name = "expect", .value = "" },
    .{ .name = "expires", .value = "" },
    .{ .name = "from", .value = "" },
    .{ .name = "host", .value = "" },
    .{ .name = "if-match", .value = "" },
    .{ .name = "if-modified-since", .value = "" },
    .{ .name = "if-none-match", .value = "" },
    .{ .name = "if-range", .value = "" },
    .{ .name = "if-unmodified-since", .value = "" },
    .{ .name = "last-modified", .value = "" },
    .{ .name = "link", .value = "" },
    .{ .name = "location", .value = "" },
    .{ .name = "max-forwards", .value = "" },
    .{ .name = "proxy-authenticate", .value = "" },
    .{ .name = "proxy-authorization", .value = "" },
    .{ .name = "range", .value = "" },
    .{ .name = "referer", .value = "" },
    .{ .name = "refresh", .value = "" },
    .{ .name = "retry-after", .value = "" },
    .{ .name = "server", .value = "" },
    .{ .name = "set-cookie", .value = "" },
    .{ .name = "strict-transport-security", .value = "" },
    .{ .name = "transfer-encoding", .value = "" },
    .{ .name = "user-agent", .value = "" },
    .{ .name = "vary", .value = "" },
    .{ .name = "via", .value = "" },
    .{ .name = "www-authenticate", .value = "" },
};

const HuffCode = struct {
    code: u32,
    bits: u6,
};

// RFC 7541 Appendix B Huffman codes for symbols 0..255.
pub const HUFFMAN_CODES = [256]HuffCode{
    .{ .code = 0x1ff8, .bits = 13 },    .{ .code = 0x7fffd8, .bits = 23 },   .{ .code = 0xfffffe2, .bits = 28 },  .{ .code = 0xfffffe3, .bits = 28 },
    .{ .code = 0xfffffe4, .bits = 28 }, .{ .code = 0xfffffe5, .bits = 28 },  .{ .code = 0xfffffe6, .bits = 28 },  .{ .code = 0xfffffe7, .bits = 28 },
    .{ .code = 0xfffffe8, .bits = 28 }, .{ .code = 0xffffea, .bits = 24 },   .{ .code = 0x3ffffffc, .bits = 30 }, .{ .code = 0xfffffe9, .bits = 28 },
    .{ .code = 0xfffffea, .bits = 28 }, .{ .code = 0x3ffffffd, .bits = 30 }, .{ .code = 0xfffffeb, .bits = 28 },  .{ .code = 0xfffffec, .bits = 28 },
    .{ .code = 0xfffffed, .bits = 28 }, .{ .code = 0xfffffee, .bits = 28 },  .{ .code = 0xfffffef, .bits = 28 },  .{ .code = 0xffffff0, .bits = 28 },
    .{ .code = 0xffffff1, .bits = 28 }, .{ .code = 0xffffff2, .bits = 28 },  .{ .code = 0x3ffffffe, .bits = 30 }, .{ .code = 0xffffff3, .bits = 28 },
    .{ .code = 0xffffff4, .bits = 28 }, .{ .code = 0xffffff5, .bits = 28 },  .{ .code = 0xffffff6, .bits = 28 },  .{ .code = 0xffffff7, .bits = 28 },
    .{ .code = 0xffffff8, .bits = 28 }, .{ .code = 0xffffff9, .bits = 28 },  .{ .code = 0xffffffa, .bits = 28 },  .{ .code = 0xffffffb, .bits = 28 },
    .{ .code = 0x14, .bits = 6 },       .{ .code = 0x3f8, .bits = 10 },      .{ .code = 0x3f9, .bits = 10 },      .{ .code = 0xffa, .bits = 12 },
    .{ .code = 0x1ff9, .bits = 13 },    .{ .code = 0x15, .bits = 6 },        .{ .code = 0xf8, .bits = 8 },        .{ .code = 0x7fa, .bits = 11 },
    .{ .code = 0x3fa, .bits = 10 },     .{ .code = 0x3fb, .bits = 10 },      .{ .code = 0xf9, .bits = 8 },        .{ .code = 0x7fb, .bits = 11 },
    .{ .code = 0xfa, .bits = 8 },       .{ .code = 0x16, .bits = 6 },        .{ .code = 0x17, .bits = 6 },        .{ .code = 0x18, .bits = 6 },
    .{ .code = 0x0, .bits = 5 },        .{ .code = 0x1, .bits = 5 },         .{ .code = 0x2, .bits = 5 },         .{ .code = 0x19, .bits = 6 },
    .{ .code = 0x1a, .bits = 6 },       .{ .code = 0x1b, .bits = 6 },        .{ .code = 0x1c, .bits = 6 },        .{ .code = 0x1d, .bits = 6 },
    .{ .code = 0x1e, .bits = 6 },       .{ .code = 0x1f, .bits = 6 },        .{ .code = 0x5c, .bits = 7 },        .{ .code = 0xfb, .bits = 8 },
    .{ .code = 0x7ffc, .bits = 15 },    .{ .code = 0x20, .bits = 6 },        .{ .code = 0xffb, .bits = 12 },      .{ .code = 0x3fc, .bits = 10 },
    .{ .code = 0x1ffa, .bits = 13 },    .{ .code = 0x21, .bits = 6 },        .{ .code = 0x5d, .bits = 7 },        .{ .code = 0x5e, .bits = 7 },
    .{ .code = 0x5f, .bits = 7 },       .{ .code = 0x60, .bits = 7 },        .{ .code = 0x61, .bits = 7 },        .{ .code = 0x62, .bits = 7 },
    .{ .code = 0x63, .bits = 7 },       .{ .code = 0x64, .bits = 7 },        .{ .code = 0x65, .bits = 7 },        .{ .code = 0x66, .bits = 7 },
    .{ .code = 0x67, .bits = 7 },       .{ .code = 0x68, .bits = 7 },        .{ .code = 0x69, .bits = 7 },        .{ .code = 0x6a, .bits = 7 },
    .{ .code = 0x6b, .bits = 7 },       .{ .code = 0x6c, .bits = 7 },        .{ .code = 0x6d, .bits = 7 },        .{ .code = 0x6e, .bits = 7 },
    .{ .code = 0x6f, .bits = 7 },       .{ .code = 0x70, .bits = 7 },        .{ .code = 0x71, .bits = 7 },        .{ .code = 0x72, .bits = 7 },
    .{ .code = 0xfc, .bits = 8 },       .{ .code = 0x73, .bits = 7 },        .{ .code = 0xfd, .bits = 8 },        .{ .code = 0x1ffb, .bits = 13 },
    .{ .code = 0x7fff0, .bits = 19 },   .{ .code = 0x1ffc, .bits = 13 },     .{ .code = 0x3ffc, .bits = 14 },     .{ .code = 0x22, .bits = 6 },
    .{ .code = 0x7ffd, .bits = 15 },    .{ .code = 0x3, .bits = 5 },         .{ .code = 0x23, .bits = 6 },        .{ .code = 0x4, .bits = 5 },
    .{ .code = 0x24, .bits = 6 },       .{ .code = 0x5, .bits = 5 },         .{ .code = 0x25, .bits = 6 },        .{ .code = 0x26, .bits = 6 },
    .{ .code = 0x27, .bits = 6 },       .{ .code = 0x6, .bits = 5 },         .{ .code = 0x74, .bits = 7 },        .{ .code = 0x75, .bits = 7 },
    .{ .code = 0x28, .bits = 6 },       .{ .code = 0x29, .bits = 6 },        .{ .code = 0x2a, .bits = 6 },        .{ .code = 0x7, .bits = 5 },
    .{ .code = 0x2b, .bits = 6 },       .{ .code = 0x76, .bits = 7 },        .{ .code = 0x2c, .bits = 6 },        .{ .code = 0x8, .bits = 5 },
    .{ .code = 0x9, .bits = 5 },        .{ .code = 0x2d, .bits = 6 },        .{ .code = 0x77, .bits = 7 },        .{ .code = 0x78, .bits = 7 },
    .{ .code = 0x79, .bits = 7 },       .{ .code = 0x7a, .bits = 7 },        .{ .code = 0x7b, .bits = 7 },        .{ .code = 0x7ffe, .bits = 15 },
    .{ .code = 0x7fc, .bits = 11 },     .{ .code = 0x3ffd, .bits = 14 },     .{ .code = 0x1ffd, .bits = 13 },     .{ .code = 0xffffffc, .bits = 28 },
    .{ .code = 0xfffe6, .bits = 20 },   .{ .code = 0x3fffd2, .bits = 22 },   .{ .code = 0xfffe7, .bits = 20 },    .{ .code = 0xfffe8, .bits = 20 },
    .{ .code = 0x3fffd3, .bits = 22 },  .{ .code = 0x3fffd4, .bits = 22 },   .{ .code = 0x3fffd5, .bits = 22 },   .{ .code = 0x7fffd9, .bits = 23 },
    .{ .code = 0x3fffd6, .bits = 22 },  .{ .code = 0x7fffda, .bits = 23 },   .{ .code = 0x7fffdb, .bits = 23 },   .{ .code = 0x7fffdc, .bits = 23 },
    .{ .code = 0x7fffdd, .bits = 23 },  .{ .code = 0x7fffde, .bits = 23 },   .{ .code = 0xffffeb, .bits = 24 },   .{ .code = 0x7fffdf, .bits = 23 },
    .{ .code = 0xffffec, .bits = 24 },  .{ .code = 0xffffed, .bits = 24 },   .{ .code = 0x3fffd7, .bits = 22 },   .{ .code = 0x7fffe0, .bits = 23 },
    .{ .code = 0xffffee, .bits = 24 },  .{ .code = 0x7fffe1, .bits = 23 },   .{ .code = 0x7fffe2, .bits = 23 },   .{ .code = 0x7fffe3, .bits = 23 },
    .{ .code = 0x7fffe4, .bits = 23 },  .{ .code = 0x1fffdc, .bits = 21 },   .{ .code = 0x3fffd8, .bits = 22 },   .{ .code = 0x7fffe5, .bits = 23 },
    .{ .code = 0x3fffd9, .bits = 22 },  .{ .code = 0x7fffe6, .bits = 23 },   .{ .code = 0x7fffe7, .bits = 23 },   .{ .code = 0xffffef, .bits = 24 },
    .{ .code = 0x3fffda, .bits = 22 },  .{ .code = 0x1fffdd, .bits = 21 },   .{ .code = 0xfffe9, .bits = 20 },    .{ .code = 0x3fffdb, .bits = 22 },
    .{ .code = 0x3fffdc, .bits = 22 },  .{ .code = 0x7fffe8, .bits = 23 },   .{ .code = 0x7fffe9, .bits = 23 },   .{ .code = 0x1fffde, .bits = 21 },
    .{ .code = 0x7fffea, .bits = 23 },  .{ .code = 0x3fffdd, .bits = 22 },   .{ .code = 0x3fffde, .bits = 22 },   .{ .code = 0xfffff0, .bits = 24 },
    .{ .code = 0x1fffdf, .bits = 21 },  .{ .code = 0x3fffdf, .bits = 22 },   .{ .code = 0x7fffeb, .bits = 23 },   .{ .code = 0x7fffec, .bits = 23 },
    .{ .code = 0x1fffe0, .bits = 21 },  .{ .code = 0x1fffe1, .bits = 21 },   .{ .code = 0x3fffe0, .bits = 22 },   .{ .code = 0x1fffe2, .bits = 21 },
    .{ .code = 0x7fffed, .bits = 23 },  .{ .code = 0x3fffe1, .bits = 22 },   .{ .code = 0x7fffee, .bits = 23 },   .{ .code = 0x7fffef, .bits = 23 },
    .{ .code = 0xfffea, .bits = 20 },   .{ .code = 0x3fffe2, .bits = 22 },   .{ .code = 0x3fffe3, .bits = 22 },   .{ .code = 0x3fffe4, .bits = 22 },
    .{ .code = 0x7ffff0, .bits = 23 },  .{ .code = 0x3fffe5, .bits = 22 },   .{ .code = 0x3fffe6, .bits = 22 },   .{ .code = 0x7ffff1, .bits = 23 },
    .{ .code = 0x3ffffe0, .bits = 26 }, .{ .code = 0x3ffffe1, .bits = 26 },  .{ .code = 0xfffeb, .bits = 20 },    .{ .code = 0x7fff1, .bits = 19 },
    .{ .code = 0x3fffe7, .bits = 22 },  .{ .code = 0x7ffff2, .bits = 23 },   .{ .code = 0x3fffe8, .bits = 22 },   .{ .code = 0x1ffffec, .bits = 25 },
    .{ .code = 0x3ffffe2, .bits = 26 }, .{ .code = 0x3ffffe3, .bits = 26 },  .{ .code = 0x3ffffe4, .bits = 26 },  .{ .code = 0x7ffffde, .bits = 27 },
    .{ .code = 0x7ffffdf, .bits = 27 }, .{ .code = 0x3ffffe5, .bits = 26 },  .{ .code = 0xfffff1, .bits = 24 },   .{ .code = 0x1ffffed, .bits = 25 },
    .{ .code = 0x7fff2, .bits = 19 },   .{ .code = 0x1fffe3, .bits = 21 },   .{ .code = 0x3ffffe6, .bits = 26 },  .{ .code = 0x7ffffe0, .bits = 27 },
    .{ .code = 0x7ffffe1, .bits = 27 }, .{ .code = 0x3ffffe7, .bits = 26 },  .{ .code = 0x7ffffe2, .bits = 27 },  .{ .code = 0xfffff2, .bits = 24 },
    .{ .code = 0x1fffe4, .bits = 21 },  .{ .code = 0x1fffe5, .bits = 21 },   .{ .code = 0x3ffffe8, .bits = 26 },  .{ .code = 0x3ffffe9, .bits = 26 },
    .{ .code = 0xffffffd, .bits = 28 }, .{ .code = 0x7ffffe3, .bits = 27 },  .{ .code = 0x7ffffe4, .bits = 27 },  .{ .code = 0x7ffffe5, .bits = 27 },
    .{ .code = 0xfffec, .bits = 20 },   .{ .code = 0xfffff3, .bits = 24 },   .{ .code = 0xfffed, .bits = 20 },    .{ .code = 0x1fffe6, .bits = 21 },
    .{ .code = 0x3fffe9, .bits = 22 },  .{ .code = 0x1fffe7, .bits = 21 },   .{ .code = 0x1fffe8, .bits = 21 },   .{ .code = 0x7ffff3, .bits = 23 },
    .{ .code = 0x3fffea, .bits = 22 },  .{ .code = 0x3fffeb, .bits = 22 },   .{ .code = 0x1ffffee, .bits = 25 },  .{ .code = 0x1ffffef, .bits = 25 },
    .{ .code = 0xfffff4, .bits = 24 },  .{ .code = 0xfffff5, .bits = 24 },   .{ .code = 0x3ffffea, .bits = 26 },  .{ .code = 0x7ffff4, .bits = 23 },
    .{ .code = 0x3ffffeb, .bits = 26 }, .{ .code = 0x7ffffe6, .bits = 27 },  .{ .code = 0x3ffffec, .bits = 26 },  .{ .code = 0x3ffffed, .bits = 26 },
    .{ .code = 0x7ffffe7, .bits = 27 }, .{ .code = 0x7ffffe8, .bits = 27 },  .{ .code = 0x7ffffe9, .bits = 27 },  .{ .code = 0x7ffffea, .bits = 27 },
    .{ .code = 0x7ffffeb, .bits = 27 }, .{ .code = 0xffffffe, .bits = 28 },  .{ .code = 0x7ffffec, .bits = 27 },  .{ .code = 0x7ffffed, .bits = 27 },
    .{ .code = 0x7ffffee, .bits = 27 }, .{ .code = 0x7ffffef, .bits = 27 },  .{ .code = 0x7fffff0, .bits = 27 },  .{ .code = 0x3ffffee, .bits = 26 },
};

const TrieNode = struct {
    sym: i16 = -1,
    left: i16 = -1,
    right: i16 = -1,
};

const BUILT_TRIE = blk: {
    @setEvalBranchQuota(100_000);

    var nodes: [600]TrieNode = @splat(.{});
    var count: usize = 1;
    var kraft_sum: u64 = 1; // EOS (30 bits)

    for (HUFFMAN_CODES, 0..) |entry, sym| {
        kraft_sum += @as(u64, 1) << (30 - entry.bits);
        var cur: usize = 0;
        var shift: i32 = @as(i32, entry.bits) - 1;

        while (shift >= 0) : (shift -= 1) {
            if (nodes[cur].sym != -1) @compileError("Huffman prefix collision");

            const bit = (entry.code >> @as(u5, @intCast(shift))) & 1;

            if (bit == 0) {
                if (nodes[cur].left == -1) {
                    nodes[cur].left = @intCast(count);
                    count += 1;
                }

                cur = @intCast(nodes[cur].left);
            } else {
                if (nodes[cur].right == -1) {
                    nodes[cur].right = @intCast(count);
                    count += 1;
                }

                cur = @intCast(nodes[cur].right);
            }
        }

        if (nodes[cur].sym != -1 or nodes[cur].left != -1 or nodes[cur].right != -1) {
            @compileError("Huffman leaf collision");
        }

        nodes[cur].sym = @intCast(sym);
    }

    // Insert EOS (30 '1' bits) as sym = -2 so EOS presence is cleanly detected.
    var eos_cur: usize = 0;

    for (0..30) |_| {
        if (nodes[eos_cur].right == -1) {
            nodes[eos_cur].right = @intCast(count);
            count += 1;
        }

        eos_cur = @intCast(nodes[eos_cur].right);
    }

    if (nodes[eos_cur].sym != -1) @compileError("Huffman EOS collision");

    nodes[eos_cur].sym = -2;

    if (kraft_sum != (@as(u64, 1) << 30)) @compileError("Huffman Kraft sum mismatch");

    var exact: [count]TrieNode = undefined;

    @memcpy(&exact, nodes[0..count]);

    break :blk exact;
};

pub fn decodeHuffman(alloc: std.mem.Allocator, encoded: []const u8) ![]const u8 {
    var out = std.ArrayList(u8).empty;

    try out.ensureTotalCapacity(alloc, encoded.len * 2);

    var node_idx: usize = 0;
    var bits_since_emit: usize = 0;
    var only_ones = true;

    for (encoded) |byte| {
        var b: u4 = 8;

        while (b > 0) {
            b -= 1;

            const bit = (byte >> @as(u3, @intCast(b))) & 1;
            const next = if (bit == 0) BUILT_TRIE[node_idx].left else BUILT_TRIE[node_idx].right;

            if (next < 0) return error.InvalidHuffman;

            node_idx = @intCast(next);
            bits_since_emit += 1;

            if (bit == 0) only_ones = false;

            const sym = BUILT_TRIE[node_idx].sym;

            if (sym == -2) return error.InvalidHuffman;

            if (sym >= 0) {
                try out.append(alloc, @intCast(sym));

                node_idx = 0;
                bits_since_emit = 0;
                only_ones = true;
            }
        }
    }

    if (bits_since_emit > 7 or (bits_since_emit > 0 and !only_ones)) {
        return error.InvalidHuffman;
    }

    return out.items;
}

pub const DynamicTable = struct {
    pub const Entry = struct {
        name: []u8,
        value: []u8,
    };
    entries: std.ArrayList(Entry) = .empty,
    size: usize = 0,
    max_size: usize = 4096,
    max_allowed_size: usize = 4096,
    pub fn deinit(self: *DynamicTable, gpa: std.mem.Allocator) void {
        for (self.entries.items) |e| {
            gpa.free(e.name);
            gpa.free(e.value);
        }

        self.entries.deinit(gpa);

        self.* = .{};
    }
    fn evictToFit(self: *DynamicTable, gpa: std.mem.Allocator, target_max: usize) void {
        while (self.size > target_max and self.entries.items.len > 0) {
            const oldest = self.entries.pop().?;
            const entry_size = 32 + oldest.name.len + oldest.value.len;

            self.size -= entry_size;

            gpa.free(oldest.name);
            gpa.free(oldest.value);
        }
    }

    pub fn setMaxSize(self: *DynamicTable, gpa: std.mem.Allocator, new_max: usize) !void {
        if (new_max > self.max_allowed_size) return error.HpackTableSizeExceeded;

        self.max_size = new_max;

        self.evictToFit(gpa, new_max);
    }

    pub fn insert(self: *DynamicTable, gpa: std.mem.Allocator, name: []const u8, value: []const u8) !void {
        const entry_size = 32 + name.len + value.len;

        if (entry_size > self.max_size) {
            self.evictToFit(gpa, 0);

            return;
        }

        self.evictToFit(gpa, self.max_size - entry_size);

        const name_dup = try gpa.dupe(u8, name);

        errdefer gpa.free(name_dup);

        const val_dup = try gpa.dupe(u8, value);

        errdefer gpa.free(val_dup);

        try self.entries.insert(gpa, 0, .{ .name = name_dup, .value = val_dup });

        self.size += entry_size;
    }
    pub fn get(self: *const DynamicTable, one_based_idx: usize) !HeaderField {
        if (one_based_idx == 0) return error.InvalidHpackIndex;

        if (one_based_idx <= STATIC_TABLE.len) {
            return STATIC_TABLE[one_based_idx - 1];
        }

        const dyn_idx = one_based_idx - STATIC_TABLE.len - 1;

        if (dyn_idx >= self.entries.items.len) return error.InvalidHpackIndex;

        const e = self.entries.items[dyn_idx];

        return .{ .name = e.name, .value = e.value };
    }
};

fn decodeHpackInt(buf: []const u8, pos: *usize, prefix_bits: u3) !usize {
    if (pos.* >= buf.len) return error.TruncatedHpack;

    const max_prefix: usize = (@as(usize, 1) << prefix_bits) - 1;
    var val: usize = @as(usize, buf[pos.*]) & max_prefix;

    pos.* += 1;

    if (val < max_prefix) return val;

    var m: usize = 0;

    while (true) {
        if (pos.* >= buf.len) return error.TruncatedHpack;

        const b = buf[pos.*];
        pos.* += 1;

        if (m >= 28) return error.HpackIntegerOverflow;

        val += @as(usize, b & 0x7F) << @as(u5, @intCast(m));

        m += 7;

        if ((b & 0x80) == 0) return val;
    }
}

fn decodeHpackString(scratch: std.mem.Allocator, buf: []const u8, pos: *usize) ![]const u8 {
    if (pos.* >= buf.len) return error.TruncatedHpack;

    const huffman = (buf[pos.*] & 0x80) != 0;
    const len = try decodeHpackInt(buf, pos, 7);

    if (pos.* + len > buf.len) return error.TruncatedHpack;

    const raw = buf[pos.* .. pos.* + len];
    pos.* += len;

    if (!huffman) return raw;

    return decodeHuffman(scratch, raw);
}

pub fn decodeHeaderBlock(
    gpa: std.mem.Allocator,
    scratch: std.mem.Allocator,
    dyn: *DynamicTable,
    block: []const u8,
    out: *std.ArrayList(HeaderField),
) !void {
    var pos: usize = 0;
    var allow_size_update = true;

    while (pos < block.len) {
        const b = block[pos];

        if ((b & 0x80) != 0) {
            allow_size_update = false;

            const idx = try decodeHpackInt(block, &pos, 7);
            const field = try dyn.get(idx);

            try out.append(scratch, .{
                .name = try scratch.dupe(u8, field.name),
                .value = try scratch.dupe(u8, field.value),
            });

            continue;
        }

        if ((b & 0xC0) == 0x40) {
            allow_size_update = false;

            const name_idx = try decodeHpackInt(block, &pos, 6);

            const name = if (name_idx == 0)
                try decodeHpackString(scratch, block, &pos)
            else
                try scratch.dupe(u8, (try dyn.get(name_idx)).name);

            const val = try decodeHpackString(scratch, block, &pos);

            try dyn.insert(gpa, name, val);
            try out.append(scratch, .{ .name = name, .value = val });

            continue;
        }

        if ((b & 0xE0) == 0x20) {
            if (!allow_size_update) return error.InvalidHpackSizeUpdate;

            const new_size = try decodeHpackInt(block, &pos, 5);

            try dyn.setMaxSize(gpa, new_size);

            continue;
        }

        allow_size_update = false;

        const prefix_bits: u3 = 4;
        const name_idx = try decodeHpackInt(block, &pos, prefix_bits);

        const name = if (name_idx == 0)
            try decodeHpackString(scratch, block, &pos)
        else
            try scratch.dupe(u8, (try dyn.get(name_idx)).name);

        const val = try decodeHpackString(scratch, block, &pos);

        try out.append(scratch, .{ .name = name, .value = val });
    }
}

fn writeHpackInt(out: []u8, pos: *usize, prefix_bits: u3, mask: u8, value: usize) !void {
    const max_prefix: usize = (@as(usize, 1) << prefix_bits) - 1;

    if (value < max_prefix) {
        if (pos.* >= out.len) return error.HeaderOverflow;

        out[pos.*] = mask | @as(u8, @intCast(value));
        pos.* += 1;

        return;
    }

    if (pos.* >= out.len) return error.HeaderOverflow;

    out[pos.*] = mask | @as(u8, @intCast(max_prefix));
    pos.* += 1;
    var rem = value - max_prefix;

    while (rem >= 128) {
        if (pos.* >= out.len) return error.HeaderOverflow;

        out[pos.*] = @intCast((rem & 0x7F) | 0x80);
        pos.* += 1;
        rem >>= 7;
    }

    if (pos.* >= out.len) return error.HeaderOverflow;

    out[pos.*] = @intCast(rem);
    pos.* += 1;
}

fn writeHpackString(out: []u8, pos: *usize, s: []const u8) !void {
    try writeHpackInt(out, pos, 7, 0x00, s.len);
    if (pos.* + s.len > out.len) return error.HeaderOverflow;

    @memcpy(out[pos.*..][0..s.len], s);

    pos.* += s.len;
}

pub fn writeLiteralHeader(out: []u8, pos: *usize, static_name_idx: ?usize, name: []const u8, value: []const u8) !void {
    if (static_name_idx) |idx| {
        try writeHpackInt(out, pos, 4, 0x00, idx);
    } else {
        if (pos.* >= out.len) return error.HeaderOverflow;

        out[pos.*] = 0x00;
        pos.* += 1;

        try writeHpackString(out, pos, name);
    }

    try writeHpackString(out, pos, value);
}

pub fn encodeResponseHeaders(
    out: []u8,
    status_code: u16,
    content_type: []const u8,
    extra: []const HeaderField,
) ![]const u8 {
    var pos: usize = 0;

    switch (status_code) {
        200 => {
            if (pos >= out.len) return error.HeaderOverflow;

            out[pos] = 0x88;
            pos += 1;
        },
        204 => {
            if (pos >= out.len) return error.HeaderOverflow;

            out[pos] = 0x89;
            pos += 1;
        },
        400 => {
            if (pos >= out.len) return error.HeaderOverflow;

            out[pos] = 0x8C;
            pos += 1;
        },
        404 => {
            if (pos >= out.len) return error.HeaderOverflow;

            out[pos] = 0x8D;
            pos += 1;
        },
        500 => {
            if (pos >= out.len) return error.HeaderOverflow;

            out[pos] = 0x8E;
            pos += 1;
        },
        else => {
            var num_buf: [8]u8 = undefined;
            const num = std.fmt.bufPrint(&num_buf, "{d}", .{status_code}) catch return error.HeaderOverflow;

            try writeLiteralHeader(out, &pos, 8, ":status", num);
        },
    }

    if (content_type.len > 0) {
        try writeLiteralHeader(out, &pos, 31, "content-type", content_type);
    }

    for (extra) |h| {
        try writeLiteralHeader(out, &pos, null, h.name, h.value);
    }

    return out[0..pos];
}

pub fn encodeGrpcTrailers(out: []u8, grpc_status: u8, grpc_message: []const u8) ![]const u8 {
    var pos: usize = 0;
    var num_buf: [4]u8 = undefined;
    const status_str = std.fmt.bufPrint(&num_buf, "{d}", .{grpc_status}) catch return error.HeaderOverflow;

    try writeLiteralHeader(out, &pos, null, "grpc-status", status_str);

    if (grpc_message.len > 0) {
        try writeLiteralHeader(out, &pos, null, "grpc-message", grpc_message);
    }

    return out[0..pos];
}
