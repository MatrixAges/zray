const std = @import("std");
const Allocator = std.mem.Allocator;
const hex_digits = "0123456789abcdef";

pub fn randomBytes(allocator: Allocator, io: std.Io, length: u64) Allocator.Error![]const u8 {
    const size = std.math.cast(usize, length) orelse return error.OutOfMemory;
    const output = try allocator.alloc(u8, size);

    errdefer allocator.free(output);
    io.random(output);

    return output;
}

pub fn randomUuidV4(allocator: Allocator, io: std.Io) Allocator.Error![]const u8 {
    var bytes: [16]u8 = undefined;

    io.random(&bytes);

    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    const output = try allocator.alloc(u8, 36);
    var out_index: usize = 0;

    for (bytes, 0..) |byte, index| {
        if (index == 4 or index == 6 or index == 8 or index == 10) {
            output[out_index] = '-';
            out_index += 1;
        }

        output[out_index] = hex_digits[byte >> 4];
        output[out_index + 1] = hex_digits[byte & 0x0f];
        out_index += 2;
    }

    return output;
}
