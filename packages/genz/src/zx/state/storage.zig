const std = @import("std");
const Object = @import("../state.zig").Object;
const ObjectColumns = @import("objects.zig");

pub fn writable(objects: []const Object) bool {
    if (@import("genz_options").generated_analysis) return policy(objects) != .ReadOnly;
    for (objects) |object| if (object.writable) return true;

    return false;
}

pub fn reclaimable(objects: []const Object) bool {
    if (@import("genz_options").generated_analysis) return policy(objects) == .Independent;
    for (objects) |object| if (object.writable and !object.independent) return false;

    return writable(objects);
}

fn policy(objects: []const Object) std.meta.Child(@import("generated_store_lifecycle_policy").Output) {
    const entry = @import("generated_store_lifecycle_policy");
    const Input = std.meta.Child(entry.Input);
    const columns = ObjectColumns.fromRows(objects);
    const view = columns.bind(std.meta.Child(@FieldType(Input, "objects")));

    const input: Input = .{
        .objects = &view,
    };

    var buffer: [512]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    return (entry.executeIn(scratch.allocator(), &input) catch unreachable).*;
}
