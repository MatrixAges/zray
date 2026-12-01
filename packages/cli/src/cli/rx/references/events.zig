const std = @import("std");
const compiler = @import("compiler");
const Location = @import("rx").ast.Location;
const Role = @import("rx_analysis").project.source_graph.Reference;
const abi = @import("cli_abi");
const Event = abi.layouts.@"zig:rx_collection_host".ReferenceEvent;
const Kind = abi.native.@"zig:rx_collection_host".ReferenceKind;
const Self = @This();
pub const Error = std.mem.Allocator.Error || error{ReferenceDiagnostic};

temporary: *std.heap.ArenaAllocator,
packages: []const compiler.project.Package,
rows: std.ArrayList(*const Event) = .empty,
pub fn dependencies(self: *Self) []const compiler.project.Package {
    return self.packages;
}

fn append(self: *Self, kind: Kind, path: []const u8, member: ?[]const u8, location: Location, role: Role, known: ?compiler.project.PackageMatch) Error!void {
    const allocator = self.temporary.allocator();
    const row = try allocator.create(Event);

    row.* = .{
        .kind = kind, .path = try allocator.dupe(u8, path), .member = if (member) |name| try allocator.dupe(u8, name) else null, .line = location.line, .column = location.column, .offset = location.offset,
        .type_import = role == .type_import, .module_call = role == .call, .selected = known != null,
        .first = if (known) |item| item.first else null, .duplicate = if (known) |item| item.duplicate else false,
    };

    try self.rows.append(allocator, row);
}

pub fn fail(self: *Self, location: Location, message: []const u8) Error {
    self.append(.Diagnostic, message, null, location, .dependency, null) catch |err| return err;

    return error.ReferenceDiagnostic;
}

pub fn local(self: *Self, path: []const u8, location: Location, role: Role) Error!void {
    try self.append(.Local, path, null, location, role, null);
}

pub fn qualified(self: *Self, path: []const u8, member: []const u8, location: Location) Error!void {
    try self.append(.Qualified, path, member, location, .call, null);
}

pub fn store(self: *Self, path: []const u8, location: Location, _: []const u8) Error!void {
    try self.local(path, location, .dependency);
}

pub fn import(self: *Self, path: []const u8, location: Location, role: Role, known: ?compiler.project.PackageMatch) Error!void {
    try self.append(.Import, path, null, location, role, known);
}
