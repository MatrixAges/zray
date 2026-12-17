const std = @import("std");
const simd = @import("simd.zig");
const Vec16 = simd.Vec16;

pub const StringError = error{
    InvalidEscape,
    InvalidUnicodeEscape,
    UnescapedControlChar,
    UnexpectedEndOfInput,
};

pub const escape_map: [256]u8 = blk: {
    var m: [256]u8 = @splat(0);
    m['"'] = '"';
    m['\\'] = '\\';
    m['/'] = '/';
    m['b'] = 0x08;
    m['f'] = 0x0c;
    m['n'] = '\n';
    m['r'] = '\r';
    m['t'] = '\t';

    break :blk m;
};

const hex_val: [256]u8 = blk: {
    var t: [256]u8 = @splat(0xff);
    var c: u8 = '0';

    while (c <= '9') : (c += 1) t[c] = c - '0';

    c = 'a';

    while (c <= 'f') : (c += 1) t[c] = c - 'a' + 10;

    c = 'A';

    while (c <= 'F') : (c += 1) t[c] = c - 'A' + 10;

    break :blk t;
};

inline fn parseHex4(p: [*]const u8) ?u32 {
    const d0 = hex_val[p[0]];
    const d1 = hex_val[p[1]];
    const d2 = hex_val[p[2]];
    const d3 = hex_val[p[3]];

    if ((d0 | d1 | d2 | d3) >= 16) return null;

    return (@as(u32, d0) << 12) | (@as(u32, d1) << 8) | (@as(u32, d2) << 4) | @as(u32, d3);
}

inline fn encodeUtf8(cp: u32, dst: [*]u8) usize {
    if (cp <= 0x7F) {
        dst[0] = @intCast(cp);

        return 1;
    } else if (cp <= 0x7FF) {
        dst[0] = @intCast(0xC0 | (cp >> 6));
        dst[1] = @intCast(0x80 | (cp & 0x3F));

        return 2;
    } else if (cp <= 0xFFFF) {
        dst[0] = @intCast(0xE0 | (cp >> 12));
        dst[1] = @intCast(0x80 | ((cp >> 6) & 0x3F));
        dst[2] = @intCast(0x80 | (cp & 0x3F));

        return 3;
    } else {
        dst[0] = @intCast(0xF0 | (cp >> 18));
        dst[1] = @intCast(0x80 | ((cp >> 12) & 0x3F));
        dst[2] = @intCast(0x80 | ((cp >> 6) & 0x3F));
        dst[3] = @intCast(0x80 | (cp & 0x3F));

        return 4;
    }
}

pub const BackslashAndQuote = struct {
    bs_bits: u32,
    quote_bits: u32,
    pub inline fn hasQuoteFirst(self: BackslashAndQuote) bool {
        return ((self.bs_bits -% 1) & self.quote_bits) != 0;
    }
    pub inline fn hasBackslash(self: BackslashAndQuote) bool {
        return self.bs_bits != 0;
    }

    pub inline fn quoteIndex(self: BackslashAndQuote) usize {
        return @ctz(self.quote_bits);
    }

    pub inline fn backslashIndex(self: BackslashAndQuote) usize {
        return @ctz(self.bs_bits);
    }
    pub inline fn find32(src: [*]const u8) BackslashAndQuote {
        const v0: Vec16 = src[0..16].*;
        const v1: Vec16 = src[16..32].*;
        const bs: Vec16 = @splat('\\');
        const qt: Vec16 = @splat('"');
        const ff: Vec16 = @splat(0xff);
        const zz: Vec16 = @splat(0);

        const combined = simd.movemaskBulk(
            @select(u8, v0 == bs, ff, zz),
            @select(u8, v1 == bs, ff, zz),
            @select(u8, v0 == qt, ff, zz),
            @select(u8, v1 == qt, ff, zz),
        );

        return .{
            .bs_bits = @truncate(combined),
            .quote_bits = @truncate(combined >> 32),
        };
    }
    pub inline fn copyAndFind32(src: [*]const u8, dst: [*]u8) BackslashAndQuote {
        const v0: Vec16 = src[0..16].*;
        const v1: Vec16 = src[16..32].*;
        dst[0..16].* = v0;
        dst[16..32].* = v1;
        const bs: Vec16 = @splat('\\');
        const qt: Vec16 = @splat('"');
        const ff: Vec16 = @splat(0xff);
        const zz: Vec16 = @splat(0);

        const combined = simd.movemaskBulk(
            @select(u8, v0 == bs, ff, zz),
            @select(u8, v1 == bs, ff, zz),
            @select(u8, v0 == qt, ff, zz),
            @select(u8, v1 == qt, ff, zz),
        );

        return .{
            .bs_bits = @truncate(combined),
            .quote_bits = @truncate(combined >> 32),
        };
    }
};

