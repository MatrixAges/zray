const std = @import("std");

pub fn join(allocator: std.mem.Allocator, separator: []const u8, values: []const []const u8) std.mem.Allocator.Error![]const u8 {
    return std.mem.join(allocator, separator, values);
}

pub fn concatAll(allocator: std.mem.Allocator, parts: []const []const u8) std.mem.Allocator.Error![]const u8 {
    return std.mem.concat(allocator, u8, parts);
}

pub fn copy(allocator: std.mem.Allocator, value: []const u8) std.mem.Allocator.Error![]const u8 {
    return allocator.dupe(u8, value);
}

pub inline fn sameStorage(left: []const u8, right: []const u8) bool {
    return left.ptr == right.ptr and left.len == right.len;
}

/// Replaces a non-empty literal pattern. With no match, the result borrows the input.
pub fn replaceAll(allocator: std.mem.Allocator, value: []const u8, pattern: []const u8, replacement: []const u8) (std.mem.Allocator.Error || error{EmptyPattern})![]const u8 {
    if (pattern.len == 0) return error.EmptyPattern;
    if (std.mem.indexOf(u8, value, pattern) == null) return value;

    return std.mem.replaceOwned(u8, allocator, value, pattern, replacement);
}

pub fn copyList(allocator: std.mem.Allocator, values: []const []const u8) std.mem.Allocator.Error![]const []const u8 {
    const output = try allocator.alloc([]const u8, values.len);
    var copied: usize = 0;

    errdefer allocator.free(output);
    errdefer for (output[0..copied]) |value| allocator.free(value);

    for (values, output) |value, *item| {
        item.* = try copy(allocator, value);
        copied += 1;
    }

    return output;
}

/// Trims leading and trailing ASCII whitespace (` `, `\t`, `\n`, `\r`, `\x0b`, `\x0c`).
/// Zero-copy and UTF-8-boundary safe because ASCII bytes (< 0x80) never occur inside multi-byte UTF-8 sequences.
pub inline fn trim(value: []const u8) []const u8 {
    return std.mem.trim(u8, value, &std.ascii.whitespace);
}

pub inline fn trimStart(value: []const u8) []const u8 {
    return std.mem.trimStart(u8, value, &std.ascii.whitespace);
}

pub inline fn trimEnd(value: []const u8) []const u8 {
    return std.mem.trimEnd(u8, value, &std.ascii.whitespace);
}

pub inline fn startsWith(value: []const u8, prefix: []const u8) bool {
    return std.mem.startsWith(u8, value, prefix);
}

pub inline fn endsWith(value: []const u8, suffix: []const u8) bool {
    return std.mem.endsWith(u8, value, suffix);
}

pub inline fn indexOf(value: []const u8, needle: []const u8) ?u64 {
    return if (std.mem.indexOf(u8, value, needle)) |index| @intCast(index) else null;
}

/// Splits `value` on a non-empty literal `separator`. Every returned slice borrows directly from `value`.
pub fn split(allocator: std.mem.Allocator, value: []const u8, separator: []const u8) (std.mem.Allocator.Error || error{EmptyPattern})![]const []const u8 {
    if (separator.len == 0) return error.EmptyPattern;

    var counter = std.mem.splitSequence(u8, value, separator);
    var count: usize = 0;

    while (counter.next() != null) count += 1;

    const output = try allocator.alloc([]const u8, count);
    var iterator = std.mem.splitSequence(u8, value, separator);
    var index: usize = 0;

    while (iterator.next()) |segment| : (index += 1) {
        output[index] = segment;
    }

    return output;
}

/// Splits `value` on `\n` and strips a trailing `\r` from `\r\n` endings.
/// Every returned slice borrows directly from `value`.
pub fn lines(allocator: std.mem.Allocator, value: []const u8) std.mem.Allocator.Error![]const []const u8 {
    var count: usize = 1;

    for (value) |byte| {
        if (byte == '\n') count += 1;
    }

    const output = try allocator.alloc([]const u8, count);
    var iterator = std.mem.splitScalar(u8, value, '\n');
    var index: usize = 0;

    while (iterator.next()) |segment| : (index += 1) {
        output[index] = if (segment.len > 0 and segment[segment.len - 1] == '\r')
            segment[0 .. segment.len - 1]

        else
            segment;
    }

    return output;
}
