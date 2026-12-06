const std = @import("std");
const zx = @import("zx");
pub const compiler = bytes(zx.facade.DerefOne(@import("generated_compiler_facade").Output)) + 512;
pub const execution = bytes(zx.facade.DerefOne(@import("generated_execution_compiler_facade").Output)) + 512;

pub fn bytes(comptime T: type) usize {
    return @sizeOf(T) + @alignOf(T) - 1;
}
