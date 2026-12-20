const std = @import("std");
const program = @import("program");
const Allocator = std.mem.Allocator;

fn invoke(arena: *std.heap.ArenaAllocator, io: std.Io, op: u8, max_bytes: u64, data: []const u8, text: []const u8) !program.Output {
    const raw = try program.execute(arena, .{
        .op = op,
        .max_bytes = max_bytes,
        .data = data,
        .text = text,
    }, io);

    return if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;
}

pub fn readStdin(allocator: Allocator, io: std.Io, max_bytes: u64) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const out = try invoke(&arena, io, 0, max_bytes, &.{}, "");

    return allocator.dupe(u8, out.data);
}

pub fn readStdinText(allocator: Allocator, io: std.Io, max_bytes: u64) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const out = try invoke(&arena, io, 1, max_bytes, &.{}, "");

    return allocator.dupe(u8, out.text);
}

pub fn writeStdout(io: std.Io, data: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    _ = try invoke(&arena, io, 2, 0, data, "");
}

pub fn writeStdoutText(io: std.Io, text: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    _ = try invoke(&arena, io, 3, 0, &.{}, text);
}

pub fn writeStderr(io: std.Io, data: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    _ = try invoke(&arena, io, 4, 0, data, "");
}

pub fn writeStderrText(io: std.Io, text: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    _ = try invoke(&arena, io, 5, 0, &.{}, text);
}
