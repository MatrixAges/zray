const std = @import("std");
const builtin = @import("builtin");
pub const marker = "ZXCM";

pub const architecture: u32 = (@as(u32, @sizeOf(usize)) << 8) | switch (builtin.cpu.arch.endian()) {
    .little => 1,
    .big => 2,
};

pub const alignment = 8;

pub const Header = extern struct {
    magic: [4]u8 = marker.*,
    ir_version: u32,
    endian_and_arch: u32 = architecture,
    section_count: u32,
    payload_bytes: u64,
    compiler_digest: [32]u8,
    context_digest: [32]u8,
    body_checksum: u64,
};

pub const SectionEntry = extern struct {
    byte_offset: u64,
    byte_len: u64,
};

pub const initial_sections = 3;
pub const Error = std.mem.Allocator.Error || error{InvalidCache};
pub const EncodeError = std.mem.Allocator.Error;

pub fn aligned(offset: usize) usize {
    return std.mem.alignForward(usize, offset, alignment);
}

pub fn column(comptime T: type) bool {
    return @sizeOf(T) != 0 and @alignOf(T) <= alignment and switch (@typeInfo(T)) {
        .int, .@"enum", .bool, .float => true,
        else => false,
    };
}

pub fn byteColumn(comptime T: type, comptime name: []const u8) bool {
    // Type and nominal-origin kind columns share their Zig slice type with strings.
    return @FieldType(T, name) == []const u8 and std.mem.eql(u8, name, "kinds");
}

pub fn enumStorage(comptime T: type) type {
    const backing = @typeInfo(T).@"enum".tag_type;

    return @Int(@typeInfo(backing).int.signedness, @sizeOf(T) * 8);
}
