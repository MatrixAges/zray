const std = @import("std");
const builtin = @import("builtin");
const f = @import("fixture.zig");

test "empty and truncated cache bytes are rejected" {
    const bytes = try f.bytes(std.testing.allocator);

    defer std.testing.allocator.free(bytes);

    for ([_]usize{ 0, 1, 4, 48, f.header_size - 1, f.header_size, f.header_size + 16, bytes.len - 1 }) |length| {
        try f.reject(bytes[0..length]);
    }
}

test "different compiler fingerprint is rejected" {
    const bytes = try f.bytes(std.testing.allocator);

    defer std.testing.allocator.free(bytes);

    try std.testing.expectError(error.InvalidCache, f.codec.decode(std.testing.allocator, bytes, @as([32]u8, @splat(18))));
}

test "unknown format marker is rejected" {
    const bytes = try f.bytes(std.testing.allocator);

    defer std.testing.allocator.free(bytes);

    bytes[0] = 'X';

    try f.reject(bytes);
}

test "changed payload without matching digest is rejected" {
    const bytes = try f.bytes(std.testing.allocator);

    defer std.testing.allocator.free(bytes);

    bytes[bytes.len - 2] ^= 1;

    try f.reject(bytes);
}

test "header architecture mismatch is rejected" {
    const bytes = try f.bytes(std.testing.allocator);

    defer std.testing.allocator.free(bytes);

    bytes[8] ^= 1;

    try f.reject(bytes);
}

test "valid checksum does not admit corrupted section table" {
    const bytes = try f.bytes(std.testing.allocator);

    defer std.testing.allocator.free(bytes);

    bytes[f.header_size] ^= 1;

    f.resign(bytes);

    try f.reject(bytes);
}

test "valid checksum does not admit unsupported IR version" {
    const bytes = try f.bytes(std.testing.allocator);

    defer std.testing.allocator.free(bytes);
    f.writeU32(bytes, 4, 0);

    try f.reject(bytes);
}

test "valid envelope does not admit invalid type table" {
    var analysis = try f.source.analyze(std.testing.allocator);

    defer analysis.deinit();

    var artifact = try f.compiler.project.artifact.extract(std.testing.allocator, &analysis, 0);

    defer artifact.deinit();

    artifact.value.types = .{};

    const bytes = try f.codec.encode(std.testing.allocator, artifact.value, f.context, f.identity);

    defer std.testing.allocator.free(bytes);

    try f.reject(bytes);
}

test "valid checksum does not admit trailing payload bytes" {
    const original = try f.bytes(std.testing.allocator);

    defer std.testing.allocator.free(original);

    const extended = try std.testing.allocator.alloc(u8, original.len + 8);

    defer std.testing.allocator.free(extended);
    @memcpy(extended[0..original.len], original);
    @memset(extended[original.len..], 0);
    std.mem.writeInt(u64, extended[16..24], extended.len - f.header_size, builtin.cpu.arch.endian());
    f.resign(extended);

    try f.reject(extended);
}
