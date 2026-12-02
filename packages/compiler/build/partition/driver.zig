const std = @import("std");
const entry = @import("partition_rules").partition_objects;

pub const Input = entry.Input;

pub fn execute(allocator: std.mem.Allocator, io: std.Io, input: Input) !bool {
    return entry.executeIn(allocator, input, io);
}
