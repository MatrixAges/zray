const std = @import("std");
const zsimdjson = @import("zsimdjson");

test "number parsing Eisel-Lemire, Clinger, integers, subnormals, and invalid cases" {
    const valid_f64 = [_]struct { text: []const u8, expected: f64 }{
        .{ .text = "0", .expected = 0.0 },
        .{ .text = "-0.0", .expected = -0.0 },
        .{ .text = "1.0", .expected = 1.0 },
        .{ .text = "1.5e2", .expected = 150.0 },
        .{ .text = "-65.613616999999977", .expected = -65.613616999999977 },
        .{ .text = "1e-308", .expected = 1e-308 },
        .{ .text = "5e-324", .expected = 5e-324 },
        .{ .text = "1.7976931348623157e+308", .expected = 1.7976931348623157e+308 },
        .{ .text = "3.1415926535897932384626433832795028841971693993751", .expected = 3.141592653589793 },
        .{ .text = "7.2057594037927933e+16", .expected = 7.2057594037927933e+16 },
        .{ .text = "0.00000000000000000001", .expected = 1e-20 },
        .{ .text = "0e9999999999999999999999", .expected = 0.0 },
    };

    for (valid_f64) |tc| {
        const res = try zsimdjson.number.parseF64Slice(tc.text, 0);

        try std.testing.expectEqual(@as(u64, @bitCast(tc.expected)), @as(u64, @bitCast(res.value)));
    }

    const invalid = [_][]const u8{ "01", "-01", "1.", ".5", "1e", "1e+", "-", "-x", "1e500", "123a" };

    for (invalid) |tc| {
        try std.testing.expectError(error.InvalidNumber, zsimdjson.number.parseF64Slice(tc, 0));
    }

    var buf: [64]u8 = @splat(' ');

    @memcpy(buf[0..19], "9223372036854775807");

    try std.testing.expectEqual(@as(i64, std.math.maxInt(i64)), try zsimdjson.number.parseInt64(&buf));

    @memcpy(buf[0..20], "-9223372036854775808");

    try std.testing.expectEqual(@as(i64, std.math.minInt(i64)), try zsimdjson.number.parseInt64(&buf));

    @memcpy(buf[0..20], "18446744073709551615");

    try std.testing.expectEqual(@as(u64, std.math.maxInt(u64)), try zsimdjson.number.parseUint64(&buf));
}

test "ondemand ordered and unordered navigation, nested skipping, and scalar reading" {
    const allocator = std.testing.allocator;
    var parser = zsimdjson.ondemand.Parser.init(allocator);

    defer parser.deinit();

    const json =
        \\{"z":{"nested":[1,{"k":"skipme"},3]},"a":42,"b":"hello\nworld","c":true,"d":null,"arr":[10,20,30]}
    ;

    // Ordered access
    {
        var doc = try parser.iterate(json);
        var obj = try doc.getObject();
        const a_val = (try obj.findField("a")).?;

        try std.testing.expectEqual(@as(u64, 42), try a_val.getUint64());

        const b_val = (try obj.findField("b")).?;

        try std.testing.expectEqualStrings("hello\nworld", try b_val.getString());

        const c_val = (try obj.findField("c")).?;

        try std.testing.expectEqual(true, try c_val.getBool());

        const d_val = (try obj.findField("d")).?;

        try std.testing.expect(try d_val.isNull());

        var arr = try (try obj.findField("arr")).?.getArray();
        var sum: u64 = 0;

        while (try arr.next()) |elem| sum += try elem.getUint64();
        try std.testing.expectEqual(@as(u64, 60), sum);
    }

    // Unordered access (reverse key order)
    {
        var doc = try parser.iterate(json);
        var obj = try doc.getObject();

        try std.testing.expectEqualStrings("hello\nworld", try (try obj.findFieldUnordered("b")).?.getString());
        try std.testing.expectEqual(@as(u64, 42), try (try obj.findFieldUnordered("a")).?.getUint64());

        const z = try (try obj.findFieldUnordered("z")).?.getObject();
        var z_mut = z;
        var nested = try (try z_mut.findFieldUnordered("nested")).?.getArray();
        const first = (try nested.next()).?;

        try std.testing.expectEqual(@as(u64, 1), try first.getUint64());
        try std.testing.expect(try obj.findFieldUnordered("missing") == null);
    }
}

test "string unescaping across 32-byte SIMD boundaries and surrogate pairs" {
    const allocator = std.testing.allocator;
    const raw = "\"" ++ (@as([30]u8, @splat('x'))) ++ "\\uD83D\\uDE00\\n\\\"\\\\\\/\\b\\f\\r\\t" ++ (@as([35]u8, @splat('y'))) ++ "\"";
    var dst: [256]u8 = undefined;
    const end_ptr = try zsimdjson.string.parseStringSafe(raw.ptr + 1, &dst, raw.ptr + raw.len);
    const out = dst[0 .. @intFromPtr(end_ptr) - @intFromPtr(&dst)];
    const expected = (@as([30]u8, @splat('x'))) ++ "\xF0\x9F\x98\x80\n\"\\/\x08\x0c\r\t" ++ (@as([35]u8, @splat('y')));

    try std.testing.expectEqualStrings(expected, out);

    var scratch: std.ArrayList(u8) = .empty;

    defer scratch.deinit(allocator);

    const dec = try zsimdjson.string.scanOrDecodeWithScratch(allocator, &scratch, raw, 1, false);

    try std.testing.expect(dec.from_scratch);
    try std.testing.expectEqualStrings(expected, dec.slice);
}
