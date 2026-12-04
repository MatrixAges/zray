const std = @import("std");
const builtin = @import("builtin");
pub const marker = "ZXCM";
pub const alignment = 8;

pub const architecture: u32 = (@as(u32, @sizeOf(usize)) << 8) | switch (builtin.cpu.arch.endian()) {
    .little => 1,
    .big => 2,
};

pub const Error = std.mem.Allocator.Error || error{InvalidCache};
pub const EncodeError = std.mem.Allocator.Error;

pub fn column(comptime T: type) bool {
    return @sizeOf(T) != 0 and @alignOf(T) <= alignment and switch (@typeInfo(T)) {
        .int, .@"enum", .bool, .float => true,
        else => false,
    };
}

pub fn byteColumn(comptime T: type, comptime name: []const u8) bool {
    return @FieldType(T, name) == []const u8 and std.mem.eql(u8, name, "kinds");
}

pub fn enumStorage(comptime T: type) type {
    const backing = @typeInfo(T).@"enum".tag_type;

    return @Int(@typeInfo(backing).int.signedness, @sizeOf(T) * 8);
}
