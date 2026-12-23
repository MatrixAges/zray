const std = @import("std");
const program = @import("program");
const allocation_testing = @import("allocation_testing");
const testing = std.testing;
const Arena = std.heap.ArenaAllocator;

const Input = struct {
    bytes: []const u8 = "",
    start: usize = 0,
    needle: []const u8 = "",
    byte: u8 = '\n',
};

fn run(arena: *Arena, op: []const u8, in: Input) !program.Output {
    const raw = try program.execute(arena, .{
        .op = op,
        .bytes = in.bytes,
        .start = in.start,
        .needle = in.needle,
        .byte = in.byte,
    });

    return if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;
}

test "byteSet membership for every byte" {
    var values: [256]u8 = undefined;

    for (&values, 0..) |*byte, i| byte.* = @intCast(i);

    for ([_][]const u8{ "", values[0..128], values[128..], &values, "Az\x00\x7f\x80\xff" }) |set| {
        for (values) |byte| {
            var arena = Arena.init(testing.allocator);

            defer arena.deinit();

            const out = try run(&arena, "set", .{ .needle = set, .byte = byte });

            try testing.expectEqual(std.mem.indexOfScalar(u8, set, byte) != null, out.member);
        }
    }
}

test "findAnyBitset and indexOfScalar at every start including past EOF" {
    const set = "\x00\x7f\x80\x91\xc0\xff";
    var text: [140]u8 = @splat('a');

    for (set, [_]usize{ 0, 15, 63, 64, 127, 139 }) |byte, i| text[i] = byte;

    for (0..141) |len| {
        for (0..len + 2) |start| {
            var arena = Arena.init(testing.allocator);

            defer arena.deinit();

            const input = Input{ .bytes = text[0..len], .start = start, .needle = set, .byte = 0xff };
            const any: ?u64 = if (start >= len) null else std.mem.indexOfAnyPos(u8, input.bytes, start, set);
            const scalar: ?u64 = if (start >= len) null else std.mem.indexOfScalarPos(u8, input.bytes, start, input.byte);

            try testing.expectEqual(any, (try run(&arena, "set", input)).found);
            try testing.expectEqual(scalar, (try run(&arena, "scalar", input)).found);
        }
    }
}

fn checkCount(text: []const u8) !void {
    var arena = Arena.init(testing.allocator);

    defer arena.deinit();

    for ([_]u8{ 0, 0xff }) |byte| {
        const out = try run(&arena, "count", .{ .bytes = text, .byte = byte });

        try testing.expectEqual(std.mem.countScalar(u8, text, byte), out.count);
    }
}

test "countScalar across 240-block accumulator flushes" {
    var text: [32768]u8 = @splat(0xff);

    for (0..201) |len| try checkCount(text[0..len]);

    const sizes = [_]usize{ 15359, 15360, 15361, 16000, 32768 };

    for (sizes) |len| try checkCount(text[0..len]);

    for (&text, 0..) |*byte, i| {
        if (i % 13 == 0) byte.* = 0;
    }

    for (sizes) |len| try checkCount(text[0..len]);
}

fn checkOffsets(allocator: std.mem.Allocator, text: []const u8) !void {
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const out = try run(&arena, "offsets", .{ .bytes = text });

    try testing.expectEqual(std.mem.countScalar(u8, text, '\n'), out.offsets.len);

    var index: usize = 0;

    for (text, 0..) |byte, i| {
        if (byte != '\n') continue;
        try testing.expectEqual(i, out.offsets[index]);

        index += 1;
    }
}

test "buildLineOffsets sparse and dense blocks, misaligned slices and tails" {
    var text: [400]u8 = @splat('x');

    try checkOffsets(testing.allocator, "");
    try checkOffsets(testing.allocator, &text);

    for ([_]usize{ 1, 4, 5, 8, 9, 64 }) |n| {
        for (0..6) |block| @memset(text[block * 64 ..][0..n], '\n');
        try checkOffsets(testing.allocator, &text);
    }

    for (&text, 0..) |*byte, i| byte.* = if (i % 7 == 0) '\n' else 'x';
    for (0..201) |start| try checkOffsets(testing.allocator, text[start..]);
}

fn checkSlice(text: []const u8, start: usize, needle: []const u8, expected: ?u64) !void {
    var arena = Arena.init(testing.allocator);

    defer arena.deinit();

    const out = try run(&arena, "slice", .{ .bytes = text, .start = start, .needle = needle });
    // scan.indexOf clamps the start for empty needles. Native indexOfSlice rejects past EOF.
    const position: ?u64 = if (needle.len == 0) @min(start, text.len) else expected;

    try testing.expectEqual(position, out.found);
}

test "indexOf rejects probe collisions and finds subsequent matches" {
    try @import("search_cases.zig").check(checkSlice);
}

fn checkCase(allocator: std.mem.Allocator, text: []const u8) !void {
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const lower = try run(&arena, "lower", .{ .bytes = text });
    const upper = try run(&arena, "upper", .{ .bytes = text });

    try testing.expectEqual(text.len, lower.bytes.len);
    try testing.expectEqual(text.len, upper.bytes.len);

    for (text, lower.bytes, upper.bytes) |byte, lo, hi| {
        try testing.expectEqual(std.ascii.toLower(byte), lo);
        try testing.expectEqual(std.ascii.toUpper(byte), hi);
    }
}

test "ASCII conversions preserve every non-letter byte at every prefix length" {
    var text: [455]u8 = undefined;

    for (&text, 0..) |*byte, i| byte.* = @truncate(i);

    for (0..201) |len| {
        for (0..256) |start| try checkCase(testing.allocator, text[start..][0..len]);
    }
}

test "offsets and ASCII conversion propagate allocation failures" {
    const text: [512]u8 = @splat('\n');

    try allocation_testing.checkAllAllocationFailures(testing.allocator, checkOffsets, .{@as([]const u8, &text)});
    try allocation_testing.checkAllAllocationFailures(testing.allocator, checkCase, .{@as([]const u8, &text)});
}

fn pureScans(allocator: std.mem.Allocator) !void {
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const input = Input{ .bytes = "a,b,c", .needle = ",b", .byte = ',' };

    try testing.expectEqual(@as(?u64, 1), (try run(&arena, "scalar", input)).found);
    try testing.expectEqual(@as(u64, 2), (try run(&arena, "count", input)).count);
    try testing.expectEqual(@as(?u64, 1), (try run(&arena, "slice", input)).found);
}

fn checkedScans(allocator: std.mem.Allocator) !void {
    try allocation_testing.expectZeroCopies(program, pureScans, .{allocator});
}

fn warmByteSet(arena: *Arena) !void {
    const input = Input{ .bytes = "a,b,c", .needle = ",b", .byte = ',' };
    const set = try run(arena, "set", input);

    try testing.expect(set.member);
    try testing.expectEqual(@as(?u64, 1), set.found);
}

fn checkedWarmByteSet(arena: *Arena) !void {
    try allocation_testing.expectZeroCopies(program, warmByteSet, .{arena});
}

test "byte set, bitset, scalar and slice scans need no heap or copies" {
    try allocation_testing.expectZeroHeapAllocs(testing.allocator, checkedScans, .{});

    var counting: allocation_testing.CountingAllocator = .{ .child = testing.allocator };
    var arena = Arena.init(counting.allocator());

    defer arena.deinit();

    try warmByteSet(&arena);

    _ = arena.reset(.retain_capacity);

    try allocation_testing.expectZeroHeapAllocsWith(&counting, checkedWarmByteSet, .{&arena});
}
