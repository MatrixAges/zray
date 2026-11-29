const std = @import("std");
const allocation_testing = @import("allocation_testing");
const f = @import("fixture.zig");

fn emptySummary(allocator: std.mem.Allocator, program: f.ir.Program) !void {
    const result = try f.checks.functions(allocator, program);

    defer allocator.free(result);

    try std.testing.expectEqual(@as(usize, 0), result.len);
}

fn missingTask(allocator: std.mem.Allocator, program: f.ir.Program) !void {
    try std.testing.expect(!try f.checks.tasks.callSafe(allocator, program.functions, @fromBackingInt(std.math.maxInt(u32))));
}

fn emptyFailures(operation: anytype) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const program = try f.program(arena.allocator(), &.{}, .none);

    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, operation, .{program});
}

test "generated empty function summaries clean up every allocation failure" {
    try emptyFailures(emptySummary);
}

test "generated literal program purity cleans up every allocation failure" {
    try emptyFailures(pure);
}

test "generated missing task targets clean up every allocation failure" {
    try emptyFailures(missingTask);
}

test "generated effects retain owned summaries after all input columns are released" {
    const result = block: {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

        defer arena.deinit();

        const program = try f.program(arena.allocator(), &.{ .{}, .{ .native = true, .concurrent = true }, .{} }, .none);

        break :block try f.checks.functions(std.testing.allocator, program);
    };

    defer std.testing.allocator.free(result);

    try std.testing.expectEqualSlices(bool, &.{ true, false, true }, result);
}

test "generated effect summaries stay independent across repeated calls" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const pure_program = try f.program(arena.allocator(), &.{.{}}, .none);
    const impure_program = try f.program(arena.allocator(), &.{.{ .native = true }}, .none);
    const first = try f.checks.functions(std.testing.allocator, pure_program);

    defer std.testing.allocator.free(first);

    const second = try f.checks.functions(std.testing.allocator, impure_program);

    defer std.testing.allocator.free(second);

    try std.testing.expectEqualSlices(bool, &.{true}, first);
    try std.testing.expectEqualSlices(bool, &.{false}, second);
}

fn summarize(allocator: std.mem.Allocator, program: f.ir.Program) !void {
    const result = try f.checks.functions(allocator, program);

    defer allocator.free(result);

    try std.testing.expectEqualSlices(bool, &.{ true, true, true }, result);
}

fn pure(allocator: std.mem.Allocator, program: f.ir.Program) !void {
    try std.testing.expect(try f.checks.validate.programPure(allocator, program));
}

fn task(allocator: std.mem.Allocator, program: f.ir.Program) !void {
    try std.testing.expect(try f.checks.tasks.callSafe(allocator, program.functions, @fromBackingInt(2)));
}

fn failures(operation: anytype) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const program = try f.program(arena.allocator(), &.{ .{}, .{ .effect = .{ .call = .{ .target = 0 } } }, .{ .effect = .{ .call = .{ .target = 1 } } } }, .{ .call = .{ .target = 2 } });

    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, operation, .{program});
}

test "generated function summaries clean up every allocation failure" {
    try failures(summarize);
}

test "generated program purity propagates and cleans up every allocation failure" {
    try failures(pure);
}

test "generated task call summaries propagate and clean up every allocation failure" {
    try failures(task);
}

test "generated program purity rejects Store capabilities before allocating summaries" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    var program = try f.program(arena.allocator(), &.{.{}}, .none);
    program.stores = try f.stores(arena.allocator(), true);

    var storage: [0]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&storage);

    try std.testing.expect(!try f.checks.validate.programPure(fixed.allocator(), program));
}
