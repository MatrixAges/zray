const std = @import("std");
const SimdScanner = @import("simd").SimdScanner;

pub fn isValidUtf8(bytes: []const u8) bool {
    if (SimdScanner.isAsciiOnly(bytes)) return true;

    return std.unicode.utf8ValidateSlice(bytes);
}