/// Fast zero-copy scan of a string starting after the opening quote in a padded buffer
/// (or when caller guarantees `>= 32` bytes readable ahead).
pub inline fn findQuoteOrBackslashPadded(start_after_quote: [*]const u8) struct {
    len: usize,
    has_backslash: bool,
} {
    var src = start_after_quote;

    while (true) {
        const bq = BackslashAndQuote.find32(src);

        if (bq.hasQuoteFirst()) {
            return .{
                .len = (@intFromPtr(src) - @intFromPtr(start_after_quote)) + bq.quoteIndex(),
                .has_backslash = false,
            };
        }

        if (bq.hasBackslash()) {
            return .{
                .len = (@intFromPtr(src) - @intFromPtr(start_after_quote)) + bq.backslashIndex(),
                .has_backslash = true,
            };
        }

        src += 32;
    }
}

/// Zero-copy scan of a string in an unpadded buffer starting after opening quote,
/// up to `end_quote_limit` (which is at most `input.len`). Assumes stage 1 already validated quotes.
pub inline fn hasBackslashBounded(src_in: [*]const u8, len_in: usize) bool {
    var src = src_in;
    var rem = len_in;

    while (rem >= 32) {
        if (BackslashAndQuote.find32(src).hasBackslash()) return true;

        src += 32;
        rem -= 32;
    }

    if (rem >= 16) {
        const v0: Vec16 = src[0..16].*;

        if (@reduce(.Or, @select(u8, v0 == @as(Vec16, @splat('\\')), @as(Vec16, @splat(1)), @as(Vec16, @splat(0)))) != 0) {
            return true;
        }

        src += 16;
        rem -= 16;
    }

    var i: usize = 0;

    while (i < rem) : (i += 1) {
        if (src[i] == '\\') return true;
    }

    return false;
}

/// Unescape a valid UTF-8 JSON string from `src` (starting after opening `"`) into `dst`.
/// Requires `>= 32` bytes padding after input end (satisfied by padded buffer or scratch copy).
/// Returns pointer past last written byte in `dst`, or error on invalid escape / unicode surrogate.
pub inline fn parseStringPadded(src_in: [*]const u8, dst_in: [*]u8) StringError![*]u8 {
    var src = src_in;
    var dst = dst_in;

    while (true) {
        const bq = BackslashAndQuote.copyAndFind32(src, dst);

        if (bq.hasQuoteFirst()) {
            return dst + bq.quoteIndex();
        }

        if (bq.hasBackslash()) {
            const bs_dist = bq.backslashIndex();
            const esc = src[bs_dist + 1];

            if (esc == 'u') {
                src += bs_dist;
                dst += bs_dist;

                while (true) {
                    const cp1 = parseHex4(src + 2) orelse return error.InvalidUnicodeEscape;
                    src += 6;

                    var cp = cp1;

                    if (cp1 >= 0xD800 and cp1 < 0xDC00) {
                        if (src[0] != '\\' or src[1] != 'u') return error.InvalidUnicodeEscape;

                        const cp2 = parseHex4(src + 2) orelse return error.InvalidUnicodeEscape;
                        const low_bit = cp2 -% 0xDC00;

                        if ((low_bit >> 10) != 0) return error.InvalidUnicodeEscape;

                        cp = (((cp1 - 0xD800) << 10) | low_bit) + 0x10000;
                        src += 6;
                    } else if (cp1 >= 0xDC00 and cp1 <= 0xDFFF) {
                        return error.InvalidUnicodeEscape;
                    }

                    dst += encodeUtf8(cp, dst);

                    if (src[0] != '\\' or src[1] != 'u') break;
                }
            } else {
                const mapped = escape_map[esc];

                if (mapped == 0) return error.InvalidEscape;

                dst[bs_dist] = mapped;
                src += bs_dist + 2;
                dst += bs_dist + 1;

                while (src[0] == '\\' and src[1] != 'u') {
                    const m2 = escape_map[src[1]];

                    if (m2 == 0) return error.InvalidEscape;

                    dst[0] = m2;
                    dst += 1;
                    src += 2;
                }
            }
        } else {
            src += 32;
            dst += 32;
        }
    }
}

