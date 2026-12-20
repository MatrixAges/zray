const std = @import("std");
const program = @import("program");
const Allocator = std.mem.Allocator;

fn invoke(arena: *std.heap.ArenaAllocator, op: u8, data: []const u8, text: []const u8) !program.Output {
    const raw = try program.execute(arena, .{
        .op = op,
        .data = data,
        .text = text,
    });

    return if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;
}

pub fn encodeBase64(allocator: Allocator, data: []const u8) ![]const u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const out = try invoke(&arena, 0, data, "");

    return allocator.dupe(u8, out.text);
}

pub fn decodeBase64(allocator: Allocator, text: []const u8) ![]const u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const out = try invoke(&arena, 1, &.{}, text);

    return allocator.dupe(u8, out.data);
}

pub fn encodeHex(allocator: Allocator, data: []const u8) ![]const u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const out = try invoke(&arena, 2, data, "");

    return allocator.dupe(u8, out.text);
}

pub fn decodeHex(allocator: Allocator, text: []const u8) ![]const u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const out = try invoke(&arena, 3, &.{}, text);

    return allocator.dupe(u8, out.data);
}

pub fn encodeUtf8(text: []const u8) ![]const u8 {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const out = try invoke(&arena, 4, &.{}, text);

    return out.data;
}

pub fn decodeUtf8(data: []const u8) ![]const u8 {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const out = try invoke(&arena, 5, data, "");

    return out.text;
}
