const std = @import("std");
const testing = std.testing;
const allocations = @import("allocation_testing");
const workflow = @import("workflow");
const borrowed = @import("borrowed");

const Mode = enum(u64) {
    direct,
    rethrow,
    mapped,
    validate,
    advance,
    loop_guard,
    loop_try_narrow,
    walk_guard,
    try_loop_walk,
    expr_throw,
    capacity_guard,
};

fn check(allocator: std.mem.Allocator, mode: Mode, value: u64, expected: anyerror!u64) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const actual: anyerror!u64 = workflow.execute(&arena, .{ .mode = @backingInt(mode), .value = value });

    if (expected) |result| {
        try testing.expectEqual(result, try actual);
    } else |err| {
        if (actual) |_| return error.ExpectedThrow else |failure| {
            if (failure == error.OutOfMemory) return error.OutOfMemory;
            try testing.expectEqual(err, failure);
        }
    }
}

fn run(mode: Mode, value: u64, expected: anyerror!u64) !void {
    try allocations.checkAllAllocationFailures(testing.allocator, check, .{ mode, value, expected });
}

test "RX preserves both imported errors through implicit propagation and explicit rethrow" {
    for ([_]Mode{ .direct, .rethrow }) |mode| {
        try run(mode, 0, error.Empty);
        try run(mode, 4, 5);
        try run(mode, 5, error.TooLarge);
    }
}

test "mapping replaces either captured error and preserves the success value" {
    try run(.mapped, 0, error.MappedFailure);
    try run(.mapped, 2, 3);
    try run(.mapped, 5, error.MappedFailure);
}

test "void switch exits the caller only on failure" {
    try run(.validate, 0, error.Empty);
    try run(.validate, 3, 3);
    try run(.validate, 5, error.TooLarge);
    try run(.validate, 6, error.InvalidInput);
}

test "loop propagates helper errors and checks the final state after completion" {
    try run(.advance, 1, 1);
    try run(.advance, 3, 3);
    try run(.advance, 4, error.InvalidInput);
    try run(.advance, 5, 5);
    try run(.advance, 6, error.TooLarge);
}

fn borrow(allocator: std.mem.Allocator) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var bytes = "input".*;
    const input: []const u8 = bytes[1..4];
    const output = try borrowed.execute(&arena, input);

    try testing.expectEqualStrings(input, output);
    try testing.expect(input.ptr == output.ptr);
    try testing.expectEqual(@as(usize, 0), arena.queryCapacity());
    try testing.expectError(error.InvalidInput, borrowed.execute(&arena, ""));
}

test "string success aliases the input slice without allocation and empty input throws" {
    try allocations.checkAllAllocationFailures(testing.allocator, borrow, .{});
}

test "loop guard throw and try narrowing inside loop next execute with zero leaks" {
    try run(.loop_guard, 0, 0);
    try run(.loop_guard, 3, 3);
    try run(.loop_guard, 4, error.InvalidInput);
    try run(.loop_try_narrow, 0, 1);
    try run(.loop_try_narrow, 2, 3);
    try run(.loop_try_narrow, 4, 5);
    try run(.loop_try_narrow, 5, error.TooLarge);
}

test "walk step guard throw and try loop/walk capture execute with zero leaks" {
    try run(.walk_guard, 0, error.Empty);
    try run(.walk_guard, 1, 1);
    try run(.walk_guard, 3, 6);
    try run(.walk_guard, 5, error.TooLarge);
    try run(.try_loop_walk, 0, 100);
    try run(.try_loop_walk, 2, 6);
    try run(.try_loop_walk, 5, 200);
}

test "expression-level throw in match, conditional, and coalesce executes cleanly" {
    try run(.expr_throw, 0, error.Empty);
    try run(.expr_throw, 1, error.InvalidInput);
    try run(.expr_throw, 2, error.InvalidInput);
    try run(.expr_throw, 3, error.TooLarge);
    try run(.expr_throw, 4, error.Missing);
    try run(.expr_throw, 7, 7);
}

test "Array.withCapacity + appendAssumeCapacity alongside loop throw has zero leaks" {
    try run(.capacity_guard, 0, 0);
    try run(.capacity_guard, 3, 3);
    try run(.capacity_guard, 5, error.InvalidInput);
}
