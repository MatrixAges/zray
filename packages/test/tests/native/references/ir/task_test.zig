const std = @import("std");
const f = @import("fixture.zig");
const task = @import("task.zig");

fn rejected(mode: task.Mode) !void {
    const allocator = std.testing.allocator;
    var result = try task.analyze(allocator, mode);

    defer result.deinit();

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const program = try task.apply(arena.allocator(), result.value.ir, mode);

    try f.rejected(allocator, program);
}

test "independent task IR permits scalar results and captures beside unused native references" {
    const allocator = std.testing.allocator;

    for ([_]task.Mode{ .result, .capture }) |mode| {
        var result = try task.analyze(allocator, mode);

        result.deinit();
    }
}

test "independent task IR rejects an optional native reference result without captures" {
    try rejected(.result);
}

test "independent task IR rejects a native reference list capture with scalar result" {
    try rejected(.capture);
}
