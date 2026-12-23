const std = @import("std");
const program = @import("program");
const config = @import("config");
const allocation_testing = @import("allocation_testing");
const testing = std.testing;
const Arena = std.heap.ArenaAllocator;

const Input = struct {
    bytes: []const u8 = "",
    text: []const u8 = "",
    units: []const u16 = &.{},
    points: []const u32 = &.{},
};

fn run(arena: *Arena, op: []const u8, in: Input) !program.Output {
    const raw = try program.execute(arena, .{
        .op = op,
        .bytes = in.bytes,
        .text = in.text,
        .units = in.units,
        .points = in.points,
    });

    return if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;
}

fn roundTrip(arena: *Arena, bytes: []const u8, count: usize, length: usize) !program.Output {
    const out = try run(arena, "convert", .{ .bytes = bytes });

    try testing.expectEqual(count, out.count);
    try testing.expectEqual(count, out.points.len);
    try testing.expectEqual(length, out.length);
    try testing.expectEqual(length, out.units.len);

    const from16 = try run(arena, "utf16", .{ .units = out.units });
    const from32 = try run(arena, "utf32", .{ .points = out.points });

    for ([_][]const u8{ from16.bytes, from16.text, from32.bytes, from32.text }) |result| {
        try testing.expectEqualStrings(bytes, result);
    }

    return out;
}

test "ASCII and multibyte UTF round trips at every prefix length through 199" {
    const suffix = "α字🚀";
    var buffer: [199 + suffix.len]u8 = @splat('x');

    for (0..200) |len| {
        var arena = Arena.init(testing.allocator);

        defer arena.deinit();

        const ascii = buffer[0..len];
        const plain = try run(&arena, "inspect", .{ .bytes = ascii });

        try testing.expect(plain.ascii and plain.valid);

        _ = try roundTrip(&arena, ascii, len, len);

        if (len >= 2 and len < suffix.len) {
            @memcpy(buffer[len - 2 .. len], "α");

            _ = try roundTrip(&arena, buffer[0..len], len - 1, len - 1);

            @memset(buffer[len - 2 .. len], 'x');
        }

        @memcpy(buffer[len..][0..suffix.len], suffix);

        const mixed = buffer[0 .. len + suffix.len];
        const info = try run(&arena, "inspect", .{ .bytes = mixed });

        try testing.expect(!info.ascii and info.valid);
        try testing.expectEqualStrings(mixed, (try run(&arena, "decode", .{ .bytes = mixed })).text);

        _ = try roundTrip(&arena, mixed, len + 3, len + 4);

        @memset(buffer[len..][0..suffix.len], 'x');
    }
}

test "BOM precedence, byte lengths and UTF-8 decoding" {
    var arena = Arena.init(testing.allocator);

    defer arena.deinit();

    const Case = struct { []const u8, @FieldType(program.Output, "bom"), usize };

    for ([_]Case{
        .{ "hello", .None, 0 },
        .{ "\xef\xbb\xbfhello", .Utf8, 3 },
        .{ "\xff\xfeh\x00", .Utf16Le, 2 },
        .{ "\xfe\xff\x00h", .Utf16Be, 2 },
        .{ "\xff\xfe\x00\x00", .Utf32Le, 4 },
        .{ "\x00\x00\xfe\xff", .Utf32Be, 4 },
    }) |case| {
        const bytes, const kind, const size = case;
        const in = Input{ .bytes = bytes };
        const result = try run(&arena, "inspect", in);

        try testing.expectEqual(kind, result.bom);
        try testing.expectEqual(size, result.size);

        if (kind == .None or kind == .Utf8) {
            try testing.expectEqualStrings("hello", (try run(&arena, "decode", in)).text);
        } else {
            try testing.expectError(error.InvalidUtf8, run(&arena, "decode", in));
        }
    }
}

fn rejectUtf8(arena: *Arena, bytes: []const u8) !void {
    const in = Input{ .bytes = bytes };

    try testing.expect(!(try run(arena, "inspect", in)).valid);

    for ([_][]const u8{ "decode", "convert", "to32" }) |op| {
        try testing.expectError(error.InvalidUtf8, run(arena, op, in));
    }
}

