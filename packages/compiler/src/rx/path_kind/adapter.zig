const std = @import("std");
const generated = @import("generated_path_kind");
const Kind = @FieldType(@typeInfo(generated.Input).pointer.child, "kind");

pub fn check(path: []const u8, suffix: []const u8, kind: Kind) bool {
    var empty = std.heap.FixedBufferAllocator.init(&.{});

    return generated.executeValue(empty.allocator(), &.{ .path = path, .suffix = suffix, .kind = kind }) catch unreachable;
}
