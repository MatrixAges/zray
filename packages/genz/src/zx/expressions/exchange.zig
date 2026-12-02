const std = @import("std");
const Lower = @import("../lower.zig");
const failure = @import("../construction/publication.zig").failure;

pub fn run(comptime entry: type, self: *Lower, allocator: std.mem.Allocator, input: *std.meta.Child(entry.Input), initial: ?entry.Output) Lower.Error!entry.Output {
    var output = initial orelse entry.executeIn(allocator, input) catch |err| return failure(err);

    while (output.work) |work| {
        const id: @import("zx").ir.ExprId = @fromBackingInt(work.child);
        const layout = if (@hasField(std.meta.Child(@TypeOf(work)), "layout")) work.layout else false;
        const value = if (layout) try @import("evaluate.zig").value(self, id) else try self.expr(id);
        input.receipt = &.{ .work = work, .value = @backingInt(value) };
        output = entry.executeIn(allocator, input) catch |err| return failure(err);
    }

    return output;
}
