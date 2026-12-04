const std = @import("std");
const Self = @This();

allocator: std.mem.Allocator,
nodes: *@import("node/storage.zig"),
pub fn init(allocator: std.mem.Allocator) std.mem.Allocator.Error!Self {
    const nodes = try allocator.create(@import("node/storage.zig"));
    nodes.* = .init(allocator);

    return .{ .allocator = allocator, .nodes = nodes };
}

pub fn statementSequence(self: Self, scratch: std.mem.Allocator) @import("node/blocks.zig").Sequence {
    return .{ .storage = self.nodes, .scratch = scratch };
}