/// Bounds-safe version of `parseStringPadded` for unpadded buffers.
/// `buf_end` is one past the last readable byte (`input.ptr + input.len`).
/// Caller must ensure `dst` has at least `(buf_end - src_in) + 64` writable bytes
/// (or pass a string whose raw length `<= dst_capacity - 64`).
pub fn parseStringSafe(src_in: [*]const u8, dst_in: [*]u8, buf_end: [*]const u8) StringError![*]u8 {
    var src = src_in;
    var dst = dst_in;

    while (@intFromPtr(src) + 64 <= @intFromPtr(buf_end)) {
        const bq = BackslashAndQuote.copyAndFind32(src, dst);

        if (bq.hasQuoteFirst()) {
            return dst + bq.quoteIndex();
        }

        if (bq.hasBackslash()) {
            const bs_dist = bq.backslashIndex();

            if (@intFromPtr(src) + bs_dist + 1 >= @intFromPtr(buf_end)) return error.UnexpectedEndOfInput;

            const esc = src[bs_dist + 1];

            if (esc == 'u') {
                src += bs_dist;
                dst += bs_dist;

                if (@intFromPtr(src) + 12 > @intFromPtr(buf_end)) break;

                const cp1 = parseHex4(src + 2) orelse return error.InvalidUnicodeEscape;

                src += 6;

                var cp = cp1;

                if (cp1 >= 0xD800 and cp1 < 0xDC00) {
                    if (src[0] != '\\' or src[1] != 'u') return error.InvalidUnicodeEscape;

                    const cp2 = parseHex4(src + 2) orelse return error.InvalidUnicodeEscape;
                    const low_bit = cp2 -% 0xDC00;

                    if ((low_bit >> 10) != 0) return error.InvalidUnicodeEscape;

                    cp = (((cp1 - 0xD800) << 10) | low_bit) + 0x10000;
                    src += 6;
                } else if (cp1 >= 0xDC00 and cp1 <= 0xDFFF) {
                    return error.InvalidUnicodeEscape;
                }

                dst += encodeUtf8(cp, dst);
            } else {
                const mapped = escape_map[esc];

                if (mapped == 0) return error.InvalidEscape;

                dst[bs_dist] = mapped;
                src += bs_dist + 2;
                dst += bs_dist + 1;
            }
        } else {
            src += 32;
            dst += 32;
        }
    }

    // Tail within 64 bytes of buf_end: copy into space-padded stack buffer and use parseStringPadded
    const rem = @intFromPtr(buf_end) - @intFromPtr(src);
    var scratch: [128]u8 = @splat(' ');

    @memcpy(scratch[0..rem], src[0..rem]);

    // Scalar bounds-safe finish so an unclosed/truncated `\u` inside the tail returns exact error
    return parseStringScalarBounded(&scratch, rem, dst);
}

fn parseStringScalarBounded(src_buf: [*]const u8, len: usize, dst_in: [*]u8) StringError![*]u8 {
    var i: usize = 0;
    var dst = dst_in;

    while (i < len) {
        const c = src_buf[i];

        if (c == '"') return dst;

        if (c == '\\') {
            if (i + 1 >= len) return error.UnexpectedEndOfInput;

            const esc = src_buf[i + 1];

            if (esc == 'u') {
                if (i + 6 > len) return error.InvalidUnicodeEscape;

                const cp1 = parseHex4(src_buf + i + 2) orelse return error.InvalidUnicodeEscape;

                i += 6;

                var cp = cp1;

                if (cp1 >= 0xD800 and cp1 < 0xDC00) {
                    if (i + 6 > len or src_buf[i] != '\\' or src_buf[i + 1] != 'u') {
                        return error.InvalidUnicodeEscape;
                    }

                    const cp2 = parseHex4(src_buf + i + 2) orelse return error.InvalidUnicodeEscape;
                    const low_bit = cp2 -% 0xDC00;

                    if ((low_bit >> 10) != 0) return error.InvalidUnicodeEscape;

                    cp = (((cp1 - 0xD800) << 10) | low_bit) + 0x10000;
                    i += 6;
                } else if (cp1 >= 0xDC00 and cp1 <= 0xDFFF) {
                    return error.InvalidUnicodeEscape;
                }

                dst += encodeUtf8(cp, dst);
            } else {
                const mapped = escape_map[esc];

                if (mapped == 0) return error.InvalidEscape;

                dst[0] = mapped;
                dst += 1;
                i += 2;
            }
        } else {
            dst[0] = c;
            dst += 1;
            i += 1;
        }
    }

    return error.UnexpectedEndOfInput;
}

pub const DecodedSlice = struct {
    slice: []const u8,
    allocated: bool,
};

