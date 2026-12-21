const std = @import("std");
const zx_abi = @import("zxc_abi");

pub fn call(allocator: ((std).mem).Allocator, in: u64, io: (std).Io) error{ OutOfMemory, ReadFailed, StreamTooLong, WriteFailed, }!void {
    @setRuntimeSafety(((@import("builtin")).mode != .fast));

    const value_1: []const u8 = block_1: {
        const value_2: u64 = in;

        break :block_1 (try (@import("mod_fyrdwoha.zig")).call(allocator, value_2, io));
    };

    _ = (try (@import("mod_9lv5a7je.zig")).call(allocator, value_1, io));
    _ = (try (@import("mod_beqxbd2u.zig")).call(allocator, value_1, io));

    return;
}

