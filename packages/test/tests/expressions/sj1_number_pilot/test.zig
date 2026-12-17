const std = @import("std");
const compare = @import("compare.zig");
const testing = std.testing;

fn valid(token: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    const padded = try std.mem.concat(arena.allocator(), u8, &.{ token, ",        " });
    const expected = compare.bits(try std.fmt.parseFloat(f64, token));

    errdefer std.debug.print("number: {s}\n", .{token});

    try testing.expectEqual(expected, compare.bits(try compare.referenceNumber(padded.ptr)));

    for ([_][]const u8{ token, padded }) |input| {
        const number = try compare.parseNumber(&arena, input) orelse return error.UnexpectedRejection;

        try testing.expectEqual(expected, compare.bits(number));
    }
}

test "integer range, sign of zero and SWAR tails" {
    for ([_][]const u8{
        "0", "-0", "-0.0", "1", "-1", "42", "-123456789",
        "1234", "12345678", "1234567890123456", "123456789012345678", "1234567890123456789",
        "-9223372036854775808", "9223372036854775807", "18446744073709551615",
        "0.1234", "0.12345678", "0.1234567890123456", "0.123456789012345678",
        "0.1234567890123456789", "0.1234567890123456789012345", "1234567890123456789012345e-20",
        "1.25E+4", "-0e500", "1e-500", "1e00000000000000000000002",
    }) |token| try valid(token);
}

test "Clinger limits and all cached powers of five" {
    var buffer: [64]u8 = undefined;

    for (0..651) |i| {
        const power = @as(i32, @intCast(i)) - 342;
        const text = try std.fmt.bufPrint(&buffer, "1e{d}", .{power});

        try valid(text);

        if (power >= -23 and power <= 23) {
            for ([_][]const u8{ "9007199254740991", "9007199254740992" }) |digits| {
                try valid(try std.fmt.bufPrint(&buffer, "{s}e{d}", .{ digits, power }));
            }
        }
    }
}

test "round to even, low product carry, subnormals and maximum finite" {
    for ([_][]const u8{
        "9007199254740993.0", "9007199254740995.0", "9007199254740993e0",
        "2125e-39", // First product ends in nine one bits, second product carries.
        "5e-324", "4.9406564584124654e-324", "2.225073858507201e-308",
        "2.2250738585072014e-308", "1.7976931348623157e+308",
        "1.00000000000000011102230246251565404236316680908203125",
    }) |token| try valid(token);
}

test "reject malformed numbers and overflow in the original numeric domain" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    for ([_][]const u8{
        "01", "-01", "1.", ".5", "1e", "1e+", "+1", "-", "", "42x", "1.2.3",
        "1e309", "1.7976931348623159e308", "-9223372036854775809",
        "18446744073709551616", "1234567890123456789012345",
    }) |token| {
        const padded = try std.mem.concat(arena.allocator(), u8, &.{ token, "         " });

        errdefer std.debug.print("invalid number: {s}\n", .{token});

        if (compare.referenceNumber(padded.ptr)) |_| return error.ReferenceAccepted else |_| {}
        try testing.expect((try compare.parseNumber(&arena, token)) == null);
        try testing.expect((try compare.parseNumber(&arena, padded)) == null);
    }
}