test "malformed UTF-8, unpaired surrogates and invalid scalar values" {
    var arena = Arena.init(testing.allocator);

    defer arena.deinit();

    for ([_][]const u8{
        "\x80", "\xc0\x80", "\xe0\x80\x80", "\xf0\x80\x80\x80",
        "\xed\xa0\x80", "\xed\xbf\xbf", "\xf4\x90\x80\x80",
        "\xc2", "\xe2\x82", "\xf0\x9f\x9a",
    }) |bad| {
        try rejectUtf8(&arena, bad);
    }

    for ([_][]const u16{ &.{0xd800}, &.{0xdbff}, &.{0xdc00}, &.{0xdfff}, &.{ 0xd800, 'a' } }) |bad| {
        try testing.expectError(error.InvalidUtf16, run(&arena, "utf16", .{ .units = bad }));
    }

    for ([_]u32{ 0xd800, 0x110000 }) |bad| {
        try testing.expectError(error.InvalidUtf32, run(&arena, "utf32", .{ .points = &.{bad} }));
    }
}

fn checkBase64(arena: *Arena, bytes: []const u8, expected: []const u8, url: bool) !void {
    const encoded = try run(arena, if (url) "url" else "base64", .{ .bytes = bytes });

    try testing.expectEqualStrings(expected, encoded.text);

    const decoded = try run(arena, if (url) "unurl" else "unbase64", .{ .text = expected });

    try testing.expectEqualStrings(bytes, decoded.bytes);

    if (!url) {
        try testing.expectEqual(expected.len, encoded.size);
        try testing.expectEqual(expected.len / 4 * 3, decoded.size);
    }
}

test "padded Base64 and both Hex alphabets match Zig at lengths 0 through 199" {
    var input: [199]u8 = undefined;
    var buf: [268]u8 = undefined;

    for (&input, 0..) |*byte, i| byte.* = @truncate(i * 37 ^ (i >> 2) ^ 0xa5);

    const lower = std.fmt.bytesToHex(input, .lower);
    const upper = std.fmt.bytesToHex(input, .upper);

    for (0..200) |len| {
        var arena = Arena.init(testing.allocator);

        defer arena.deinit();

        const bytes = input[0..len];

        try checkBase64(&arena, bytes, std.base64.standard.Encoder.encode(&buf, bytes), false);
        try checkBase64(&arena, bytes, std.base64.url_safe.Encoder.encode(&buf, bytes), true);

        for ([_][]const u8{ "hex", "upper" }, [_][]const u8{ &lower, &upper }) |op, hex| {
            const encoded = try run(&arena, op, .{ .bytes = bytes });

            try testing.expectEqualStrings(hex[0 .. 2 * len], encoded.text);
            try testing.expectEqualStrings(bytes, (try run(&arena, "unhex", .{ .text = encoded.text })).bytes);
        }
    }
}

test "strict Base64 padding, SIMD invalid lanes and malformed Hex" {
    var arena = Arena.init(testing.allocator);

    defer arena.deinit();

    for ([_][]const u8{ "A", "AA", "AAA", "AA=A", "AA/=", "A/==", "A===", "====", "AR==" }) |bad| {
        try testing.expectError(error.InvalidPadding, run(&arena, "unbase64", .{ .text = bad }));
    }

    for ([_][]const u8{ "unbase64", "unurl" }) |op| {
        for ([_][]const u8{ "A..A", "Zm9vYmFyZm9vYmFyA..A", "!!!!" }) |bad| {
            try testing.expectError(error.InvalidCharacter, run(&arena, op, .{ .text = bad }));
        }

        var block: [64]u8 = @splat('A');

        for (&block) |*lane| {
            lane.* = '!';

            try testing.expectError(error.InvalidCharacter, run(&arena, op, .{ .text = &block }));

            lane.* = 'A';
        }
    }

    try testing.expectError(error.InvalidHex, run(&arena, "unhex", .{ .text = "abc" }));
    try testing.expectError(error.InvalidCharacter, run(&arena, "unhex", .{ .text = "00112233445566778899aabbccddeeffg0" }));
}

