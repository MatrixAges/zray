const std = @import("std");
const program = @import("program");
const zero_copy = @import("zero_copy");

test "S4-A2a: array.slice and string.slice are zero-copy under failing_allocator" {
    var fail_arena = std.heap.ArenaAllocator.init(std.testing.failing_allocator);

    defer fail_arena.deinit();

    const arr = [_]u64{ 10, 20, 30, 40, 50 };
    const text: []const u8 = "你好世界!";

    const raw = try zero_copy.execute(&fail_arena, .{
        .arr = &arr,
        .arr_start = 1,
        .arr_end = 4,
        .text = text,
        .text_start = 3,
        .text_end = 9,
    });

    const out = if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;

    try std.testing.expectEqualSlices(u64, &.{ 20, 30, 40 }, out.arr);
    try std.testing.expectEqual(@intFromPtr(arr[1..4].ptr), @intFromPtr(out.arr.ptr));
    try std.testing.expectEqualStrings("好世", out.text);
    try std.testing.expectEqual(@intFromPtr(text[3..9].ptr), @intFromPtr(out.text.ptr));

    const empty_raw = try zero_copy.execute(&fail_arena, .{
        .arr = &arr,
        .arr_start = 2,
        .arr_end = 2,
        .text = "",
        .text_start = 0,
        .text_end = 0,
    });

    const empty = if (@typeInfo(@TypeOf(empty_raw)) == .pointer) empty_raw.* else empty_raw;

    try std.testing.expectEqual(@as(usize, 0), empty.arr.len);
    try std.testing.expectEqual(@as(usize, 0), empty.text.len);

    const end_raw = try zero_copy.execute(&fail_arena, .{
        .arr = &arr,
        .arr_start = 5,
        .arr_end = 5,
        .text = "abc",
        .text_start = 3,
        .text_end = 3,
    });

    const end_out = if (@typeInfo(@TypeOf(end_raw)) == .pointer) end_raw.* else end_raw;

    try std.testing.expectEqual(@as(usize, 0), end_out.arr.len);
    try std.testing.expectEqual(@as(usize, 0), end_out.text.len);
}

test "S4-A2a: array.slice and string.slice report IndexOutOfBounds and InvalidUtf8Boundary" {
    var fail_arena = std.heap.ArenaAllocator.init(std.testing.failing_allocator);

    defer fail_arena.deinit();

    const arr = [_]u64{ 1, 2, 3 };
    const zh: []const u8 = "你好";

    try std.testing.expectError(error.IndexOutOfBounds, zero_copy.execute(&fail_arena, .{
        .arr = &arr,
        .arr_start = 2,
        .arr_end = 1,
        .text = "abc",
        .text_start = 0,
        .text_end = 1,
    }));

    try std.testing.expectError(error.IndexOutOfBounds, zero_copy.execute(&fail_arena, .{
        .arr = &arr,
        .arr_start = 0,
        .arr_end = 4,
        .text = "abc",
        .text_start = 0,
        .text_end = 1,
    }));

    try std.testing.expectError(error.IndexOutOfBounds, zero_copy.execute(&fail_arena, .{
        .arr = &arr,
        .arr_start = 0,
        .arr_end = 1,
        .text = "abc",
        .text_start = 2,
        .text_end = 1,
    }));

    try std.testing.expectError(error.IndexOutOfBounds, zero_copy.execute(&fail_arena, .{
        .arr = &arr,
        .arr_start = 0,
        .arr_end = 1,
        .text = "abc",
        .text_start = 0,
        .text_end = 4,
    }));

    try std.testing.expectError(error.InvalidUtf8Boundary, zero_copy.execute(&fail_arena, .{
        .arr = &arr,
        .arr_start = 0,
        .arr_end = 1,
        .text = zh,
        .text_start = 1,
        .text_end = 3,
    }));

    try std.testing.expectError(error.InvalidUtf8Boundary, zero_copy.execute(&fail_arena, .{
        .arr = &arr,
        .arr_start = 0,
        .arr_end = 1,
        .text = zh,
        .text_start = 0,
        .text_end = 2,
    }));

    try std.testing.expectError(error.InvalidUtf8Boundary, zero_copy.execute(&fail_arena, .{
        .arr = &arr,
        .arr_start = 0,
        .arr_end = 1,
        .text = zh,
        .text_start = 1,
        .text_end = 1,
    }));
}

test "S4-A2a: COW alias safety across arr.slice(s, e), push, and legacy 0-arg slice" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const arr = [_]u64{ 10, 20, 30, 40 };

    const raw = try program.execute(&arena, .{
        .arr = &arr,
        .start = 1,
        .end = 3,
    });

    const out = if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;

    try std.testing.expectEqualSlices(u64, &.{ 20, 30 }, out.sub);
    try std.testing.expectEqualSlices(u64, &.{ 10, 20, 30, 40, 99 }, out.pushed);
    try std.testing.expectEqualSlices(u64, &.{ 20, 30, 77 }, out.grown);
    try std.testing.expectEqualSlices(u64, &.{ 10, 20, 30, 40 }, out.cloned);
}
