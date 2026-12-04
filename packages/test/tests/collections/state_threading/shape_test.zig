const std = @import("std");
const compiler = @import("compiler");
const generated_loop = @import("generated_loop");

fn countOccurrences(haystack: []const u8, needle: []const u8) usize {
    var count: usize = 0;
    var index: usize = 0;

    while (std.mem.indexOfPos(u8, haystack, index, needle)) |found| {
        count += 1;
        index = found + needle.len;
    }

    return count;
}

test "genz emits cross-call _thread state threading with zero struct shallow copies" {
    const allocator = std.testing.allocator;

    var analysis = try compiler.project.analyze(allocator, &.{
        .{ .path = "main.zx", .source = @embedFile("fixtures/main.zx") },
        .{ .path = "model.zx", .source = @embedFile("fixtures/model.zx") },
        .{ .path = "spread_step.zx", .source = @embedFile("fixtures/spread_step.zx") },
        .{ .path = "literal_step.zx", .source = @embedFile("fixtures/literal_step.zx") },
    }, .{
        .entry = "main.zx",
        .root_dir = "/project",
    });

    defer analysis.deinit();

    try std.testing.expect(analysis.value == .ir);
    try std.testing.expect(try compiler.validateIr(allocator, analysis.value.ir) == null);

    const bundle = try compiler.zig.emitBundle(allocator, analysis.value.ir);

    defer bundle.deinit(allocator);

    var parsed = try generated_loop.parse(allocator, bundle.source);

    defer parsed.deinit();

    const entry = parsed.entrySource();
    const thread_calls = countOccurrences(entry, "_thread(allocator, (&state_");

    try std.testing.expectEqual(@as(usize, 3), thread_calls);

    const fn1_start = std.mem.indexOf(u8, bundle.source, "fn function_1_thread(") orelse return error.MissingThreadFunction;
    const fn0_start = std.mem.indexOfPos(u8, bundle.source, fn1_start, "fn function_0_value(") orelse bundle.source.len;
    const threaded = bundle.source[fn1_start..fn0_start];

    try std.testing.expect(std.mem.indexOf(u8, threaded, "zxReserve(") == null);
    try std.testing.expect(std.mem.indexOf(u8, threaded, "zxReserveExclusive(") == null);
    try std.testing.expect(std.mem.indexOf(u8, entry, "_value(allocator,") != null);
    try std.testing.expect(std.mem.indexOf(u8, parsed.body(), "_value(") == null);
    try std.testing.expect(std.mem.indexOf(u8, bundle.source, "var updated_") == null);
}
