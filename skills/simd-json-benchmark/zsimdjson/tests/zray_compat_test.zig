const std = @import("std");
const zsimdjson = @import("zsimdjson");

const JsonMember = struct {
    key: []const u8,
    value: JsonValue,
};

const JsonValue = union(enum) {
    Null,
    Bool: bool,
    Number: f64,
    String: []const u8,
    Array: []const JsonValue,
    Object: []const JsonMember,
};

fn parse(allocator: std.mem.Allocator, text: []const u8) !JsonValue {
    return zsimdjson.value_dom.parseInto(JsonValue, JsonMember, allocator, text);
}

fn tryParse(allocator: std.mem.Allocator, text: []const u8) !?JsonValue {
    return parse(allocator, text) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
}

fn stringify(allocator: std.mem.Allocator, value: JsonValue) ![]const u8 {
    return zsimdjson.stringify.stringifyInto(JsonValue, allocator, value, null);
}

fn stringifyPretty(allocator: std.mem.Allocator, value: JsonValue, indent: u8) ![]const u8 {
    return zsimdjson.stringify.stringifyInto(JsonValue, allocator, value, indent);
}

const sample_payload =
    \\{"name":"zray","count":42,"ratio":-1.5,"ok":true,"empty":null,"tags":["fast","safe"],"esc":"a\nb\tc\"\\/\uD83D\uDE00"}
;

test "zray compat: RFC 8259 value kinds, zero-copy pointers, and round-trip" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();
    const value = try parse(alloc, sample_payload);

    try std.testing.expect(value == .Object);
    try std.testing.expectEqual(@as(usize, 7), value.Object.len);

    const name_member = value.Object[0];

    try std.testing.expectEqualStrings("name", name_member.key);

    const src_start = @intFromPtr(sample_payload.ptr);
    const src_end = src_start + sample_payload.len;

    try std.testing.expect(@intFromPtr(name_member.key.ptr) >= src_start);
    try std.testing.expect(@intFromPtr(name_member.key.ptr) < src_end);
    try std.testing.expectEqualStrings("zray", name_member.value.String);
    try std.testing.expect(@intFromPtr(name_member.value.String.ptr) >= src_start);
    try std.testing.expect(@intFromPtr(name_member.value.String.ptr) + name_member.value.String.len <= src_end);
    try std.testing.expectEqualStrings("a\nb\tc\"\\/\u{1F600}", value.Object[6].value.String);

    const compact = try stringify(alloc, value);

    try std.testing.expectEqualStrings(
        "{\"name\":\"zray\",\"count\":42,\"ratio\":-1.5,\"ok\":true,\"empty\":null,\"tags\":[\"fast\",\"safe\"],\"esc\":\"a\\nb\\tc\\\"\\\\/\u{1F600}\"}",
        compact,
    );

    const reparsed = try parse(alloc, compact);

    try std.testing.expectEqualStrings("a\nb\tc\"\\/\u{1F600}", reparsed.Object[6].value.String);
}

test "zray compat: -0.0 normalization and control character escaping" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    try std.testing.expectEqualStrings("0", try stringify(alloc, .{ .Number = -0.0 }));
    const ctrl = JsonValue{ .String = "\x00\x08\x0c\n\r\t\x1f\"\\" };
    const ctrl_str = try stringify(alloc, ctrl);
    try std.testing.expectEqualStrings("\"\\u0000\\b\\f\\n\\r\\t\\u001f\\\"\\\\\"", ctrl_str);

    const decoded = try parse(alloc, ctrl_str);

    try std.testing.expectEqualStrings("\x00\x08\x0c\n\r\t\x1f\"\\", decoded.String);
}

