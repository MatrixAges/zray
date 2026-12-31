const std = @import("std");
const program = @import("program");
const allocation_testing = @import("allocation_testing");
const Value = @FieldType(program.Input, "value");

const sample_payload =
    \\{"name":"zray","count":42,"ratio":-1.5,"ok":true,"empty":null,"tags":["fast","safe"],"esc":"a\nb\tc\"\\/\uD83D\uDE00"}
;

test "std:json parses, transforms recursive JsonValue, and stringifies in ZX" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const input_json =
        \\{"name":"hi\n\uD83D\uDE00","flag":false,"nums":[1,2.5],"empty":null}
    ;

    const raw = try program.execute(&arena, .{
        .op = "transform",
        .value = .Null,
        .indent = 2,
        .text = input_json,
        .probe = "{broken",
    });

    const out = if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;

    try std.testing.expect(out.probe_null);

    try std.testing.expectEqualStrings(
        "{\"root\":{\"name\":\"hi\\n\u{1F600}\",\"flag\":true,\"nums\":[2,5],\"empty\":null},\"valid_probe\":false}",
        out.compact,
    );

    try std.testing.expect(std.mem.indexOf(u8, out.pretty, "\n  \"root\": {") != null);

    // Invalid input propagates ParseError cleanly through ZX execution.
    try std.testing.expectError(error.UnexpectedToken, program.execute(&arena, .{
        .op = "transform",
        .value = .Null,
        .indent = 2,
        .text = "[1,]",
        .probe = "null",
    }));
}

test "std:json parses all RFC 8259 value kinds and round-trips through stringify" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const result = try parse(&arena, sample_payload);
    const value = result.parsed;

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
    try std.testing.expect(@intFromPtr(name_member.value.String.ptr) + name_member.value.String.len <= src_end);
    // Escaped string with surrogate pair decoded properly.
    try std.testing.expectEqualStrings("a\nb\tc\"\\/\u{1F600}", value.Object[6].value.String);

    const compact = result.compact;

    try std.testing.expectEqualStrings(
        "{\"name\":\"zray\",\"count\":42,\"ratio\":-1.5,\"ok\":true,\"empty\":null,\"tags\":[\"fast\",\"safe\"],\"esc\":\"a\\nb\\tc\\\"\\\\/\u{1F600}\"}",
        compact,
    );

    const reparsed = try parse(&arena, compact);

    try std.testing.expectEqualStrings("a\nb\tc\"\\/\u{1F600}", reparsed.parsed.Object[6].value.String);

    const pretty = result.pretty;

    try std.testing.expect(std.mem.indexOf(u8, pretty, "\n  \"name\": \"zray\"") != null);
}

test "std:json normalizes -0.0 and escapes control characters" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const neg_zero = Value{ .Number = -0.0 };
    const neg_str = try stringify(&arena, neg_zero);

    try std.testing.expectEqualStrings("0", neg_str);

    const ctrl = Value{ .String = "\x00\x08\x0c\n\r\t\x1f\"\\" };
    const ctrl_str = try stringify(&arena, ctrl);
    try std.testing.expectEqualStrings("\"\\u0000\\b\\f\\n\\r\\t\\u001f\\\"\\\\\"", ctrl_str);

    const decoded = try parse(&arena, ctrl_str);

    try std.testing.expectEqualStrings("\x00\x08\x0c\n\r\t\x1f\"\\", decoded.parsed.String);
}

