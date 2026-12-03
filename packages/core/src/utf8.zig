const std = @import("std");

pub fn isValidUtf8(bytes: []const u8) bool {
    const chunk_len = 32;
    var remaining = bytes;

    while (remaining.len >= chunk_len) : (remaining = remaining[chunk_len..]) {
        const chunk: @Vector(chunk_len, u8) = remaining[0..chunk_len].*;

        if ((@reduce(.Max, chunk) & 0x80) != 0) return std.unicode.utf8ValidateSlice(remaining);
    }

    for (remaining, 0..) |byte, index| {
        if ((byte & 0x80) != 0) return std.unicode.utf8ValidateSlice(remaining[index..]);
    }

    return true;
}
