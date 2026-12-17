const std = @import("std");
const builtin = @import("builtin");
const simd = @import("simd.zig");
const utf8 = @import("utf8.zig");

pub const Stage1Error = error{
    Empty,
    InvalidUtf8,
    UnescapedChars,
    UnclosedString,
};

pub const Options = struct {
    force_scalar: bool = false,
    use_hw_clmul: bool = false,
};

pub const Result = struct {
    count: usize,
};

const ODD_BITS: u64 = 0xAAAAAAAAAAAAAAAA;

const StringScanner = struct {
    next_is_escaped: u64 = 0,
    prev_outside_string: u64 = ~@as(u64, 0),
    inline fn findEscaped(self: *StringScanner, backslash: u64) u64 {
        if (backslash == 0) {
            const escaped = self.next_is_escaped;
            self.next_is_escaped = 0;

            return escaped;
        } else {
            @branchHint(.unlikely);

            const potential_escape = backslash & ~self.next_is_escaped;
            const maybe_escaped = potential_escape << 1;
            const maybe_escaped_and_odd = maybe_escaped | ODD_BITS;
            const even_series_and_odd = maybe_escaped_and_odd -% potential_escape;
            const escape_and_terminal = even_series_and_odd ^ ODD_BITS;
            const escaped = escape_and_terminal ^ (backslash | self.next_is_escaped);
            const escape = escape_and_terminal & backslash;
            self.next_is_escaped = escape >> 63;

            return escaped;
        }
    }

    inline fn next(self: *StringScanner, backslash: u64, raw_quotes: u64, comptime use_hw_clmul: bool) struct {
        quote: u64,
        outside_string: u64,
        not_string_tail: u64,
    } {
        const escaped = self.findEscaped(backslash);
        const quote = raw_quotes & ~escaped;
        const outside_string = simd.prefixXor(quote, use_hw_clmul) ^ self.prev_outside_string;

        self.prev_outside_string = @bitCast(@as(i64, @bitCast(outside_string)) >> 63);

        return .{
            .quote = quote,
            .outside_string = outside_string,
            .not_string_tail = outside_string ^ quote,
        };
    }

    inline fn isUnclosedString(self: *const StringScanner) bool {
        return (~self.prev_outside_string) != 0;
    }
};

const prefer_rbit = builtin.zig_backend == .stage2_llvm and builtin.cpu.arch == .aarch64;

inline fn writeBitIndex(dst: [*]u32, idx: u32, bits: *u64, comptime i: usize) void {
    if (comptime prefer_rbit) {
        const lz: u32 = @clz(bits.*);
        dst[i] = idx +% lz;
        bits.* ^= (@as(u64, 0x8000000000000000) >> @as(u6, @truncate(lz)));
    } else {
        const tz: u32 = @ctz(bits.*);

        dst[i] = idx +% tz;
        bits.* &= bits.* -% 1;
    }
}

/// Writes all set bit positions (plus `idx`) into `tail` and returns updated `tail`.
/// Assumes `tail` has room for at least 64 u32s at the current write head (we allocate `len + 64`).
inline fn writeBits(tail_in: [*]u32, idx: u32, bits_in: u64) [*]u32 {
    if (bits_in == 0) return tail_in;

    const dst = tail_in;
    const cnt: usize = @popCount(bits_in);
    var bits = if (comptime prefer_rbit) simd.reverseBits64(bits_in) else bits_in;

    // ARM64 typical JSON has 4-8 structurals per 64-byte block: write 4 unconditionally, then step by 2.
    inline for (0..4) |k| {
        writeBitIndex(dst, idx, &bits, k);
    }

    if (cnt > 4) {
        @branchHint(.unlikely);

        inline for (2..12) |g| {
            const base = g * 2;

            writeBitIndex(dst, idx, &bits, base);
            writeBitIndex(dst, idx, &bits, base + 1);

            if (cnt <= base + 2) return dst + cnt;
        }

        var k: usize = 24;

        while (k < cnt) : (k += 1) {
            if (comptime prefer_rbit) {
                const lz: u32 = @clz(bits);
                dst[k] = idx + lz;
                bits ^= (@as(u64, 0x8000000000000000) >> @intCast(lz));
            } else {
                const tz: u32 = @ctz(bits);

                dst[k] = idx + tz;
                bits &= bits -% 1;
            }
        }
    }

    return dst + cnt;
}

