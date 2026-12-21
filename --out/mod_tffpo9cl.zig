const std = @import("std");
const zx_abi = @import("zxc_abi");
const zx_native = @import("zxc_standard");

pub fn call(allocator: ((std).mem).Allocator, in: u64, io: (std).Io) error{ Canceled, InputOutput, OutOfMemory, ReadFailed, StreamTooLong, Timeout, Unexpected, }![]const u8 {
    const native_result = (try (((zx_native).sys).io).readStdin(allocator, io, in));

    return native_result;
}

