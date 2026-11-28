const std = @import("std");
const ir = @import("zx").ir;

pub fn pendingType(comptime Pending: type) bool {
    return @hasField(std.meta.Child(Pending), "reserve_functions");
}

pub fn commit(storage: *ir.FunctionStorage, allocator: std.mem.Allocator, pending: anytype) std.mem.Allocator.Error!void {
    if (pending.reserve_functions) |count| {
        try storage.reserve(allocator, @intCast(count));
    }

    if (pending.function_body) |body| storage.publishBody(body);
}
