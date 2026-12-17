const std = @import("std");
const testing = std.testing;
const pilot = @import("pilot_program");
const reference = @import("reference");
const Indexer = reference.Indexer(.{ .force_scalar = @import("builtin").zig_backend != .stage2_llvm });

fn compare(data: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    const expected = try arena.allocator().alloc(u32, data.len + 64);
    const output = try pilot.execute(&arena, data);

    errdefer std.debug.print("length={d} bytes={x}\n", .{ data.len, data });

    const count = Indexer.indexUnpadded(data, expected.ptr) catch |err| {
        const status: u8 = switch (err) {
            error.UnescapedChars => 1,
            error.Empty => 2,
            error.InvalidUtf8 => 3,
            error.UnclosedString => 4,
        };

        return testing.expectEqual(status, output.status);
    };

    try testing.expectEqual(0, output.status);
    try testing.expectEqualSlices(u32, expected[0 .. count + 3], output.indexes);
}

test "structural indexes including sentinels and error precedence" {
    for ([_][]const u8{
        "",         "   \t\r\n",    "false",
        "[1,{\"key\":\"水🌊\"}]",
        "\"\\\"\"", "\"\n",         "\"\xff",
        "\xff",     "\"unfinished", "\"\x01\xff\"",
    }) |data| try compare(data);
}

test "every tail length, escaped quotes, multibyte text and runs crossing blocks" {
    var data: [192]u8 = undefined;

    for (0..65) |offset| {
        for ([_][]const u8{ "\"a\\\"b\",0", "\"\\\\\",[]", "\"🌊\"", "true false", "\"\xed\xa0\x80\"", "\"\t\"" }) |fragment| {
            @memset(&data, ' ');
            @memcpy(data[offset..][0..fragment.len], fragment);

            try compare(&data);
            for (0..fragment.len + 1) |n| try compare(data[0 .. offset + n]);
        }
    }
}

test "dense input uses one arena allocation with no backing resize" {
    var counter = testing.FailingAllocator.init(testing.allocator, .{});
    var arena = std.heap.ArenaAllocator.init(counter.allocator());

    defer arena.deinit();

    const data: []const u8 = &@as([16384]u8, @splat(44));
    const output = try pilot.execute(&arena, data);

    try testing.expectEqual(0, output.status);
    try testing.expectEqual(data.len + 3, output.indexes.len);
    try testing.expectEqual(1, counter.allocations);
    try testing.expectEqual(0, counter.resize_index);
    for (output.indexes[0..data.len], 0..) |index, expected| try testing.expectEqual(expected, index);
}
