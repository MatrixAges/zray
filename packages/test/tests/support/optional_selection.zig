const std = @import("std");

pub fn check(comptime program: type, input: program.Input, expected: union(enum) { value: program.Output, failure: anyerror }) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const left = input.left orelse input.fallback;
    const right = input.right orelse input.fallback;
    const fallback = input.fallback;

    const actual_input: program.Input = .{
        .left = if (input.left != null) left else null,
        .right = if (input.right != null) right else null,
        .fallback = fallback,
    };

    const actual = try program.execute(&arena, actual_input);
    const selected = if (actual_input.left) |value| value else if (actual_input.right) |value| value else actual_input.fallback;

    try std.testing.expectEqualDeep(selected, actual);
    try std.testing.expectEqualDeep(expected.value, actual);
    try std.testing.expectEqualDeep(input.left orelse input.fallback, left);
    try std.testing.expectEqualDeep(input.right orelse input.fallback, right);
    try std.testing.expectEqualDeep(input.fallback, fallback);
}
