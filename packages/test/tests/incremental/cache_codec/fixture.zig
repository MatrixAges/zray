const std = @import("std");
const builtin = @import("builtin");
pub const compiler = @import("compiler");
pub const codec = compiler.project.SemanticCache.codec;
pub const identity = @as([32]u8, @splat(17));
pub const context = @as([32]u8, @splat(29));
pub const source = @import("record_fixture");
pub const header_size: usize = 96;

pub fn bytes(allocator: std.mem.Allocator) ![]u8 {
    var analysis = try source.analyze(std.testing.allocator);

    defer analysis.deinit();

    var artifact = try compiler.project.artifact.extract(std.testing.allocator, &analysis, 0);

    defer artifact.deinit();

    return codec.encode(allocator, artifact.value, context, identity);
}

pub fn resign(bytes_value: []u8) void {
    const checksum = std.hash.Wyhash.hash(0, bytes_value[header_size..]);

    std.mem.writeInt(u64, bytes_value[header_size - 8 .. header_size], checksum, builtin.cpu.arch.endian());
}

pub fn writeU32(bytes_value: []u8, offset: usize, value: u32) void {
    std.mem.writeInt(u32, bytes_value[offset..][0..4], value, builtin.cpu.arch.endian());
}

pub fn reject(bytes_value: []const u8) !void {
    try std.testing.expectError(error.InvalidCache, codec.decode(std.testing.allocator, bytes_value, identity));
}
