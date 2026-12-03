const std = @import("std");
pub const compiler = bytes(std.meta.Child(@import("generated_compiler_facade").Output)) + 512;
pub const execution = bytes(std.meta.Child(@import("generated_execution_compiler_facade").Output)) + 512;

pub fn bytes(comptime T: type) usize {
    return @sizeOf(T) + @alignOf(T) - 1;
}
