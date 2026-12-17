const std = @import("std");
const pilot = @import("pilot_program");

export fn validateUtf8(ptr: [*]const u8, len: usize) bool {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer arena.deinit();

    return pilot.execute(&arena, ptr[0..len]) catch unreachable;
}
