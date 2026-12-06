const std = @import("std");

pub fn Value(comptime T: type) type {
    return if (isSinglePointer(T)) std.meta.Child(T) else T;
}

pub fn box(comptime T: type, allocator: std.mem.Allocator, item: Value(T)) std.mem.Allocator.Error!T {
    if (comptime isSinglePointer(T)) {
        const ptr = try allocator.create(std.meta.Child(T));

        ptr.* = item;

        return ptr;
    }

    return item;
}

pub fn free(comptime T: type, allocator: std.mem.Allocator, item: T) void {
    if (comptime isSinglePointer(T)) {
        allocator.destroy(item);
    }
}

fn isSinglePointer(comptime T: type) bool {
    return @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one;
}