test "zray compat: exact error classification, depth 128/129, and indentation" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    try std.testing.expectError(error.UnexpectedEndOfInput, parse(alloc, "   "));
    try std.testing.expectError(error.UnexpectedToken, parse(alloc, "1 2"));
    try std.testing.expectError(error.InvalidJson, parse(alloc, "01"));
    try std.testing.expectError(error.UnexpectedToken, parse(alloc, "+1"));
    try std.testing.expectError(error.UnexpectedToken, parse(alloc, ".5"));
    try std.testing.expectError(error.InvalidJson, parse(alloc, "1."));
    try std.testing.expectError(error.InvalidJson, parse(alloc, "1e"));
    try std.testing.expectError(error.InvalidJson, parse(alloc, "\"a\nb\""));
    try std.testing.expectError(error.UnexpectedToken, parse(alloc, "[1,]"));
    try std.testing.expectError(error.UnexpectedToken, parse(alloc, "{\"a\":1,}"));
    try std.testing.expectError(error.InvalidUnicodeEscape, parse(alloc, "\"\\uD83D\""));
    try std.testing.expectError(error.InvalidUnicodeEscape, parse(alloc, "\"\\uDC00\""));
    try std.testing.expectError(error.InvalidUnicodeEscape, parse(alloc, "\"\\uD83D\\u0041\""));

    const invalid_utf8 = [_]u8{ '"', 0xff, '"' };

    try std.testing.expectError(error.InvalidJson, parse(alloc, &invalid_utf8));

    var deep: [(128 + 1) * 2]u8 = undefined;

    @memset(deep[0 .. 128 + 1], '[');
    @memset(deep[128 + 1 ..], ']');

    try std.testing.expectError(error.DepthLimitExceeded, parse(alloc, &deep));
    try std.testing.expectEqual(@as(?JsonValue, null), try tryParse(alloc, "{bad"));

    const ok = try tryParse(alloc, "[1,true]");

    try std.testing.expect(ok != null);
    try std.testing.expectEqual(@as(usize, 2), ok.?.Array.len);
    try std.testing.expectError(error.NonFiniteNumber, stringify(alloc, .{ .Number = std.math.nan(f64) }));
    try std.testing.expectError(error.NonFiniteNumber, stringify(alloc, .{ .Number = std.math.inf(f64) }));
    try std.testing.expectError(error.NonFiniteNumber, stringify(alloc, .{ .Number = -std.math.inf(f64) }));

    for ([_][]const u8{ "-", "-x", "1e+", "1e500", "\"\\q\"", "\"\x00\"", "\"\\n\xff\"", "\"\xff\\t\"" }) |t| {
        try std.testing.expectError(error.InvalidJson, parse(alloc, t));
    }

    for ([_][]const u8{ "", "tru", "[", "[1,", "{\"a\"", "{\"a\":", "\"abc", "\"abc\\" }) |t| {
        try std.testing.expectError(error.UnexpectedEndOfInput, parse(alloc, t));
    }

    for ([_][]const u8{ "x", "trux", "null!", "[1 2]", "{a:1}", "{\"a\" 1}" }) |t| {
        try std.testing.expectError(error.UnexpectedToken, parse(alloc, t));
    }

    try std.testing.expectError(error.InvalidUnicodeEscape, parse(alloc, "\"\\u123\""));
    try std.testing.expectError(error.InvalidUnicodeEscape, parse(alloc, "\"\\u00xz\""));

    var buf128: [260]u8 = undefined;

    @memset(buf128[0..128], '[');
    @memcpy(buf128[128..132], "null");
    @memset(buf128[132..], ']');

    const parsed128 = try parse(alloc, &buf128);

    try std.testing.expectEqualStrings(&buf128, try stringify(alloc, parsed128));
    try std.testing.expectError(error.DepthLimitExceeded, stringify(alloc, .{ .Array = &.{parsed128} }));

    const ind_text = "{\"k\":[1]}";
    const ind_val = try parse(alloc, ind_text);

    try std.testing.expectEqualStrings("{\n\"k\": [\n1\n]\n}", try stringifyPretty(alloc, ind_val, 0));
    try std.testing.expectEqualStrings("{\n  \"k\": [\n    1\n  ]\n}", try stringifyPretty(alloc, ind_val, 2));
    try std.testing.expectEqualStrings("{\n        \"k\": [\n                1\n        ]\n}", try stringifyPretty(alloc, ind_val, 12));
}

const Op = enum { parse_valid, parse_invalid, try_valid, try_invalid, stringify_ok, non_finite };

fn checkAllocFailure(allocator: std.mem.Allocator, mode: Op) !void {
    const invalid = "{\"a\":\"\\n\",\"b\":[1,}";

    switch (mode) {
        .parse_valid => {
            const v = try parse(allocator, sample_payload);

            defer zsimdjson.value_dom.deinitValueInto(JsonValue, allocator, v, sample_payload);
        },
        .parse_invalid => {
            if (parse(allocator, invalid)) |v| {
                zsimdjson.value_dom.deinitValueInto(JsonValue, allocator, v, invalid);

                return error.ExpectedSyntaxError;
            } else |err| switch (err) {
                error.UnexpectedToken => return,
                else => return err,
            }
        },
        .try_valid => {
            const v = (try tryParse(allocator, sample_payload)) orelse return error.ExpectedValue;

            defer zsimdjson.value_dom.deinitValueInto(JsonValue, allocator, v, sample_payload);
        },
        .try_invalid => {
            if (try tryParse(allocator, invalid)) |v| {
                zsimdjson.value_dom.deinitValueInto(JsonValue, allocator, v, invalid);

                return error.ExpectedNull;
            }
        },
        .stringify_ok => {
            const val = JsonValue{ .Object = &.{
                .{ .key = "k\n1", .value = .{ .Number = 3.5 } },
                .{ .key = "arr", .value = .{ .Array = &.{ .{ .Bool = true }, .Null, .{ .String = "x\"y" } } } },
            } };

            const s = try stringify(allocator, val);

            defer allocator.free(s);

            try std.testing.expectEqualStrings("{\"k\\n1\":3.5,\"arr\":[true,null,\"x\\\"y\"]}", s);
        },
        .non_finite => {
            if (stringify(allocator, .{ .Array = &.{ .{ .String = "a\n" }, .{ .Number = std.math.inf(f64) } } })) |s| {
                allocator.free(s);

                return error.ExpectedNonFinite;
            } else |err| switch (err) {
                error.NonFiniteNumber => return,
                else => return err,
            }
        },
    }
}

test "zray compat: cleans up all allocations on every failure point" {
    for (std.enums.values(Op)) |mode| {
        try std.testing.checkAllAllocationFailures(std.testing.allocator, checkAllocFailure, .{mode});
    }
}
