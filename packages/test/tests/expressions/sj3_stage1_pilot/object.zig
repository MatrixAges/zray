const std = @import("std");
const pilot = @import("pilot_program");

export fn scan(arena: *std.heap.ArenaAllocator, ptr: [*]const u8, len: usize, result: *[*]const u32) usize {
    const out = pilot.execute(arena, ptr[0..len]) catch return 0;

    result.* = out.indexes.ptr;

    return if (out.status == 0) out.indexes.len - 3 else 0;
}
