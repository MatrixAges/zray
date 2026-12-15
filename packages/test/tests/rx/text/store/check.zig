const std = @import("std");
const rx = @import("rx");

pub fn rejectModule(source: []const u8, code: anytype, attribute: ?[]const u8) !void {
    var parsed = try rx.parseXml(std.testing.allocator, source);

    defer parsed.deinit();

    try std.testing.expect(parsed.value == .node);

    var result = try rx.validate(std.testing.allocator, "main.rx", parsed.value.node);

    defer result.deinit();

    try std.testing.expect(result.value == .diagnostic);
    try std.testing.expectEqual(code, result.value.diagnostic.code);

    if (attribute) |name| {
        try std.testing.expectEqualStrings(name, result.value.diagnostic.attribute.?);
    }
}

pub fn rejectStoreFile(source: []const u8, expected_fragment: []const u8) !void {
    var parsed = try rx.parseXml(std.testing.allocator, source);

    defer parsed.deinit();

    try std.testing.expect(parsed.value == .node);

    var result = try rx.validate(std.testing.allocator, "state.store.rx", parsed.value.node);

    defer result.deinit();

    try std.testing.expect(result.value == .diagnostic);
    try std.testing.expectEqual(.context, result.value.diagnostic.code);
    try std.testing.expect(std.mem.indexOf(u8, result.value.diagnostic.message, expected_fragment) != null);
}