pub fn Indexer(comptime options: Options) type {
    return struct {
        /// `out_indices` must have capacity >= `len + 64` (to absorb speculative writes + sentinels).
        /// Processes `buf[0..len]` (does not assume trailing padding is spaces; handles tail safely).
        pub fn indexPadded(buf: [*]const u8, len: usize, out_indices: [*]u32) Stage1Error!usize {
            return indexUnpadded(buf[0..len], out_indices);
        }
        /// Processes any slice without requiring caller padding; copies only the final `len & 63`
        /// (or 64 if `len % 64 == 0` is handled cleanly) tail bytes into a stack buffer.
        pub fn indexUnpadded(input: []const u8, out_indices: [*]u32) Stage1Error!usize {
            if (input.len == 0) return error.Empty;

            if (comptime options.force_scalar) {
                return indexScalar(input, out_indices);
            }

            const len = input.len;
            const buf = input.ptr;
            var tail = out_indices;
            var str_scanner: StringScanner = .{};
            var utf8_checker: utf8.Utf8Checker = .{};
            var prev_scalar_end: u64 = 1;
            var prev_structurals: u64 = 0;
            var unescaped_err: u64 = 0;
            const full_end = len & ~@as(usize, 63);
            var idx: usize = 0;

            while (idx < full_end) : (idx += 64) {
                const block = simd.Block64.load(buf + idx);
                const backslash = simd.eqMask64(block, '\\');
                const quotes = simd.eqMask64(block, '"');
                const str_blk = str_scanner.next(backslash, quotes, options.use_hw_clmul);
                const cls = simd.classifyBlock64(block);
                const scalar_end = cls.op | cls.whitespace | str_blk.quote;
                const follows_scalar_end = (scalar_end << 1) | prev_scalar_end;
                prev_scalar_end = scalar_end >> 63;

                const unescaped = simd.lteqMask64(block, 0x1F);

                utf8_checker.checkNextBlock(block);

                tail = writeBits(tail, @truncate(idx -% 64), prev_structurals);

                const potential = cls.op | (follows_scalar_end & ~cls.whitespace);
                prev_structurals = potential & str_blk.not_string_tail;
                unescaped_err |= unescaped & ~str_blk.outside_string;
            }

            const rem = len - full_end;

            if (rem > 0) {
                var last_buf: [64]u8 = @splat(' ');

                @memcpy(last_buf[0..rem], buf[full_end..len]);

                const block = simd.Block64.load(&last_buf);
                const backslash = simd.eqMask64(block, '\\');
                const quotes = simd.eqMask64(block, '"');
                const str_blk = str_scanner.next(backslash, quotes, options.use_hw_clmul);
                const cls = simd.classifyBlock64(block);
                const scalar_end = cls.op | cls.whitespace | str_blk.quote;
                const follows_scalar_end = (scalar_end << 1) | prev_scalar_end;
                const unescaped = simd.lteqMask64(block, 0x1F);

                utf8_checker.checkNextBlock(block);

                tail = writeBits(tail, @truncate(full_end -% 64), prev_structurals);

                const potential = cls.op | (follows_scalar_end & ~cls.whitespace);
                prev_structurals = potential & str_blk.not_string_tail;
                unescaped_err |= unescaped & ~str_blk.outside_string;
                tail = writeBits(tail, @intCast(full_end), prev_structurals);
            } else {
                tail = writeBits(tail, @intCast(full_end - 64), prev_structurals);
            }

            const count = (@intFromPtr(tail) - @intFromPtr(out_indices)) / @sizeOf(u32);

            out_indices[count] = @intCast(len);
            out_indices[count + 1] = @intCast(len);
            out_indices[count + 2] = 0;

            if (str_scanner.isUnclosedString()) {
                if (unescaped_err != 0) return error.UnescapedChars;

                utf8_checker.checkEof();

                if (utf8_checker.hasErrors()) return error.InvalidUtf8;

                return error.UnclosedString;
            }

            if (unescaped_err != 0) return error.UnescapedChars;
            if (count == 0) return error.Empty;

            utf8_checker.checkEof();

            if (utf8_checker.hasErrors()) return error.InvalidUtf8;

            return count;
        }
    };
}

pub fn indexScalar(input: []const u8, out_indices: [*]u32) Stage1Error!usize {
    if (input.len == 0) return error.Empty;

    var count: usize = 0;
    var in_string = false;
    var escaped = false;
    var prev_scalar_end = true;
    var unescaped_err = false;

    for (input, 0..) |c, i| {
        if (in_string) {
            if (escaped) {
                escaped = false;
            } else if (c == '\\') {
                escaped = true;
            } else if (c == '"') {
                in_string = false;
                prev_scalar_end = true;
            } else if (c <= 0x1F) {
                unescaped_err = true;
            }
        } else {
            const is_ws = (c == ' ' or c == '\t' or c == '\n' or c == '\r');
            const is_op = (c == '{' or c == '}' or c == '[' or c == ']' or c == ':' or c == ',');

            if (c == '"') {
                out_indices[count] = @intCast(i);
                count += 1;
                in_string = true;
                prev_scalar_end = false;
            } else if (is_op) {
                out_indices[count] = @intCast(i);
                count += 1;
                prev_scalar_end = true;
            } else if (is_ws) {
                prev_scalar_end = true;
            } else {
                if (prev_scalar_end) {
                    out_indices[count] = @intCast(i);
                    count += 1;
                    prev_scalar_end = false;
                }
            }
        }
    }

    out_indices[count] = @intCast(input.len);
    out_indices[count + 1] = @intCast(input.len);
    out_indices[count + 2] = 0;

    if (in_string) {
        if (unescaped_err) return error.UnescapedChars;
        if (!std.unicode.utf8ValidateSlice(input)) return error.InvalidUtf8;

        return error.UnclosedString;
    }

    if (unescaped_err) return error.UnescapedChars;
    if (count == 0) return error.Empty;
    if (!std.unicode.utf8ValidateSlice(input)) return error.InvalidUtf8;

    return count;
}
