const std = @import("std");
const zx = @import("zx");

pub const Match = struct { first: ?usize = null, duplicate: bool = false };

pub fn package(rows: []const @import("../../package_scope.zig").Package, name: []const u8, check_duplicates: bool) Match {
    return select(rows, "specifier", name, check_duplicates);
}

pub fn select(rows: anytype, comptime field: []const u8, name: []const u8, check_duplicates: bool) Match {
    const names = @import("zx").memory.borrowTextColumn(field, rows);
    const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ProjectPackageSelect", "project_package_select");
    var buffer: [1024]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    const input: std.meta.Child(rule.Input) = .{
        .specifiers = &.{ .items = @ptrCast(&names), .length = names.count },
        .name = name,
        .check_duplicates = check_duplicates,
    };

    const selection = rule.executeIn(scratch.allocator(), &input) catch unreachable;

    return .{ .first = if (selection.first) |index| @intCast(index) else null, .duplicate = selection.duplicate };
}
