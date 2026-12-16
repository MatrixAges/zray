const std = @import("std");
const allocation_testing = @import("allocation_testing");
const manifest = @import("manifest");

const source =
    \\name: sample
    \\version: 1.2.3
    \\exports:
    \\  ./z: 'source folder/模块.zx'
    \\  .: 'quoted "name".rx'
    \\  ./nested/a_b-c: 'hash# spaced file.zx'
    \\private: true
    \\dependencies:
    \\  other: ^1.0.0
;

fn ownedExports(allocator: std.mem.Allocator) !void {
    const input = try allocator.dupe(u8, source);

    defer allocator.free(input);

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const result = try manifest.parsePackageManifest(arena.allocator(), input);

    @memset(input, 'x');

    try std.testing.expect(result.diagnostic == null);

    const data = result.data orelse return error.TestUnexpectedResult;

    try std.testing.expectEqualStrings("sample", data.name);
    try std.testing.expectEqualStrings("1.2.3", data.version);
    try std.testing.expect(data.private);
    try std.testing.expectEqual(@as(usize, 1), data.dependencies.len);
    try std.testing.expectEqualStrings("other", data.dependencies[0].name);
    try std.testing.expectEqualStrings("^1.0.0", data.dependencies[0].requirement);
    try std.testing.expectEqual(@as(usize, 3), data.exports.len);
    try std.testing.expectEqualStrings("./z", data.exports[0].path);
    try std.testing.expectEqualStrings("source folder/模块.zx", data.exports[0].source);
    try std.testing.expectEqualStrings(".", data.exports[1].path);
    try std.testing.expectEqualStrings("quoted \"name\".rx", data.exports[1].source);
    try std.testing.expectEqualStrings("./nested/a_b-c", data.exports[2].path);
    try std.testing.expectEqualStrings("hash# spaced file.zx", data.exports[2].source);
}

fn rejected(allocator: std.mem.Allocator, text: []const u8, message: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const result = try manifest.parsePackageManifest(arena.allocator(), text);

    try std.testing.expect(result.data == null);

    const diagnostic = result.diagnostic orelse return error.TestUnexpectedResult;

    try std.testing.expectEqualStrings(message, diagnostic.message);
}

fn legacyEntry(allocator: std.mem.Allocator) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const result = try manifest.parsePackageManifest(arena.allocator(), "name: sample\nversion: 1.0.0\nentry: main.rx\n");

    try std.testing.expect(result.diagnostic == null);

    const data = result.data orelse return error.TestUnexpectedResult;

    try std.testing.expectEqualStrings("main.rx", data.entry orelse return error.TestUnexpectedResult);
    try std.testing.expectEqual(@as(usize, 0), data.exports.len);
}

test "manifest fields and exports survive input overwrite across allocation failures" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, ownedExports, .{});
}

test "exports duplicate map releases partial parse allocations" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, rejected, .{ "name: sample\nversion: 1.0.0\nexports:\n  .: a.zx\n  .: b.zx\n", "duplicate YAML mapping key" });
}

test "exports later invalid source releases earlier entries" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, rejected, .{ "name: sample\nversion: 1.0.0\nexports:\n  ./a: a.zx\n  ./b: ../b.zx\n", "export implementation must stay inside the package" });
}

test "ZX library entry requires exports" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, rejected, .{
        "name: sample\nversion: 1.0.0\nentry: main.zx\n",
        "entry must be a package-relative .rx file path; use exports for .zx library modules",
    });
}

test "exports entry conflict releases complete map" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, rejected, .{ "name: sample\nversion: 1.0.0\nentry: a.rx\nexports:\n  .: a.zx\n", "entry and exports cannot both define the package public interface" });
}

test "legacy RX entry keeps exports empty" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, legacyEntry, .{});
}
