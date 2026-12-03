const std = @import("std");
const frontend = @import("compiler");

fn parseWithAllocator(allocator: std.mem.Allocator) !void {
    var parsed = try frontend.parse(allocator, "export type Input = u64\n export type Output = u64\n export default function (in: Input): Output { const value: u64 = in + 1\n return value }", "allocation.zx");

    defer parsed.deinit();

    try std.testing.expect(parsed.value == .parsed);
}

test "grammar: parser frees its arena at every allocation failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, parseWithAllocator, .{});
}
