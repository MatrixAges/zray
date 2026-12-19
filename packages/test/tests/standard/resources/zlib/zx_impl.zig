const std = @import("std");
const program = @import("program");
const Allocator = std.mem.Allocator;

pub const DecompressOptions = struct {
    data: []const u8,
    max_output_length: u32,
};

pub const ZstdDecompressOptions = struct {
    data: []const u8,
    max_output_length: u32,
    max_window_length: u32,
};

pub const CompressOptions = struct {
    data: []const u8,
    level: i32,
};

fn invoke(
    allocator: Allocator,
    op: u8,
    data: []const u8,
    level: i32,
    max_output_length: u32,
    max_window_length: u32,
) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const output = try program.execute(&arena, .{
        .op = op,
        .data = data,
        .level = level,
        .max_output_length = max_output_length,
        .max_window_length = max_window_length,
    });

    return allocator.dupe(u8, output);
}

pub fn gzip(allocator: Allocator, data: []const u8) ![]u8 {
    return invoke(allocator, 0, data, -1, 0, 0);
}

pub fn deflate(allocator: Allocator, data: []const u8) ![]u8 {
    return invoke(allocator, 1, data, -1, 0, 0);
}

pub fn deflateRaw(allocator: Allocator, data: []const u8) ![]u8 {
    return invoke(allocator, 2, data, -1, 0, 0);
}

pub fn gzipWith(allocator: Allocator, options: CompressOptions) ![]u8 {
    return invoke(allocator, 3, options.data, options.level, 0, 0);
}

pub fn deflateWith(allocator: Allocator, options: CompressOptions) ![]u8 {
    return invoke(allocator, 4, options.data, options.level, 0, 0);
}

pub fn deflateRawWith(allocator: Allocator, options: CompressOptions) ![]u8 {
    return invoke(allocator, 5, options.data, options.level, 0, 0);
}

pub fn gunzip(allocator: Allocator, options: DecompressOptions) ![]u8 {
    return invoke(allocator, 6, options.data, 0, options.max_output_length, 0);
}

pub fn inflate(allocator: Allocator, options: DecompressOptions) ![]u8 {
    return invoke(allocator, 7, options.data, 0, options.max_output_length, 0);
}

pub fn inflateRaw(allocator: Allocator, options: DecompressOptions) ![]u8 {
    return invoke(allocator, 8, options.data, 0, options.max_output_length, 0);
}

pub fn zstdDecompress(allocator: Allocator, options: ZstdDecompressOptions) ![]u8 {
    return invoke(allocator, 9, options.data, 0, options.max_output_length, options.max_window_length);
}
