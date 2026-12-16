const std = @import("std");
const simd = @import("simd");
const Scan = simd.SimdScanner;
const Scalar = simd.Scanner(true);
const expectEqual = std.testing.expectEqual;

test "absolute offsets, first match, absent delimiters and end positions" {
    const input = "\t \r\nabc_DEF09-";

    try expectEqual(4, Scan.skipWhitespace(input, 0));
    try expectEqual(13, Scan.skipAsciiIdent(input, 4));
    try expectEqual(2, Scan.findLineEnd(input, 0));
    try expectEqual(3, Scan.findLineEnd(input, 3));
    try expectEqual(input.len, Scan.findLineEnd(input, 4));
    try expectEqual(input.len, Scan.skipAsciiIdent(input, input.len));
    try expectEqual(input.len, Scan.skipWhitespace(input, input.len));
    try expectEqual(1, Scan.indexOfScalar("abb", 'b').?);
    try expectEqual(0, Scan.indexOfAny2("abb", 'b', 'a').?);
    try expectEqual(1, Scan.indexOfAny3("abb", 'x', 'b', 'b').?);
    try expectEqual(2, Scan.findQuoteOrEscape("''\\\n'", 2, '\'').?);
    try expectEqual(3, Scan.findQuoteOrEscape("''\\\n'", 3, '\'').?);
    try expectEqual(4, Scan.findQuoteOrEscape("''\\\n'", 4, '\'').?);
    try std.testing.expect(Scan.findXmlDelimiter("()[]/=", 0) == null);
    try std.testing.expect(Scan.findQuoteOrEscape("abc", 3, '"') == null);
}

fn compare(input: []const u8, start: usize) !void {
    try expectEqual(Scalar.indexOfScalar(input, 0), Scan.indexOfScalar(input, 0));
    try expectEqual(Scalar.indexOfAny2(input, 0xff, 0x80), Scan.indexOfAny2(input, 0xff, 0x80));
    try expectEqual(Scalar.indexOfAny3(input, 0, 1, 127), Scan.indexOfAny3(input, 0, 1, 127));
    try expectEqual(Scalar.skipWhitespace(input, start), Scan.skipWhitespace(input, start));
    try expectEqual(Scalar.skipAsciiIdent(input, start), Scan.skipAsciiIdent(input, start));
    try expectEqual(Scalar.findLineEnd(input, start), Scan.findLineEnd(input, start));
    try expectEqual(Scalar.findQuoteOrEscape(input, start, '"'), Scan.findQuoteOrEscape(input, start, '"'));
    try expectEqual(Scalar.findXmlDelimiter(input, start), Scan.findXmlDelimiter(input, start));
    try expectEqual(Scalar.isAsciiOnly(input), Scan.isAsciiOnly(input));
}

test "unaligned lengths 0 through 257 with scalar tails" {
    const buffer = try std.testing.allocator.alloc(u8, 257 + 16);

    defer std.testing.allocator.free(buffer);

    for (0..258) |len| {
        const input = buffer[len % 16 ..][0..len];
        const start = len / 3;

        @memset(input, 'A');

        try compare(input, start);
        try std.testing.expect(Scan.isAsciiOnly(input));
        if (len == 0) continue;

        for ([_]u8{ 0, 1, 127, 128, 255, '\r', '\n', '\\', '"', '<' }) |byte| {
            input[len - 1] = byte;

            try compare(input, start);
            try expectEqual(len - 1, Scan.indexOfScalar(input, byte).?);
            try expectEqual(byte < 128, Scan.isAsciiOnly(input));
        }

        @memset(input, ' ');

        input[len - 1] = 0xff;

        try expectEqual(len - 1, Scan.skipWhitespace(input, start));
        try compare(input, start);
    }
}

test "all byte classes in each vector lane" {
    var buffer: [33]u8 = undefined;

    for (0..256) |value| {
        const byte: u8 = @intCast(value);

        for (1..17) |pos| {
            @memset(&buffer, 'a');

            buffer[pos] = byte;

            const ident = std.ascii.isAlphanumeric(byte) or byte == '_';

            try expectEqual(if (ident) @as(usize, buffer.len) else pos, Scan.skipAsciiIdent(&buffer, 1));

            const xml: ?usize = switch (byte) {
                '<', '>', '{', '}', '"', '\'' => pos,
                else => null,
            };

            try expectEqual(xml, Scan.findXmlDelimiter(&buffer, 1));
            try compare(&buffer, 1);

            @memset(&buffer, ' ');

            buffer[pos] = byte;
            const white = byte == ' ' or byte == '\r' or byte == '\n' or byte == '\t';

            try expectEqual(if (white) @as(usize, buffer.len) else pos, Scan.skipWhitespace(&buffer, 1));
        }
    }
}
