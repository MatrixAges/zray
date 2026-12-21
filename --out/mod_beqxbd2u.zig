const std = @import("std");
const zx_abi = @import("zxc_abi");

pub fn call(allocator: ((std).mem).Allocator, in: []const u8, io: (std).Io) error{ WriteFailed, }!void {
    @setRuntimeSafety(((@import("builtin")).mode != .fast));

    return (try (@import("mod_v8vlgs7j.zig")).call(allocator, in, io));
}

