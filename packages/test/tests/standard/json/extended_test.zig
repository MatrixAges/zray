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
