const std = @import("std");
const program = @import("program");
const allocation_testing = @import("allocation_testing");
const expect = std.testing.expect;
const equal = std.testing.expectEqualStrings;

const sample =
    \\{"name":"zray","values":[-7,18446744073709551615,1.5,true,null,"\uD83D\uDE00",{"skip":[1]}]}
;

fn execute(arena: *std.heap.ArenaAllocator, op: []const u8, text: []const u8) !program.Output {
    const raw = try program.execute(arena, .{ .op = op, .text = text });

    return if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;
}

test "tape and cursor preserve scalar values and traverse nested containers" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    for ([_][]const u8{ "tape", "cursor" }) |op| {
        const result = try execute(&arena, op, sample);

        try expect(result.valid);
        try equal("name", result.key);
        try equal("zray", result.name);
        try equal("😀", result.emoji);
        try expect(result.signed == -7);
        try expect(result.unsigned == std.math.maxInt(u64));
        try expect(result.ratio == 1.5);
        try expect(result.flag);
    }
}

test "cursor resumes after unread containers and consumed strings" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const nested =
        \\{"name":"a\\b", "extra":[{},[1]], "flag":false,"values":[-7,2,1.5,true,null,"ok"]}
    ;
    const result = try execute(&arena, "cursor", nested);

    try expect(result.valid);
    try equal("a\\b", result.name);
    try equal("ok", result.emoji);

    for ([_][]const u8{ "[{},\"ok\"]", "[[1,[2]],\"ok\" ]", "[true,\"ok\"]" }) |text| {
        const resumed = try execute(&arena, "resume", text);

        try expect(resumed.valid);
        try equal("ok", resumed.name);
    }

    const borrowed = try execute(&arena, "cursor", sample);

    try expect(borrowed.name.ptr == sample[9..].ptr);
    try std.testing.expectError(error.UnexpectedToken, execute(&arena, "resume", "[1,]"));
}

test "tape borrows plain strings and round trips decoded UTF-8" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const result = try execute(&arena, "tape", sample);

    try expect(result.key.ptr == sample[2..].ptr);
    try expect(result.name.ptr == sample[9..].ptr);

    try equal(
        \\{"name":"zray","values":[-7,18446744073709551615,1.5,true,null,"😀",{"skip":[1]}]}
    , result.compact);

    const again = try execute(&arena, "tape", result.compact);

    try equal(result.compact, again.compact);
}

test "shuffled field lookup distinguishes equal lengths and shared discriminators" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const empty = try execute(&arena, "match", "");

    try expect(empty.valid and empty.unsigned == 9);

    const keys = [_][]const u8{ "user", "test", "id", "screen_name", "statuses", "best", "retweet_count", "tent", "text" };
    const indices = [_]u64{ 4, 6, 1, 5, 0, 8, 3, 7, 2 };

    for (keys, indices) |key, index| {
        const result = try execute(&arena, "match", key);

        try expect(result.valid and result.unsigned == index);
    }

    for ([_][]const u8{ "teat", "missing", "i", "screen_names" }) |key| {
        try expect(!(try execute(&arena, "match", key)).valid);
    }
}

test "minify strips external whitespace and preserves string bytes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const result = try execute(&arena, "minify", " \t { \"msg\" : \" a \\\" b \\\\ c \\n \" } \r\n");
    try equal("{\"msg\":\" a \\\" b \\\\ c \\n \"}", result.compact);
    try std.testing.expectError(error.UnexpectedEndOfInput, execute(&arena, "minify", ""));
}

test "UTF-8 rejects bad continuations, encoded surrogates and truncated sequences" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    for ([_][]const u8{ "ascii", "hello 😀" }) |text| {
        try expect((try execute(&arena, "utf8", text)).valid);
    }

    for ([_][]const u8{ "\xc2x", "\xed\xa0\x80", "\xf0\x9f\x98" }) |text| {
        try expect(!(try execute(&arena, "utf8", text)).valid);
        try std.testing.expectError(error.InvalidJson, execute(&arena, "minify", text));
    }
}

fn checkOperation(allocator: std.mem.Allocator, op: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const result = try execute(&arena, op, sample);

    if (std.mem.eql(u8, op, "minify")) {
        try equal(sample, result.compact);
    } else {
        try expect(result.valid);
    }
}

test "tape parsing and serialization, iteration and minification release allocations on OOM" {
    for ([_][]const u8{ "tape", "cursor", "minify" }) |op| {
        try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkOperation, .{op});
    }
}

test "stream reads clean NDJSON with borrowed keys and values and zero heap allocations" {
    var counting: allocation_testing.CountingAllocator = .{ .child = std.testing.allocator };
    var arena = std.heap.ArenaAllocator.init(counting.allocator());

    defer arena.deinit();

    const text =
        \\{"name":"abcdefghijklmnopq","id":18446744073709551615}
        \\{}
        \\  {"nil":null,"extra":[{"nested":[1,-1.2e+3,true,false,null]}],"flag":true}
    ;
    const out = try allocation_testing.expectZeroHeapAllocsWith(&counting, execute, .{ &arena, "stream", text });

    try expect(out.valid and out.flag);
    try expect(out.unsigned == std.math.maxInt(u64));
    try equal("abcdefghijklmnopq", out.name);
    try equal("flag", out.key);
    try expect(out.name.ptr == text[9..].ptr);
    try expect(out.key.ptr == text[text.len - 11 ..].ptr);
}

