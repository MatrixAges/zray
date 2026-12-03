const std = @import("std");
const Library = @import("../compiled.zig").Library;
const Sink = @import("fingerprint/hash_sink.zig");
const encode_value = @import("binary/encode_value.zig");
const Sha256 = std.crypto.hash.sha2.Sha256;

const Fingerprint = struct {
    instance: []const u8,
    artifact: []const u8,
    hash: [32]u8,
    fn lessThan(_: void, left: Fingerprint, right: Fingerprint) bool {
        const instance = std.mem.order(u8, left.instance, right.instance);

        if (instance != .eq) return instance == .lt;

        const artifact = std.mem.order(u8, left.artifact, right.artifact);

        if (artifact != .eq) return artifact == .lt;

        return std.mem.lessThan(u8, &left.hash, &right.hash);
    }
};

pub fn digest(allocator: std.mem.Allocator, libraries: []const Library) std.mem.Allocator.Error![32]u8 {
    const items = try allocator.alloc(Fingerprint, libraries.len);

    defer allocator.free(items);

    for (libraries, items) |library, *item| {
        var sink: Sink = .{};

        try encode_value.write(&sink, library);

        item.* = .{ .instance = library.instance, .artifact = library.artifact, .hash = sink.hash.finalResult() };
    }

    std.mem.sortUnstable(Fingerprint, items, {}, Fingerprint.lessThan);

    var hash = Sha256.init(.{});

    hash.update("ZXCM compiled libraries");

    for (items) |item| hash.update(&item.hash);

    return hash.finalResult();
}

pub fn combine(base: [32]u8, libraries: [32]u8) [32]u8 {
    var hash = Sha256.init(.{});

    hash.update(&base);
    hash.update(&libraries);

    return hash.finalResult();
}
