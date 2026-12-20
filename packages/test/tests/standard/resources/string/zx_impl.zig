const std = @import("std");
const program = @import("program");
const Allocator = std.mem.Allocator;

fn invoke(arena: *std.heap.ArenaAllocator, op: u8, text: []const u8, other: []const u8) !program.Output {
    const raw = try program.execute(arena, .{
        .op = op,
        .text = text,
        .other = other,
    });

    return if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;
}

fn callText(op: u8, text: []const u8) []const u8 {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const out = invoke(&arena, op, text, "") catch |err| @panic(@errorName(err));

    return out.text;
}

fn callBool(op: u8, text: []const u8, other: []const u8) bool {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const out = invoke(&arena, op, text, other) catch |err| @panic(@errorName(err));

    return out.flag;
}

pub fn trim(text: []const u8) []const u8 {
    return callText(0, text);
}

pub fn trimStart(text: []const u8) []const u8 {
    return callText(1, text);
}

pub fn trimEnd(text: []const u8) []const u8 {
    return callText(2, text);
}

pub fn startsWith(text: []const u8, prefix: []const u8) bool {
    return callBool(3, text, prefix);
}

pub fn endsWith(text: []const u8, suffix: []const u8) bool {
    return callBool(4, text, suffix);
}

pub fn indexOf(text: []const u8, needle: []const u8) ?u64 {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const out = invoke(&arena, 5, text, needle) catch |err| @panic(@errorName(err));

    return out.found;
}

pub fn split(allocator: Allocator, text: []const u8, pattern: []const u8) ![]const []const u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const out = try invoke(&arena, 6, text, pattern);

    return allocator.dupe([]const u8, out.items);
}

pub fn lines(allocator: Allocator, text: []const u8) ![]const []const u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const out = try invoke(&arena, 7, text, "");

    return allocator.dupe([]const u8, out.items);
}

pub fn sameStorage(left: []const u8, right: []const u8) bool {
    return callBool(8, left, right);
}
