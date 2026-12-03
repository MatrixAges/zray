const std = @import("std");

pub fn SpanPool(comptime T: type) type {
    return struct {
        const Self = @This();
        const slab_len = 1024;
        cursor: usize = 0,
        slab: []T = &.{},
        pub fn copy(self: *Self, allocator: std.mem.Allocator, values: []const T) std.mem.Allocator.Error![]const T {
            if (values.len == 0) return &.{};
            if (values.len > slab_len) return allocator.dupe(T, values);

            if (self.slab.len - self.cursor < values.len) {
                self.slab = try allocator.alloc(T, slab_len);
                self.cursor = 0;
            }

            const dest = self.slab[self.cursor..][0..values.len];

            @memcpy(dest, values);

            self.cursor += values.len;

            return dest;
        }
    };
}
