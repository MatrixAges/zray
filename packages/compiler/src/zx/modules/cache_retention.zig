const std = @import("std");
const zx = @import("zx");

pub const Retention = struct {
    keep_on_publish: bool,
    keep_on_abort: bool,
    pub fn keep(self: Retention, published: bool) bool {
        return if (published) self.keep_on_publish else self.keep_on_abort;
    }
};

/// A zero mark means a version cannot be borrowed. Publishing pins all active versions marked by this request or earlier.
pub const Clock = struct {
    current: u64 = 1,
    published: u64 = 0,
    pub fn classify(self: Clock, mark: u64) Retention {
        return .{ .keep_on_publish = mark != 0, .keep_on_abort = mark != 0 and mark <= self.published };
    }
    pub fn publish(self: *Clock) void {
        const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "CacheRetentionPublish", "cache_retention_publish");
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const result = rule.executeIn(scratch.allocator(), self.current) catch unreachable;

        self.* = .{ .current = result.current, .published = result.published };
    }
};
