const std = @import("std");
const allocation_testing = @import("allocation_testing");
const fixture = @import("fixture.zig");
const allocator = std.testing.allocator;

test "backend result owns inputs and stderr" {
    const bytes = try fixture.encode(allocator, &.{ fixture.version, fixture.inputs, fixture.digest, fixture.finish });

    defer allocator.free(bytes);

    var stderr = [_]u8{ 'l', 'o', 'g' };
    var result = try fixture.decode(allocator, bytes, &stderr, .{ .exited = 0 });

    defer result.deinit();
    @memset(bytes, 0);
    @memset(&stderr, 0);

    try std.testing.expect(result.response.status == .SuccessWithInputs);
    try std.testing.expectEqualStrings("a.zig", result.response.paths.rows[0].path);
    try std.testing.expectEqualStrings("log", result.stderr);
}

test "backend success without input frame is incomplete for dependency tracking" {
    const bytes = try fixture.encode(allocator, &.{ fixture.version, fixture.digest, fixture.finish });

    defer allocator.free(bytes);

    var result = try fixture.decode(allocator, bytes, "", .{ .exited = 0 });

    defer result.deinit();

    try std.testing.expect(result.response.status == .Success);
}

test "backend nonzero termination prevents success" {
    const bytes = try fixture.encode(allocator, &.{ fixture.version, fixture.inputs, fixture.digest, fixture.finish });

    defer allocator.free(bytes);

    var result = try fixture.decode(allocator, bytes, "failed", .{ .exited = 1 });

    defer result.deinit();

    try std.testing.expect(result.response.status == .BackendFailed);
}

test "backend missing digest prevents success" {
    const bytes = try fixture.encode(allocator, &.{ fixture.version, fixture.finish });

    defer allocator.free(bytes);

    var result = try fixture.decode(allocator, bytes, "", .{ .exited = 0 });

    defer result.deinit();

    try std.testing.expect(result.response.status == .BackendFailed);
}

test "backend later input snapshot replaces earlier paths" {
    const bytes = try fixture.encode(allocator, &.{ fixture.version, fixture.inputs, .{ .tag = .file_system_inputs, .body = "" }, fixture.digest, fixture.finish });

    defer allocator.free(bytes);

    var result = try fixture.decode(allocator, bytes, "", .{ .exited = 0 });

    defer result.deinit();

    try std.testing.expect(result.response.status == .SuccessWithInputs);
    try std.testing.expectEqual(@as(usize, 0), result.response.paths.rows.len);
}

test "backend decoder cleans up every allocation failure" {
    try allocation_testing.checkAllAllocationFailures(allocator, checkAllocations, .{});
}

fn checkAllocations(gpa: std.mem.Allocator) !void {
    const bytes = try fixture.encode(allocator, &.{ fixture.version, fixture.inputs, fixture.digest, fixture.finish });

    defer allocator.free(bytes);

    var result = try fixture.decode(gpa, bytes, "stderr", .{ .exited = 0 });

    defer result.deinit();

    try std.testing.expect(result.response.status == .SuccessWithInputs);
}

test "backend valid diagnostic remains readable and prevents success" {
    const body = try fixture.errorBody(allocator, &.{ 1, 3, 0, 4, 1, 1, 0, 0 }, "\x00bad\x00");

    defer allocator.free(body);

    const bytes = try fixture.encode(allocator, &.{ fixture.version, fixture.digest, .{ .tag = .error_bundle, .body = body } });

    defer allocator.free(bytes);

    var result = try fixture.decode(allocator, bytes, "", .{ .exited = 0 });

    defer result.deinit();
    @memset(bytes, 0);

    try std.testing.expect(result.response.status == .BackendFailed);

    const diagnostics = result.diagnostics();
    const messages = diagnostics.getMessages();

    try std.testing.expectEqual(@as(usize, 1), messages.len);

    const message = diagnostics.getErrorMessage(messages[0]);

    try std.testing.expectEqualStrings("bad", diagnostics.nullTerminatedString(message.msg));
}
