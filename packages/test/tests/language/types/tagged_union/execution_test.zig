const std = @import("std");
const program = @import("program");

fn runCase(
    input: struct { mode: u8, scalar: u64, left: u32, right: u32, use_mul: bool, line: u32, code: u32 },
    expected: struct { value: u64, wildcard_score: u64, kind_score: u32, nested_value: u64 },
) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const raw = try program.execute(&arena, &.{
        .mode = input.mode,
        .scalar = input.scalar,
        .left = input.left,
        .right = input.right,
        .use_mul = input.use_mul,
        .line = input.line,
        .code = input.code,
    });

    const out = if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;

    try std.testing.expectEqual(expected.value, out.value);
    try std.testing.expectEqual(expected.wildcard_score, out.wildcard_score);
    try std.testing.expectEqual(expected.kind_score, out.kind_score);
    try std.testing.expectEqual(expected.nested_value, out.nested_value);
}

test "tagged union executes unit variant and fallback match arm" {
    try runCase(
        .{ .mode = 0, .scalar = 42, .left = 3, .right = 7, .use_mul = false, .line = 1, .code = 2 },
        .{ .value = 0, .wildcard_score = 99, .kind_score = 10, .nested_value = 5 },
    );
}

test "tagged union executes scalar payload variant and payload wildcard capture" {
    try runCase(
        .{ .mode = 1, .scalar = 42, .left = 3, .right = 7, .use_mul = true, .line = 1, .code = 2 },
        .{ .value = 42, .wildcard_score = 7, .kind_score = 20, .nested_value = 47 },
    );
}

test "tagged union executes inline object payload variant with nested flat enum" {
    try runCase(
        .{ .mode = 2, .scalar = 11, .left = 6, .right = 7, .use_mul = true, .line = 1, .code = 2 },
        .{ .value = 42, .wildcard_score = 99, .kind_score = 20, .nested_value = 16 },
    );
}

test "tagged union executes nominal struct payload variant" {
    try runCase(
        .{ .mode = 3, .scalar = 9, .left = 2, .right = 5, .use_mul = false, .line = 12, .code = 404 },
        .{ .value = 12404, .wildcard_score = 404, .kind_score = 10, .nested_value = 14 },
    );
}
