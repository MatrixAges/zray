const std = @import("std");
const zx = @import("zx");
const Builder = @import("../builder.zig");

pub fn invoke(comptime rule: type, allocator: std.mem.Allocator, input: std.meta.Child(rule.Input)) Builder.Error!@typeInfo(@TypeOf(rule.executeValue(undefined, undefined))).error_union.payload {
    return zx.columns.invoke(rule.executeValue, allocator, &input) catch |err| switch (@as(anyerror, err)) {
        error.IndexOutOfBounds, error.IntegerOverflow => return error.InvalidModule,
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };
}
