const std = @import("std");
const allocation_testing = @import("allocation_testing");
const query = @import("standard").querystring;
const Operation = enum { escape, unescape, parse, parse_with, stringify, stringify_with };
const Invalid = enum { escape, key, value };

test "querystring escape releases allocations at every failure point" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkSuccess, .{Operation.escape});
}

test "querystring unescape replaces invalid UTF8 and releases allocations" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkSuccess, .{Operation.unescape});
}

test "querystring parse releases all partially built entries" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkSuccess, .{Operation.parse});
}

test "querystring parseWith releases all partially built entries" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkSuccess, .{Operation.parse_with});
}

test "querystring stringify releases temporary encoded fields" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkSuccess, .{Operation.stringify});
}

test "querystring stringifyWith releases temporary encoded fields" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkSuccess, .{Operation.stringify_with});
}

test "querystring escape rejects invalid UTF8" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkInvalid, .{Invalid.escape});
}

test "querystring stringify rejects invalid key after prior output" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkInvalid, .{Invalid.key});
}

test "querystring stringify rejects invalid value after key allocation" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkInvalid, .{Invalid.value});
}

fn freeIfOwned(allocator: std.mem.Allocator, slice: []const u8, source: []const u8) void {
    if (slice.len == 0) return;

    if (source.len != 0) {
        const slice_addr = @intFromPtr(slice.ptr);
        const source_addr = @intFromPtr(source.ptr);

        if (slice_addr >= source_addr and slice_addr < source_addr + source.len) return;
    }

    allocator.free(slice);
}

fn checkSuccess(allocator: std.mem.Allocator, operation: Operation) !void {
    if (operation == .parse or operation == .parse_with) {
        const raw = if (operation == .parse) "a=one&a=%E4%B8%AD&=value" else "a:one;a:%E4%B8%AD;:value";

        const output = if (operation == .parse)
            try query.parse(allocator, raw)
        else
            try query.parseWith(allocator, &.{ .query = raw, .separator = ";", .assignment = ":", .max_keys = 0 });

        defer {
            for (output) |entry| {
                freeIfOwned(allocator, entry.key, raw);
                freeIfOwned(allocator, entry.value, raw);
                allocator.destroy(entry);
            }

            allocator.free(output);
        }

        try std.testing.expectEqual(@as(usize, 3), output.len);

        for (output, [_][]const u8{ "a", "a", "" }, [_][]const u8{ "one", "中", "value" }) |entry, key, value| {
            try std.testing.expectEqualStrings(key, entry.key);
            try std.testing.expectEqualStrings(value, entry.value);
        }

        return;
    }

    const output = switch (operation) {
        .escape => try query.escape(allocator, "a +中"),
        .unescape => try query.unescape(allocator, "%E4%B8%AD%FF+"),
        .stringify => try query.stringify(allocator, &.{ &.{ .key = "a", .value = "中" }, &.{ .key = "a", .value = " +" } }),
        .stringify_with => try query.stringifyWith(allocator, &.{ .entries = &.{ &.{ .key = "a", .value = "中" }, &.{ .key = "a", .value = " +" } }, .separator = ";", .assignment = ":" }),
        else => unreachable,
    };

    defer allocator.free(output);

    const expected = switch (operation) {
        .escape => "a%20%2B%E4%B8%AD",
        .unescape => "中�+",
        .stringify => "a=%E4%B8%AD&a=%20%2B",
        .stringify_with => "a:%E4%B8%AD;a:%20%2B",
        else => unreachable,
    };

    try std.testing.expectEqualStrings(expected, output);
}

fn checkInvalid(allocator: std.mem.Allocator, invalid: Invalid) !void {
    const result = if (invalid == .escape)
        query.escape(allocator, "\xff")
    else
        query.stringify(allocator, &.{ &.{ .key = "first", .value = "valid" }, &.{ .key = if (invalid == .key) "\xff" else " +", .value = if (invalid == .value) "\xff" else "ok" } });

    const output = result catch |err| {
        if (err == error.OutOfMemory) return err;

        try std.testing.expectEqual(error.InvalidUtf8, err);

        return;
    };

    defer allocator.free(output);

    return error.TestExpectedError;
}

test "querystring unescape and parse use zero-copy fast path when no percent or plus decoding is needed" {
    const plain = "plain_ascii_value_123";
    const unescaped = try query.unescape(std.testing.failing_allocator, plain);

    try std.testing.expectEqual(plain.ptr, unescaped.ptr);
    try std.testing.expectEqualStrings(plain, unescaped);

    const raw = "foo=bar&baz=qux";
    const entries = try query.parse(std.testing.allocator, raw);

    defer {
        for (entries) |entry| {
            freeIfOwned(std.testing.allocator, entry.key, raw);
            freeIfOwned(std.testing.allocator, entry.value, raw);
            std.testing.allocator.destroy(entry);
        }

        std.testing.allocator.free(entries);
    }

    try std.testing.expectEqual(@as(usize, 2), entries.len);
    try std.testing.expectEqual(raw.ptr, entries[0].key.ptr);
    try std.testing.expectEqual(raw.ptr + 4, entries[0].value.ptr);
    try std.testing.expectEqual(raw.ptr + 8, entries[1].key.ptr);
    try std.testing.expectEqual(raw.ptr + 12, entries[1].value.ptr);
}