test "UTF scalar and surrogate boundaries and optional simdutf oracle" {
    var arena = Arena.init(testing.allocator);

    defer arena.deinit();

    const bytes = "Ae\u{301}字🚀\u{10000}\u{10ffff}";
    const points = [_]u32{ 'A', 'e', 0x301, 0x5b57, 0x1f680, 0x10000, 0x10ffff };
    const units = [_]u16{ 'A', 'e', 0x301, 0x5b57, 0xd83d, 0xde80, 0xd800, 0xdc00, 0xdbff, 0xdfff };
    const out = try roundTrip(&arena, bytes, points.len, units.len);

    try testing.expectEqualSlices(u32, &points, out.points);
    try testing.expectEqualSlices(u16, &units, out.units);
    if (config.explicit) try checkOracle();
}

fn checkOracle() !void {
    const data = try std.Io.Dir.cwd().readFileAlloc(testing.io, config.oracle_file, testing.allocator, .limited(4 * 1024 * 1024));

    defer testing.allocator.free(data);

    var lines = std.mem.tokenizeScalar(u8, data, '\n');
    var checked: usize = 0;

    while (lines.next()) |line| {
        var arena = Arena.init(testing.allocator);

        defer arena.deinit();

        // The empty input occupies the first column of the first row.
        var fields = std.mem.splitScalar(u8, line, ' ');
        var columns: [8][]const u8 = undefined;

        for (&columns) |*field| field.* = fields.next() orelse return error.InvalidOracle;
        if (fields.next() != null) return error.InvalidOracle;

        const hex = columns[0];
        const bytes = try std.fmt.hexToBytes(try arena.allocator().alloc(u8, hex.len / 2), hex);
        const info = try run(&arena, "inspect", .{ .bytes = bytes });

        try testing.expectEqual(try std.fmt.parseInt(u1, columns[1], 10) == 1, info.ascii);
        try testing.expectEqual(try std.fmt.parseInt(u1, columns[2], 10) == 1, info.valid);

        const base64 = if (std.mem.eql(u8, columns[7], "-")) "" else columns[7];

        try checkBase64(&arena, bytes, base64, false);

        if (info.valid) {
            const count = try std.fmt.parseInt(usize, columns[3], 10);
            const length = try std.fmt.parseInt(usize, columns[4], 10);
            const out = try roundTrip(&arena, bytes, count, length);

            try testing.expectEqual(try std.fmt.parseInt(u64, columns[5], 16), std.hash.Fnv1a_64.hash(std.mem.sliceAsBytes(out.units)));
            try testing.expectEqual(try std.fmt.parseInt(u64, columns[6], 16), std.hash.Fnv1a_64.hash(std.mem.sliceAsBytes(out.points)));
        } else {
            try rejectUtf8(&arena, bytes);
        }

        checked += 1;
    }

    try testing.expect(checked >= 15);
}

fn checkAllocations(allocator: std.mem.Allocator) !void {
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const bytes = "abc字🚀";
    _ = try roundTrip(&arena, bytes, 5, 6);

    var buffer: [16]u8 = undefined;

    try checkBase64(&arena, bytes, std.base64.standard.Encoder.encode(&buffer, bytes), false);
    try checkBase64(&arena, bytes, std.base64.url_safe.Encoder.encode(&buffer, bytes), true);

    for ([_][]const u8{ "hex", "upper" }) |op| {
        const encoded = try run(&arena, op, .{ .bytes = bytes });

        try testing.expectEqualStrings(bytes, (try run(&arena, "unhex", .{ .text = encoded.text })).bytes);
    }
}

test "UTF and codec operations release all allocations on failure" {
    try allocation_testing.checkAllAllocationFailures(testing.allocator, checkAllocations, .{});
}
