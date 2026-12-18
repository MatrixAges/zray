const std = @import("std");
const testing = std.testing;
const ops = @import("ops_program");

fn check(allocator: std.mem.Allocator) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const input: []const u8 = "水🌊";
    const output = try ops.execute(&arena, input);

    try testing.expectEqualStrings(input, output.text);
    try testing.expect(input.ptr == output.text.ptr);
    try testing.expectEqualSlices(u8, "[水🌊]", output.bytes);
    try testing.expectEqualSlices(u8, "0123456789abcdef", output.vec_bytes);
    try testing.expectEqual(input.len, output.filled.len);

    for (input, output.filled) |byte, value| {
        try testing.expectEqual(@as(u32, byte) + 42, value);
    }
}

test "append, truncate, update a filled list and borrow validated bytes" {
    try testing.checkAllAllocationFailures(testing.allocator, check, .{});
}

test "zero-length fill and empty slice append" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    const output = try ops.execute(&arena, "");

    try testing.expectEqualStrings("[]", output.bytes);
    try testing.expectEqual(0, output.filled.len);
}