/// Scans `input[start_after_quote..]` using 16-byte SIMD vectors without reading past `input.len`.
/// If there are no backslashes before the closing `"`, returns a zero-copy slice into `input` (`allocated = false`).
/// If backslashes exist, allocates an exact buffer (or shrinks) and returns the unescaped slice (`allocated = true`).
/// Assumes Stage 1 already validated UTF-8 and unescaped control characters.
pub fn scanOrDecodeUnpadded(
    allocator: std.mem.Allocator,
    input: []const u8,
    start_after_quote: usize,
    upper_bound: usize,
) (StringError || error{OutOfMemory})!DecodedSlice {
    const limit = @min(upper_bound, input.len);
    var pos = start_after_quote;

    while (pos + 32 <= limit) {
        const bq = BackslashAndQuote.find32(input.ptr + pos);

        if (bq.hasQuoteFirst()) {
            const end_pos = pos + bq.quoteIndex();

            return .{ .slice = input[start_after_quote..end_pos], .allocated = false };
        }

        if (bq.hasBackslash()) {
            return decodeEscapedAlloc(allocator, input, start_after_quote, limit);
        }

        pos += 32;
    }

    while (pos < limit) : (pos += 1) {
        const c = input[pos];

        if (c == '"') {
            return .{ .slice = input[start_after_quote..pos], .allocated = false };
        }

        if (c == '\\') {
            return decodeEscapedAlloc(allocator, input, start_after_quote, limit);
        }
    }

    return error.UnexpectedEndOfInput;
}

fn decodeEscapedAlloc(
    allocator: std.mem.Allocator,
    input: []const u8,
    start_after_quote: usize,
    limit: usize,
) (StringError || error{OutOfMemory})!DecodedSlice {
    const max_len = limit - start_after_quote;
    // Allocate max_len + 32 so SIMD copyAndFind32 never writes out of bounds
    var buf = try allocator.alloc(u8, max_len + 32);

    errdefer allocator.free(buf);

    const end_ptr = try parseStringSafe(input.ptr + start_after_quote, buf.ptr, input.ptr + limit);
    const out_len = @intFromPtr(end_ptr) - @intFromPtr(buf.ptr);

    if (allocator.resize(buf, out_len)) {
        return .{ .slice = buf[0..out_len], .allocated = true };
    }

    const exact = try allocator.alloc(u8, out_len);

    @memcpy(exact, buf[0..out_len]);
    allocator.free(buf);

    return .{ .slice = exact, .allocated = true };
}

/// Decodes `input[start_after_quote..]` using a reusable `scratch` buffer (for OnDemand/Typed).
/// When unescaped, returns a zero-copy slice directly into `input`.
/// When escaped, writes into `scratch` (growing if needed) and returns a slice into `scratch`.
pub fn scanOrDecodeWithScratch(
    allocator: std.mem.Allocator,
    scratch: *std.ArrayList(u8),
    input: []const u8,
    start_after_quote: usize,
    padded: bool,
) (StringError || error{OutOfMemory})!struct {
    slice: []const u8,
    from_scratch: bool,
} {
    if (padded) {
        const res = findQuoteOrBackslashPadded(input.ptr + start_after_quote);

        if (!res.has_backslash) {
            return .{ .slice = input[start_after_quote .. start_after_quote + res.len], .from_scratch = false };
        }

        // Find upper bound: scan until we have enough capacity or allocate
        scratch.clearRetainingCapacity();

        // Worst case unescaped length <= raw length <= input.len - start_after_quote
        const rem = input.len - start_after_quote;

        try scratch.ensureTotalCapacity(allocator, rem + 64);

        const end_ptr = try parseStringPadded(input.ptr + start_after_quote, scratch.items.ptr);
        const out_len = @intFromPtr(end_ptr) - @intFromPtr(scratch.items.ptr);

        scratch.items.len = out_len;

        return .{ .slice = scratch.items, .from_scratch = true };
    } else {
        var pos = start_after_quote;

        while (pos + 32 <= input.len) {
            const bq = BackslashAndQuote.find32(input.ptr + pos);

            if (bq.hasQuoteFirst()) {
                return .{ .slice = input[start_after_quote .. pos + bq.quoteIndex()], .from_scratch = false };
            }

            if (bq.hasBackslash()) break;

            pos += 32;
        }

        while (pos < input.len) : (pos += 1) {
            if (input[pos] == '"') {
                return .{ .slice = input[start_after_quote..pos], .from_scratch = false };
            }

            if (input[pos] == '\\') break;
        }

        if (pos >= input.len) return error.UnexpectedEndOfInput;

        scratch.clearRetainingCapacity();

        const rem = input.len - start_after_quote;

        try scratch.ensureTotalCapacity(allocator, rem + 64);

        const end_ptr = try parseStringSafe(input.ptr + start_after_quote, scratch.items.ptr, input.ptr + input.len);
        const out_len = @intFromPtr(end_ptr) - @intFromPtr(scratch.items.ptr);

        scratch.items.len = out_len;

        return .{ .slice = scratch.items, .from_scratch = true };
    }
}