test "std:json rejects invalid syntax, non-finite numbers, invalid escapes, and excess depth" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    try std.testing.expectError(error.UnexpectedEndOfInput, parse(&arena, "   "));
    try std.testing.expectError(error.UnexpectedToken, parse(&arena, "1 2"));
    try std.testing.expectError(error.InvalidJson, parse(&arena, "01"));
    try std.testing.expectError(error.UnexpectedToken, parse(&arena, "+1"));
    try std.testing.expectError(error.UnexpectedToken, parse(&arena, ".5"));
    try std.testing.expectError(error.InvalidJson, parse(&arena, "1."));
    try std.testing.expectError(error.InvalidJson, parse(&arena, "1e"));
    try std.testing.expectError(error.InvalidJson, parse(&arena, "\"a\nb\""));
    try std.testing.expectError(error.UnexpectedToken, parse(&arena, "[1,]"));
    try std.testing.expectError(error.UnexpectedToken, parse(&arena, "{\"a\":1,}"));
    try std.testing.expectError(error.InvalidUnicodeEscape, parse(&arena, "\"\\uD83D\""));
    try std.testing.expectError(error.InvalidUnicodeEscape, parse(&arena, "\"\\uDC00\""));
    try std.testing.expectError(error.InvalidUnicodeEscape, parse(&arena, "\"\\uD83D\\u0041\""));

    const invalid_utf8 = [_]u8{ '"', 0xff, '"' };

    try std.testing.expectError(error.InvalidJson, parse(&arena, &invalid_utf8));

    var deep: [(128 + 1) * 2]u8 = undefined;

    @memset(deep[0 .. 128 + 1], '[');
    @memset(deep[128 + 1 ..], ']');

    try std.testing.expectError(error.DepthLimitExceeded, parse(&arena, &deep));
    try std.testing.expectEqual(@as(?Value, null), try tryParse(&arena, "{bad"));

    const ok = try tryParse(&arena, "[1,true]");

    try std.testing.expect(ok != null);
    try std.testing.expectEqual(@as(usize, 2), ok.?.Array.len);
    try std.testing.expectError(error.NonFiniteNumber, stringify(&arena, .{ .Number = std.math.nan(f64) }));
    try std.testing.expectError(error.NonFiniteNumber, stringify(&arena, .{ .Number = std.math.inf(f64) }));
}

fn run(arena: *std.heap.ArenaAllocator, op: []const u8, text: []const u8, value: Value, indent: u8) !program.Output {
    const raw = try program.execute(arena, .{
        .op = op,
        .text = text,
        .value = value,
        .indent = indent,
        .probe = "{broken",
    });

    return if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;
}

fn parse(arena: *std.heap.ArenaAllocator, text: []const u8) !program.Output {
    return run(arena, "parse", text, .Null, 2);
}

fn tryParse(arena: *std.heap.ArenaAllocator, text: []const u8) !?Value {
    const result = try run(arena, "try", text, .Null, 2);

    return if (result.probe_null) null else result.parsed;
}

fn stringify(arena: *std.heap.ArenaAllocator, value: Value) ![]const u8 {
    return (try run(arena, "write", "", value, 2)).compact;
}

test "std:json primitives, whitespace, escapes and indentation" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    for ([_][]const u8{ "true", "false", "null", "[]", "{}", "-42" }) |text| {
        const result = try parse(&arena, text);

        try std.testing.expectEqualStrings(text, result.compact);
        try std.testing.expectEqualStrings(text, result.pretty);
    }

    const result = try parse(&arena, " \t\r\n[ 1.5e2, -0.0, 2E+1, 1e-1, { }, [ ] ]\n");

    try std.testing.expectEqualStrings("[150,0,20,0.1,{},[]]", result.compact);
    try std.testing.expectEqualStrings("/é水", (try parse(&arena, "\"\\/\\u00e9\\u6C34\"")).parsed.String);

    const text = "{\"k\":[1]}";

    try std.testing.expectEqualStrings("{\n\"k\": [\n1\n]\n}", (try run(&arena, "parse", text, .Null, 0)).pretty);
    try std.testing.expectEqualStrings("{\n  \"k\": [\n    1\n  ]\n}", (try parse(&arena, text)).pretty);
    try std.testing.expectEqualStrings("{\n        \"k\": [\n                1\n        ]\n}", (try run(&arena, "parse", text, .Null, 12)).pretty);
}

