const std = @import("std");
const rx = @import("rx");
const zx = @import("zx");
pub const Setter = struct { name: []const u8, path: []const u8, type_id: zx.ir.TypeId };
pub const Diagnostic = struct { path: []const u8, location: rx.ast.Location, code: []const u8, message: []const u8 };
pub const Value = union(enum) { diagnostic: Diagnostic };

pub fn optionalAttribute(node: rx.ast.Node, name: []const u8) ?rx.ast.Attribute {
    return if (borrowAttribute(node, name)) |item| item.* else null;
}

pub fn borrowAttribute(node: rx.ast.Node, name: []const u8) ?*const rx.ast.Attribute {
    for (node.attributes) |*item| if (std.mem.eql(u8, item.name, name)) return item;

    return null;
}

pub fn attribute(node: rx.ast.Node, name: []const u8) rx.ast.Attribute {
    return (borrowAttribute(node, name) orelse unreachable).*;
}

pub fn failure(allocator: std.mem.Allocator, issue: Diagnostic) std.mem.Allocator.Error!Value {
    return .{ .diagnostic = .{
        .path = try allocator.dupe(u8, issue.path),
        .location = issue.location,
        .code = issue.code,
        .message = try allocator.dupe(u8, issue.message),
    } };
}
