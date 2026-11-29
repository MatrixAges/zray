const std = @import("std");
pub const napi = @import("napi/root.zig");

pub fn context(allocator: std.mem.Allocator, stateful: bool) std.mem.Allocator.Error![]u8 {
    return render(allocator, @import("generated_node_context"), stateful);
}

pub fn runner(allocator: std.mem.Allocator, stateful: bool) std.mem.Allocator.Error![]u8 {
    return render(allocator, @import("generated_node_runner"), stateful);
}

pub fn enqueue(allocator: std.mem.Allocator, stateful: bool) std.mem.Allocator.Error![]u8 {
    return render(allocator, @import("generated_node_enqueue"), stateful);
}

pub fn task(allocator: std.mem.Allocator, stateful: bool) std.mem.Allocator.Error![]u8 {
    return render(allocator, @import("generated_node_task"), stateful);
}

fn render(allocator: std.mem.Allocator, comptime entry: type, stateful: bool) std.mem.Allocator.Error![]u8 {
    const input: std.meta.Child(entry.Input) = .{ .stateful = stateful };

    return @import("../../render.zig").generatedChunks(allocator, entry, &input);
}
