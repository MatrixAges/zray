const std = @import("std");
const program = @import("program");
const Allocator = std.mem.Allocator;

pub const ReadTextInput = struct {
    path: []const u8,
    max_bytes: u64,
};

pub const WriteTextInput = struct {
    path: []const u8,
    text: []const u8,
};

fn invoke(arena: *std.heap.ArenaAllocator, io: std.Io, op: u8, path: []const u8, max_bytes: u64, text: []const u8) !program.Output {
    const raw = try program.execute(arena, .{
        .op = op,
        .path = path,
        .max_bytes = max_bytes,
        .text = text,
    }, io);

    return if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;
}

pub fn readText(allocator: Allocator, io: std.Io, input: ReadTextInput) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const out = try invoke(&arena, io, 0, input.path, input.max_bytes, "");

    return allocator.dupe(u8, out.text);
}

pub fn writeText(io: std.Io, input: WriteTextInput) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    _ = try invoke(&arena, io, 1, input.path, 0, input.text);
}

pub fn unlinkIfExists(io: std.Io, path: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    _ = try invoke(&arena, io, 2, path, 0, "");
}