test "stream validates UTF-8, unescapes keys, simple escapes and surrogate pairs" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const text =
        \\{"na\u006de":"\"\\\/\b\f\n\r\t\uD83D\uDE00"}
    ;
    const out = try execute(&arena, "stream", text);

    try equal("name", out.key);
    try equal("\"\\/\x08\x0c\n\r\t😀", out.name);

    const utf8 = "{\"name\":\"123456789012345中文😀\",\"天气\":0}";
    const clean = try execute(&arena, "stream", utf8);

    try equal("天气", clean.key);
    try equal("123456789012345中文😀", clean.name);
    try expect(clean.name.ptr == utf8[9..].ptr);

    for ([_][]const u8{
        "{\"name\":\"\xc2x\"}", "{\"name\":\"\\t\xed\xa0\x80\"}", "{\"\xff\":1}",
        "{\"name\":\"a\nb\"}", "{\"name\":\"\\n\x01\"}", "{\"name\":\"\\q\"}",
        "{\"name\":\"1234567890123456\xf0\x9f\x98\"}",
    }) |invalid| {
        try std.testing.expectError(error.InvalidJson, execute(&arena, "stream", invalid));
    }

    try std.testing.expectError(error.InvalidUnicodeEscape, execute(&arena, "stream", "{\"name\":\"\\uD800\"}"));
    try std.testing.expectError(error.UnexpectedEndOfInput, execute(&arena, "stream", "{\"name\":\"abc"));
}

test "stream integer bounds and JSON number syntax" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const min = try execute(&arena, "stream", "{\"id\":0,\"signed\":-9223372036854775808}");
    const max = try execute(&arena, "stream", "{\"signed\":9223372036854775807,\"id\":18446744073709551615}");

    try expect(min.unsigned == 0 and min.signed == std.math.minInt(i64));
    try expect(max.unsigned == std.math.maxInt(u64) and max.signed == std.math.maxInt(i64));

    for ([_][]const u8{
        "{\"id\":18446744073709551616}", "{\"id\":100000000000000000000}",
        "{\"signed\":9223372036854775808}", "{\"signed\":-9223372036854775809}",
    }) |text| {
        try std.testing.expectError(error.IntegerOverflow, execute(&arena, "stream", text));
    }

    for ([_][]const u8{ "{\"id\":01}", "{\"signed\":-00}", "{\"signed\":- 1}" }) |text| {
        try std.testing.expectError(error.InvalidJson, execute(&arena, "stream", text));
    }

    for ([_][]const u8{ "{\"id\":-1}", "{\"id\":0.1}", "{\"signed\":1e2}", "{\"id\":2E1}" }) |text| {
        try std.testing.expectError(error.IncorrectType, execute(&arena, "stream", text));
    }
}

test "stream skips complete nested values and rejects mismatched containers and excessive depth" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const text =
        \\{"extra":[{},[],{"ignore":"[}]\"\\","list":[false,0.2e-1,null]}],"id":42,"flag":false}
    ;
    const out = try execute(&arena, "stream", text);

    try expect(out.valid and !out.flag and out.unsigned == 42);

    var nested: [259]u8 = undefined;

    @memset(nested[0..129], '[');

    nested[129] = '0';

    @memset(nested[130..], ']');

    try expect((try execute(&arena, "skip", nested[1..258])).valid);
    try expect((try execute(&arena, "skip", " [1,{}],2")).unsigned == 7);
    try std.testing.expectError(error.DepthLimitExceeded, execute(&arena, "skip", &nested));

    for ([_][]const u8{ "[1,]", "[}", "{\"a\" 0}", "[true false]", "falseX" }) |invalid| {
        try std.testing.expectError(error.UnexpectedToken, execute(&arena, "skip", invalid));
    }

    for ([_][]const u8{ "01", "1.", "-.2", "2e+", "[1e]" }) |invalid| {
        try std.testing.expectError(error.InvalidJson, execute(&arena, "skip", invalid));
    }
}

test "stream requires JSON whitespace, separators, complete literals and object keys" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const valid = try execute(&arena, "stream", " \t{ \"flag\" : true, \"nil\":null }\r\n{ }");

    try expect(valid.valid and valid.flag);

    for ([_][]const u8{ "{", "{\"id\"", "{\"id\":", "{\"nil\":nu", "{\"flag\":tru", "{\"id\":0," }) |text| {
        try std.testing.expectError(error.UnexpectedEndOfInput, execute(&arena, "stream", text));
    }

    for ([_][]const u8{ "{\"id\" 1}", "{\"flag\":true \"id\":1}", "{\"nil\":nulk}", "{\"flag\":falsex}" }) |text| {
        try std.testing.expectError(error.UnexpectedToken, execute(&arena, "stream", text));
    }

    for ([_][]const u8{ "[]", "\x0b{}", "{1:1}", "{\"nil\":false}", "{\"flag\":null}", "{\"id\":1,}" }) |text| {
        try std.testing.expectError(error.IncorrectType, execute(&arena, "stream", text));
    }
}
