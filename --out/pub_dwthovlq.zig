const std = @import("std");
const zx_abi = @import("zxc_abi");
pub const requires_io = true;
pub const requires_process = false;
const zx_shape_0 = .{ .kind = .scalar, };
const zx_shape_1 = .{ .kind = .scalar, };
pub const input_shape = zx_shape_0;
pub const output_shape = zx_shape_1;
pub const Input = u64;
pub const Output = void;

pub fn executeIn(allocator: ((std).mem).Allocator, in: u64, io: (std).Io) error{ OutOfMemory, ReadFailed, StreamTooLong, WriteFailed, }!void {
    @setRuntimeSafety(((@import("builtin")).mode != .fast));

    return (try (@import("mod_489h10mu.zig")).call(allocator, in, io));
}

fn zxArenaAlloc(ctx: *anyopaque, len: usize, alignment: ((std).mem).Alignment, ret_addr: usize) ?[*]u8 {
    const self: *((std).heap).ArenaAllocator = @ptrCast(@alignCast(ctx));

    return ((self).allocator()).rawAlloc(len, (if ((len >= 1024)) (alignment).max((comptime (((std).mem).Alignment).fromByteUnits(64))) else alignment), ret_addr);
}

fn zxArenaResize(ctx: *anyopaque, memory: []u8, alignment: ((std).mem).Alignment, new_len: usize, ret_addr: usize) bool {
    const self: *((std).heap).ArenaAllocator = @ptrCast(@alignCast(ctx));

    return ((self).allocator()).rawResize(memory, alignment, new_len, ret_addr);
}

fn zxArenaRemap(ctx: *anyopaque, memory: []u8, alignment: ((std).mem).Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
    const self: *((std).heap).ArenaAllocator = @ptrCast(@alignCast(ctx));

    return ((self).allocator()).rawRemap(memory, alignment, new_len, ret_addr);
}

fn zxArenaFree(ctx: *anyopaque, memory: []u8, alignment: ((std).mem).Alignment, ret_addr: usize) void {
    const self: *((std).heap).ArenaAllocator = @ptrCast(@alignCast(ctx));
    ((self).allocator()).rawFree(memory, alignment, ret_addr);
}

pub fn execute(arena: *((std).heap).ArenaAllocator, in: u64, io: (std).Io) error{ OutOfMemory, ReadFailed, StreamTooLong, WriteFailed, }!void {
    return executeIn(((std).mem).Allocator{ .ptr = arena, .vtable = (&(((std).mem).Allocator).VTable{ .alloc = zxArenaAlloc, .resize = zxArenaResize, .remap = zxArenaRemap, .free = zxArenaFree, }), }, in, io);
}

