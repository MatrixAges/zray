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

fn read(allocator: Allocator, io: std.Io, op: u8, path: []const u8, max_bytes: u64) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const out = try invoke(&arena, io, op, path, max_bytes, "");

    return allocator.dupe(u8, out.data);
}

pub fn readText(allocator: Allocator, io: std.Io, input: ReadTextInput) ![]u8 {
    return read(allocator, io, 0, input.path, input.max_bytes);
}

pub fn mapFile(allocator: Allocator, io: std.Io, path: []const u8) ![]u8 {
    return read(allocator, io, 3, path, 0);
}

pub fn mapFileBytes(allocator: Allocator, io: std.Io, path: []const u8) ![]u8 {
    return read(allocator, io, 4, path, 0);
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
