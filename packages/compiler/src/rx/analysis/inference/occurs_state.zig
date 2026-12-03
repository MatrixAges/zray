const std = @import("std");
const Self = @This();

epoch: std.ArrayList(u32) = .empty,
visit: u32 = 0,
pub fn ensure(self: *Self, allocator: std.mem.Allocator, count: usize) std.mem.Allocator.Error!void {
    if (self.epoch.items.len >= count) return;

    const first = self.epoch.items.len;

    try self.epoch.resize(allocator, count);

    @memset(self.epoch.items[first..], 0);
}

pub fn record(self: *Self, next: u32) void {
    if (next == 0) return;
    if (next < self.visit) @memset(self.epoch.items, 0);

    self.visit = next;
}

pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
    self.epoch.deinit(allocator);

    self.* = .{};
}