test "std:json distinguishes malformed input from truncation" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    for ([_][]const u8{ "-", "-x", "1e+", "1e500", "\"\\q\"", "\"\x00\"", "\"\\n\xff\"", "\"\xff\\t\"" }) |text| {
        try std.testing.expectError(error.InvalidJson, parse(&arena, text));
    }

    for ([_][]const u8{ "", "tru", "[", "[1,", "{\"a\"", "{\"a\":", "\"abc", "\"abc\\" }) |text| {
        try std.testing.expectError(error.UnexpectedEndOfInput, parse(&arena, text));
    }

    for ([_][]const u8{ "x", "trux", "null!", "[1 2]", "{a:1}", "{\"a\" 1}" }) |text| {
        try std.testing.expectError(error.UnexpectedToken, parse(&arena, text));
    }

    try std.testing.expectError(error.InvalidUnicodeEscape, parse(&arena, "\"\\u123\""));
    try std.testing.expectError(error.InvalidUnicodeEscape, parse(&arena, "\"\\u00xz\""));
    try std.testing.expectError(error.NonFiniteNumber, stringify(&arena, .{ .Number = -std.math.inf(f64) }));
}

test "std:json allows 128 containers around a scalar and rejects 129" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    var buffer: [260]u8 = undefined;

    @memset(buffer[0..128], '[');
    @memcpy(buffer[128..132], "null");
    @memset(buffer[132..], ']');

    const text = &buffer;
    const result = try parse(&arena, text);

    try std.testing.expectEqualStrings(text, result.compact);
    try std.testing.expectError(error.DepthLimitExceeded, stringify(&arena, .{ .Array = &.{result.parsed} }));
}

const Operation = enum { parse_valid, parse_invalid, try_valid, try_invalid, transform, stringify, non_finite };

fn checkOperation(allocator: std.mem.Allocator, mode: Operation) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const invalid = "{\"a\":\"\\n\",\"b\":[1,}";

    switch (mode) {
        .parse_valid => _ = try parse(&arena, sample_payload),
        .parse_invalid => {
            _ = parse(&arena, invalid) catch |err| switch (err) {
                error.UnexpectedToken => return,
                else => return err,
            };

            return error.ExpectedSyntaxError;
        },
        .try_valid => try std.testing.expect(try tryParse(&arena, sample_payload) != null),
        .try_invalid => try std.testing.expect(try tryParse(&arena, invalid) == null),
        .transform => _ = try run(&arena, "transform", sample_payload, .Null, 2),
        .stringify => {
            const result = try run(&arena, "write", "", .{ .Object = &.{
                .{ .key = "k\n1", .value = .{ .Number = 3.5 } },
                .{ .key = "arr", .value = .{ .Array = &.{ .{ .Bool = true }, .Null, .{ .String = "x\"y" } } } },
            } }, 2);

            try std.testing.expectEqualStrings("{\"k\\n1\":3.5,\"arr\":[true,null,\"x\\\"y\"]}", result.compact);
            try std.testing.expect(std.mem.indexOf(u8, result.pretty, "\n  \"arr\": [") != null);
        },
        .non_finite => {
            _ = stringify(&arena, .{ .Array = &.{ .{ .String = "a\n" }, .{ .Number = std.math.inf(f64) } } }) catch |err| switch (err) {
                error.NonFiniteNumber => return,
                else => return err,
            };

            return error.ExpectedNonFiniteNumber;
        },
    }
}

test "std:json cleans up all allocations on every failure point" {
    for (std.enums.values(Operation)) |mode| {
        try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkOperation, .{mode});
    }
}

fn unescapedJson(arena: *std.heap.ArenaAllocator) !void {
    const text =
        \\{"name":"zray","tags":["fast","safe"]}
    ;

    const result = try allocation_testing.expectZeroCopies(program, parse, .{ arena, text });

    try std.testing.expectEqualStrings(text, result.compact);

    const value = try allocation_testing.expectZeroCopies(program, tryParse, .{ arena, text });

    try std.testing.expectEqualStrings("zray", value.?.Object[0].value.String);
}

test "unescaped parse and tryParse reuse arena capacity without copies" {
    try allocation_testing.expectWarmArena(unescapedJson);
}
