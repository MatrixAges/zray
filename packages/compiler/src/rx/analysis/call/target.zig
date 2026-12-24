const std = @import("std");
const rx = @import("rx");
const zx = @import("zx");
pub const Setter = struct { name: []const u8, path: []const u8, type_id: zx.ir.TypeId };
pub const Diagnostic = struct { path: []const u8, location: rx.ast.Location, code: []const u8, message: []const u8 };
pub const Value = union(enum) { diagnostic: Diagnostic };

pub fn mutMessage(allocator: std.mem.Allocator, raw_name: []const u8) std.mem.Allocator.Error![]u8 {
    var name = raw_name;

    if (std.mem.lastIndexOfAny(u8, name, "/\\")) |sep| name = name[sep + 1 ..];

    if (std.mem.endsWith(u8, name, ".zx")) {
        name = name[0 .. name.len - 3];
    } else if (std.mem.endsWith(u8, name, ".rx")) {
        name = name[0 .. name.len - 3];
    } else if (std.mem.lastIndexOfScalar(u8, name, '.')) |dot| {
        if (dot > 0 and dot + 1 < name.len) name = name[dot + 1 ..];
    }

    const display = if (name.len != 0) name else "default";

    return std.fmt.allocPrint(
        allocator,
        "RX stage cannot call function '{s}' with 'mut' parameters; keep RX module boundaries pure value-in/value-out",
        .{display},
    );
}

pub fn failure(allocator: std.mem.Allocator, issue: Diagnostic) std.mem.Allocator.Error!Value {
    return .{ .diagnostic = .{
        .path = try allocator.dupe(u8, issue.path),
        .location = issue.location,
        .code = issue.code,
        .message = try allocator.dupe(u8, issue.message),
    } };
}
