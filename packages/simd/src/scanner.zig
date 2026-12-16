const std = @import("std");
const config = @import("config.zig");
const width = config.group_width;
const Bytes = @Vector(width, u8);

inline fn bits(lanes: @Vector(width, bool)) u16 {
    const mask: u16 = @bitCast(lanes);

    return if (@import("builtin").cpu.arch.endian() == .little) mask else @bitReverse(mask);
}

inline fn equal(bytes: Bytes, byte: u8) u16 {
    return bits(bytes == @as(Bytes, @splat(byte)));
}

pub const SimdScanner = Scanner(false);

pub fn Scanner(comptime force_scalar: bool) type {
    return struct {
        const vector = config.simdEnabled(force_scalar);

        inline fn search(input: []const u8, start: usize, needles: anytype, comptime invert: bool) ?usize {
            var i: usize = @min(start, input.len);

            if (comptime vector) {
                while (input.len - i >= width) : (i += width) {
                    const bytes: Bytes = input[i..][0..width].*;
                    var mask: u16 = 0;

                    inline for (needles) |needle| mask |= equal(bytes, needle);

                    const hits = if (invert) ~mask else mask;

                    if (hits != 0) return i + @ctz(hits);
                }
            }

            for (input[i..], i..) |byte, pos| {
                var matched = false;

                inline for (needles) |needle| matched = matched or byte == needle;

                if (matched != invert) return pos;
            }

            return null;
        }
        pub fn indexOfScalar(haystack: []const u8, needle: u8) ?usize {
            return search(haystack, 0, [1]u8{needle}, false);
        }
        pub fn indexOfAny2(haystack: []const u8, a: u8, b: u8) ?usize {
            return search(haystack, 0, [2]u8{ a, b }, false);
        }
        pub fn indexOfAny3(haystack: []const u8, a: u8, b: u8, c: u8) ?usize {
            return search(haystack, 0, [3]u8{ a, b, c }, false);
        }
        pub fn skipWhitespace(input: []const u8, start: usize) usize {
            return search(input, start, " \t\r\n".*, true) orelse input.len;
        }
        pub fn skipAsciiIdent(input: []const u8, start: usize) usize {
            var i: usize = @min(start, input.len);

            if (comptime vector) {
                while (input.len - i >= width) : (i += width) {
                    const bytes: Bytes = input[i..][0..width].*;
                    const lower = bytes | @as(Bytes, @splat(0x20));
                    const letters = bits((lower -% @as(Bytes, @splat('a'))) < @as(Bytes, @splat(26)));
                    const digits = bits((bytes -% @as(Bytes, @splat('0'))) < @as(Bytes, @splat(10)));
                    const stop = ~(letters | digits | equal(bytes, '_'));

                    if (stop != 0) return i + @ctz(stop);
                }
            }

            for (input[i..], i..) |byte, pos| {
                if (byte != '_' and !std.ascii.isAlphanumeric(byte)) return pos;
            }

            return input.len;
        }
        pub fn findLineEnd(input: []const u8, start: usize) usize {
            return search(input, start, "\r\n".*, false) orelse input.len;
        }
        pub fn findQuoteOrEscape(input: []const u8, start: usize, quote: u8) ?usize {
            return search(input, start, [3]u8{ quote, '\\', '\n' }, false);
        }
        pub fn findXmlDelimiter(input: []const u8, start: usize) ?usize {
            return search(input, start, "<>{}\"'".*, false);
        }
        pub fn isAsciiOnly(input: []const u8) bool {
            var i: usize = 0;

            if (comptime vector) {
                var combined: Bytes = @splat(0);

                while (input.len - i >= width) : (i += width) {
                    combined |= @as(Bytes, input[i..][0..width].*);
                }

                if (@reduce(.Or, combined) >= 0x80) return false;
            }

            for (input[i..]) |byte| {
                if (byte >= 0x80) return false;
            }

            return true;
        }
    };
}
