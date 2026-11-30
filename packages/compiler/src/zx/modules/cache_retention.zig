const std = @import("std");
const generated = @import("parser_options").generated_parser;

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
        if (comptime !generated) {
            self.published = self.current;
            self.current += 1;

            return;
        }

        const rule = @import("generated_cache_retention_publish");
        var empty = std.heap.FixedBufferAllocator.init(&.{});
        const result = rule.executeValue(empty.allocator(), self.current) catch unreachable;

        self.* = .{ .current = result.current, .published = result.published };
    }
};
