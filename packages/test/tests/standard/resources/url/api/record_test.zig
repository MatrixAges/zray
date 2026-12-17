const std = @import("std");
const allocation_testing = @import("allocation_testing");
const api = @import("implementation").url_api;

fn checkParse(allocator: std.mem.Allocator, is_opaque: bool) !void {
    const input = if (is_opaque) "data:你好?#" else "https://user:pass@example.org:8443/a//b?x#f";
    var parsed = try api.parse(allocator, input);

    defer parsed.deinit();

    const text = try api.stringify(allocator, parsed.value);

    defer allocator.free(text);

    try std.testing.expectEqualStrings(if (is_opaque) "data:%E4%BD%A0%E5%A5%BD?#" else input, text);
}

fn checkResolve(allocator: std.mem.Allocator) !void {
    var parsed = try api.resolve(allocator, .{ .input = "../a?x#f", .base = "https://example.org/one/two" });

    defer parsed.deinit();

    const text = try api.stringify(allocator, parsed.value);

    defer allocator.free(text);

    try std.testing.expectEqualStrings("https://example.org/a?x#f", text);
}

fn checkTry(allocator: std.mem.Allocator, valid: bool) !void {
    const input = if (valid) "https://example.org/a?b#c" else "http://[bad";
    var parsed = try api.tryParse(allocator, .{ .input = input, .base = null });

    defer if (parsed) |*record| record.deinit();

    try std.testing.expectEqual(valid, parsed != null);
    try std.testing.expectEqual(valid, try api.canParse(allocator, .{ .input = input, .base = null }));
}

fn checkDomain(allocator: std.mem.Allocator, valid: bool) !void {
    const input = if (valid) "bücher.example" else "invalid host";
    const ascii = try api.domainToASCII(allocator, input);

    defer allocator.free(ascii);

    const unicode = try api.domainToUnicode(allocator, input);

    defer allocator.free(unicode);

    try std.testing.expectEqualStrings(if (valid) "xn--bcher-kva.example" else "", ascii);
    try std.testing.expectEqualStrings(if (valid) input else "", unicode);
}

test "public parse owns hierarchical and opaque records across allocation failures" {
    for ([_]bool{ false, true }) |is_opaque| {
        try checkParse(std.testing.allocator, is_opaque);
        try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkParse, .{is_opaque});
    }
}

test "public resolve owns copied base fields across allocation failures" {
    try checkResolve(std.testing.allocator);
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkResolve, .{});
}

test "public optional parsing propagates allocation failure on success and rejection" {
    for ([_]bool{ false, true }) |valid| {
        try checkTry(std.testing.allocator, valid);
        try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkTry, .{valid});
    }
}

test "public domain conversions own success and empty rejection strings" {
    for ([_]bool{ false, true }) |valid| {
        try checkDomain(std.testing.allocator, valid);
        try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkDomain, .{valid});
    }
}

test "public record does not retain input buffer references" {
    const input = try std.testing.allocator.dupe(u8, "https://user:pass@example.org:8443/a/b?x#f");

    defer std.testing.allocator.free(input);

    var parsed = try api.parse(std.testing.allocator, input);

    defer parsed.deinit();
    @memset(input, 'x');

    const text = try api.stringify(std.testing.allocator, parsed.value);

    defer std.testing.allocator.free(text);

    try std.testing.expectEqualStrings("https://user:pass@example.org:8443/a/b?x#f", text);
}

test "public record owns all URL fields and path segments" {
    var input = "https://user:pass@example.org:8443/a/b?x=1#frag".*;
    var parsed = try api.parse(std.testing.allocator, &input);

    defer parsed.deinit();
    @memset(&input, 'x');

    const value = parsed.value;

    try std.testing.expectEqualStrings("https", value.scheme);
    try std.testing.expectEqualStrings("user", value.username);
    try std.testing.expectEqualStrings("pass", value.password);
    try std.testing.expectEqualStrings("example.org", value.host.?);
    try std.testing.expectEqual(@as(u16, 8443), value.port.?);
    try std.testing.expectEqualStrings("x=1", value.query.?);
    try std.testing.expectEqualStrings("frag", value.fragment.?);
    try std.testing.expectEqual(@as(usize, 2), value.path.len);
    try std.testing.expectEqualStrings("a", value.path[0]);
    try std.testing.expectEqualStrings("b", value.path[1]);
}

test "public canParse validates ASCII IPv4 IPv6 and relative URLs with zero heap allocations" {
    const failing = std.testing.failing_allocator;

    try std.testing.expect(try api.canParse(failing, .{ .input = "https://user:pass@example.org:8443/a/b?x=1#f", .base = null }));
    try std.testing.expect(try api.canParse(failing, .{ .input = "http://127.0.0.1:8080/path", .base = null }));
    try std.testing.expect(try api.canParse(failing, .{ .input = "https://[::1]:443/path", .base = null }));
    try std.testing.expect(try api.canParse(failing, .{ .input = "../a?x#f", .base = "https://example.org/one/two" }));
    try std.testing.expect(try api.canParse(failing, .{ .input = "#frag", .base = "data:text/plain,hello" }));
    try std.testing.expect(!try api.canParse(failing, .{ .input = "foo", .base = "data:text/plain,hello" }));
    try std.testing.expect(!try api.canParse(failing, .{ .input = "http://[bad", .base = null }));
    try std.testing.expect(!try api.canParse(failing, .{ .input = "https://example.org:99999/", .base = null }));
    try std.testing.expect(!try api.canParse(failing, .{ .input = "relative/without/base", .base = null }));
}
