const std = @import("std");
const ir = @import("zx").ir;
const Self = @This();

values: std.ArrayList(u64) = .empty,
backing: ?std.mem.Allocator = null,
pub const empty: Self = .{};

pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
    self.values.deinit(self.backing orelse allocator);
}

pub fn increment(self: *Self, allocator: std.mem.Allocator, key: ir.ExprId) std.mem.Allocator.Error!void {
    const index = @backingInt(key);

    if (index >= self.values.items.len) {
        const len = std.math.add(usize, index, 1) catch return error.OutOfMemory;

        try self.values.appendNTimes(self.backing orelse allocator, 0, len - self.values.items.len);
    }

    const count = &self.values.items[index];

    if (count.* == std.math.maxInt(usize)) return error.OutOfMemory;

    count.* += 1;
}

pub fn get(self: *const Self, key: ir.ExprId) ?usize {
    const index = @backingInt(key);

    if (index >= self.values.items.len) return null;

    const count = self.values.items[index];

    return if (count == 0) null else @intCast(count);
}
