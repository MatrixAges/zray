const std = @import("std");
const allocation_testing = @import("allocation_testing");
const json = @import("standard").json;

const sample_payload =
    \\{"name":"zray","count":42,"ratio":-1.5,"ok":true,"empty":null,"tags":["fast","safe"],"esc":"a\nb\tc\"\\/\uD83D\uDE00"}
;

test "std:json parses all RFC 8259 value kinds and round-trips through stringify" {
    const allocator = std.testing.allocator;
    const value = try json.parse(allocator, sample_payload);

    defer json.deinitValue(allocator, value, sample_payload);

    try std.testing.expect(value == .Object);
    try std.testing.expectEqual(@as(usize, 7), value.Object.len);

    // Unescaped string keys and values share slices directly with source input (zero copy).
    const name_member = value.Object[0];

    try std.testing.expectEqualStrings("name", name_member.key);

    const src_start = @intFromPtr(sample_payload.ptr);
    const src_end = src_start + sample_payload.len;

    try std.testing.expect(@intFromPtr(name_member.key.ptr) >= src_start);
    try std.testing.expect(@intFromPtr(name_member.key.ptr) < src_end);
    try std.testing.expectEqualStrings("zray", name_member.value.String);
    try std.testing.expect(@intFromPtr(name_member.value.String.ptr) >= src_start);
    // Escaped string with surrogate pair decoded properly.
    try std.testing.expectEqualStrings("a\nb\tc\"\\/\u{1F600}", value.Object[6].value.String);

    const compact = try json.stringify(allocator, value);

    defer allocator.free(compact);

    try std.testing.expectEqualStrings(
        "{\"name\":\"zray\",\"count\":42,\"ratio\":-1.5,\"ok\":true,\"empty\":null,\"tags\":[\"fast\",\"safe\"],\"esc\":\"a\\nb\\tc\\\"\\\\/\u{1F600}\"}",
        compact,
    );

    const reparsed = try json.parse(allocator, compact);

    defer json.deinitValue(allocator, reparsed, compact);

    try std.testing.expectEqualStrings("a\nb\tc\"\\/\u{1F600}", reparsed.Object[6].value.String);

    const pretty = try json.stringifyPretty(allocator, value, 2);

    defer allocator.free(pretty);

    try std.testing.expect(std.mem.indexOf(u8, pretty, "\n  \"name\": \"zray\"") != null);
}

test "std:json normalizes -0.0 and escapes control characters" {
    const allocator = std.testing.allocator;
    const neg_zero = json.Value{ .Number = -0.0 };
    const neg_str = try json.stringify(allocator, neg_zero);

    defer allocator.free(neg_str);

    try std.testing.expectEqualStrings("0", neg_str);

    const ctrl = json.Value{ .String = "\x00\x08\x0c\n\r\t\x1f\"\\" };
    const ctrl_str = try json.stringify(allocator, ctrl);

    defer allocator.free(ctrl_str);
    try std.testing.expectEqualStrings("\"\\u0000\\b\\f\\n\\r\\t\\u001f\\\"\\\\\"", ctrl_str);

    const decoded = try json.parse(allocator, ctrl_str);

    defer json.deinitValue(allocator, decoded, ctrl_str);

    try std.testing.expectEqualStrings("\x00\x08\x0c\n\r\t\x1f\"\\", decoded.String);
}

test "std:json rejects invalid syntax, non-finite numbers, invalid escapes, and excess depth" {
    const allocator = std.testing.allocator;

    try std.testing.expectError(error.UnexpectedEndOfInput, json.parse(allocator, "   "));
    try std.testing.expectError(error.UnexpectedToken, json.parse(allocator, "1 2"));
    try std.testing.expectError(error.InvalidJson, json.parse(allocator, "01"));
    try std.testing.expectError(error.UnexpectedToken, json.parse(allocator, "+1"));
    try std.testing.expectError(error.UnexpectedToken, json.parse(allocator, ".5"));
    try std.testing.expectError(error.InvalidJson, json.parse(allocator, "1."));
    try std.testing.expectError(error.InvalidJson, json.parse(allocator, "1e"));
    try std.testing.expectError(error.InvalidJson, json.parse(allocator, "\"a\nb\""));
    try std.testing.expectError(error.UnexpectedToken, json.parse(allocator, "[1,]"));
    try std.testing.expectError(error.UnexpectedToken, json.parse(allocator, "{\"a\":1,}"));
    try std.testing.expectError(error.InvalidUnicodeEscape, json.parse(allocator, "\"\\uD83D\""));
    try std.testing.expectError(error.InvalidUnicodeEscape, json.parse(allocator, "\"\\uDC00\""));
    try std.testing.expectError(error.InvalidUnicodeEscape, json.parse(allocator, "\"\\uD83D\\u0041\""));

    const invalid_utf8 = [_]u8{ '"', 0xff, '"' };

    try std.testing.expectError(error.InvalidJson, json.parse(allocator, &invalid_utf8));

    var deep: [(json.max_depth + 1) * 2]u8 = undefined;

    @memset(deep[0 .. json.max_depth + 1], '[');
    @memset(deep[json.max_depth + 1 ..], ']');

    try std.testing.expectError(error.DepthLimitExceeded, json.parse(allocator, &deep));
    try std.testing.expectEqual(@as(?json.Value, null), try json.tryParse(allocator, "{bad"));

    const ok = try json.tryParse(allocator, "[1,true]");

    try std.testing.expect(ok != null);

    json.deinitValue(allocator, ok.?, "[1,true]");

    try std.testing.expectError(error.NonFiniteNumber, json.stringify(allocator, .{ .Number = std.math.nan(f64) }));
    try std.testing.expectError(error.NonFiniteNumber, json.stringify(allocator, .{ .Number = std.math.inf(f64) }));
}

fn checkOperation(allocator: std.mem.Allocator, mode: enum { parse_valid, parse_invalid, try_invalid, stringify_compact, stringify_pretty }) !void {
    switch (mode) {
        .parse_valid => {
            const v = try json.parse(allocator, sample_payload);

            json.deinitValue(allocator, v, sample_payload);
        },
        .parse_invalid => {
            _ = json.parse(allocator, "{\"a\":\"\\n\",\"b\":[1,}") catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return,
            };
        },
        .try_invalid => {
            const res = try json.tryParse(allocator, "{\"a\":\"\\n\",\"b\":[1,}");

            try std.testing.expect(res == null);
        },
        .stringify_compact => {
            const members = [_]json.Member{
                .{ .key = "k\n1", .value = .{ .Number = 3.5 } },
                .{ .key = "arr", .value = .{ .Array = &.{ .{ .Bool = true }, .Null, .{ .String = "x\"y" } } } },
            };

            const out = try json.stringify(allocator, .{ .Object = &members });

            allocator.free(out);
        },
        .stringify_pretty => {
            const members = [_]json.Member{
                .{ .key = "k\n1", .value = .{ .Number = 3.5 } },
                .{ .key = "arr", .value = .{ .Array = &.{ .{ .Bool = true }, .Null, .{ .String = "x\"y" } } } },
            };

            const out = try json.stringifyPretty(allocator, .{ .Object = &members }, 2);

            allocator.free(out);
        },
    }
}

test "std:json cleans up all allocations on every failure point" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkOperation, .{.parse_valid});
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkOperation, .{.parse_invalid});
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkOperation, .{.try_invalid});
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkOperation, .{.stringify_compact});
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkOperation, .{.stringify_pretty});
}
