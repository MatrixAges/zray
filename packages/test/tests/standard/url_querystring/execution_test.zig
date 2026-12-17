const std = @import("std");
const allocation_testing = @import("allocation_testing");
const program = @import("program");
const Entries = @FieldType(program.Input, "entries");

fn runRaw(arena: *std.heap.ArenaAllocator, input: program.Input) !program.Output {
    const raw = try program.execute(arena, input);

    return if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;
}

fn checkQsSuccess(allocator: std.mem.Allocator, op: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const empty_entries: Entries = &.{};

    if (std.mem.eql(u8, op, "qs_parse") or std.mem.eql(u8, op, "qs_parse_with")) {
        const raw = if (std.mem.eql(u8, op, "qs_parse")) "a=one&a=%E4%B8%AD&=value" else "a:one;a:%E4%B8%AD;:value";
        const out = try runRaw(&arena, .{ .op = op, .text = raw, .sep = ";", .assign = ":", .entries = empty_entries, .key = "", .value = null });

        try std.testing.expectEqual(@as(usize, 3), out.entries.len);

        for (out.entries, [_][]const u8{ "a", "a", "" }, [_][]const u8{ "one", "中", "value" }) |entry, k, v| {
            try std.testing.expectEqualStrings(k, entry.key);
            try std.testing.expectEqualStrings(v, entry.value);
        }

        return;
    }

    const out = try runRaw(&arena, .{
        .op = op,
        .text = if (std.mem.eql(u8, op, "qs_unescape")) "%E4%B8%AD%FF+" else "a +中",
        .sep = ";",
        .assign = ":",
        .entries = &.{ .{ .key = "a", .value = "中" }, .{ .key = "a", .value = " +" } },
        .key = "",
        .value = null,
    });

    const expected = if (std.mem.eql(u8, op, "qs_escape"))
        "a%20%2B%E4%B8%AD"

    else if (std.mem.eql(u8, op, "qs_unescape"))
        "中\u{FFFD}+"
    else if (std.mem.eql(u8, op, "qs_stringify"))
        "a=%E4%B8%AD&a=%20%2B"
    else
        "a:%E4%B8%AD;a:%20%2B";

    try std.testing.expectEqualStrings(expected, out.text);
}

fn checkInvalidUtf8(allocator: std.mem.Allocator, mode: enum { escape, key, value, sort }) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const entries: Entries = &.{
        .{ .key = "first", .value = "valid" },
        .{ .key = if (mode == .value) " +" else "\xff", .value = if (mode == .value) "\xff" else "ok" },
    };

    const op: []const u8 = switch (mode) {
        .escape => "qs_escape",
        .sort => "sp_sort",
        .key, .value => "sp_stringify",
    };

    if (runRaw(&arena, .{ .op = op, .text = "ok\xff", .sep = "", .assign = "", .entries = entries, .key = "", .value = null })) |_| {
        return error.TestExpectedError;
    } else |err| {
        if (err == error.OutOfMemory) return err;
        try std.testing.expectEqual(error.InvalidUtf8, err);
    }
}

fn checkSpParse(allocator: std.mem.Allocator, invalid: bool) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const raw = if (invalid) "?first=ok&\xff=\xe2\x82&x=%ED%A0%80" else "?a=one&a=%E4%B8%AD&=+";
    const out = try runRaw(&arena, .{ .op = "sp_parse", .text = raw, .sep = "", .assign = "", .entries = &.{}, .key = "", .value = null });
    const keys: [3][]const u8 = if (invalid) .{ "first", "\u{FFFD}", "x" } else .{ "a", "a", "" };
    const values: [3][]const u8 = if (invalid) .{ "ok", "\u{FFFD}", "\u{FFFD}\u{FFFD}\u{FFFD}" } else .{ "one", "中", " " };

    try std.testing.expectEqual(@as(usize, 3), out.entries.len);

    for (out.entries, keys, values) |e, k, v| {
        try std.testing.expectEqualStrings(k, e.key);
        try std.testing.expectEqualStrings(v, e.value);
    }
}

test "std:querystring allocation cleanup and invalid UTF-8 errors" {
    for ([_][]const u8{ "qs_escape", "qs_unescape", "qs_parse", "qs_parse_with", "qs_stringify", "qs_stringify_with" }) |op| {
        try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkQsSuccess, .{op});
    }

    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkInvalidUtf8, .{.escape});
}

test "std:url/search_params allocation cleanup and invalid UTF-8 errors" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkSpParse, .{false});
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkSpParse, .{true});
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkInvalidUtf8, .{.key});
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkInvalidUtf8, .{.value});
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkInvalidUtf8, .{.sort});
}

test "std:url/search_params UTF-16 code unit ordering and stability" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const input: Entries = &.{
        .{ .key = "\u{FFFD}", .value = "1" },
        .{ .key = "\u{E000}", .value = "2" },
        .{ .key = "😀", .value = "3" },
        .{ .key = "a", .value = "4" },
        .{ .key = "😀", .value = "5" },
    };

    const out = try runRaw(&arena, .{ .op = "sp_sort", .text = "", .sep = "", .assign = "", .entries = input, .key = "", .value = null });
    const expected_keys = [_][]const u8{ "a", "😀", "😀", "\u{E000}", "\u{FFFD}" };
    const expected_vals = [_][]const u8{ "4", "3", "5", "2", "1" };

    for (out.entries, expected_keys, expected_vals) |entry, key, val| {
        try std.testing.expectEqualStrings(key, entry.key);
        try std.testing.expectEqualStrings(val, entry.value);
    }
}
