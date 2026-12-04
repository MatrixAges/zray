const std = @import("std");
const Plan = @import("../flow.zig");
const Parsed = @import("../../expression.zig").ParsedAttribute;

pub fn Resources(comptime Work: type, comptime Bindings: type, comptime Subject: type, comptime Labels: type) type {
    return struct {
        work: *Work,
        memory: std.mem.Allocator,
        selections: std.ArrayList(struct { parsed: Parsed, subject: Subject, labels: Labels }) = .empty,
        parallels: std.ArrayList(Bindings) = .empty,
        pub fn release(self: *@This(), region: Plan.Region) void {
            if (region == .Selection) {
                var selection = self.selections.pop().?;

                if (Labels != void) selection.labels.deinit();

                selection.parsed.deinit();
            } else if (region == .Parallel) {
                var bindings = self.parallels.pop().?;

                bindings.deinit(self.memory);
            }
        }
        pub fn deinit(self: *@This()) void {
            while (self.selections.items.len != 0) self.release(.Selection);
            while (self.parallels.items.len != 0) self.release(.Parallel);

            self.selections.deinit(self.memory);
            self.parallels.deinit(self.memory);
        }
        pub fn outputs(self: *@This(), local: *Bindings, parallel: bool) *Bindings {
            return if (parallel) &self.parallels.items[self.parallels.items.len - 1] else local;
        }
    };
}
