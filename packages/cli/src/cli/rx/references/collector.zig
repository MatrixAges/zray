const std = @import("std");
const rx = @import("rx");
const zx = @import("zx");
const compiler = @import("compiler");
const Reference = @import("rx_analysis").project.source_graph.Reference;
pub const SourceReference = @import("cli_abi").layouts.@"zig:rx_collection_host".SourceReference;
const Self = @This();
pub const Error = anyerror;

allocator: std.mem.Allocator,
temporary: *std.heap.ArenaAllocator,
options: compiler.project.Options,
owner: []const u8,
package_scope: ?compiler.project.ImportScope = null,
paths: *std.ArrayList(*const SourceReference),
document: ?[]const u8 = null,
path_allocator: std.mem.Allocator,
io: std.Io,
inputs: ?*@import("watch_inputs").Inputs,
libraries: ?*@import("../../library/inputs.zig"),
writer: *std.Io.Writer,
fn scope(self: *Self) compiler.project.ImportScope {
    if (self.package_scope) |previous| return previous;

    const current = compiler.project.ImportScope.init(self.options.package_scopes, self.owner);

    self.package_scope = current;

    return current;
}

pub fn dependencies(self: *Self) []const compiler.project.Package {
    return self.scope().dependencies(self.options.packages);
}

pub fn fail(self: *Self, location: rx.ast.Location, message: []const u8) Error {
    try self.writer.print("{s}:{d}:{d}: module: {s}\n", .{ self.document orelse self.owner, location.line, location.column, message });

    return error.InvalidSourceGraph;
}

pub fn local(self: *Self, path: []const u8, location: rx.ast.Location, _: Reference) Error!void {
    return self.enqueue(path, null, location);
}

fn enqueue(self: *Self, path: []const u8, owner: ?[]const u8, location: rx.ast.Location) Error!void {
    const absolute = try std.fs.path.resolve(self.allocator, &.{ self.options.root_dir, path });
    const row = try self.allocator.create(SourceReference);

    row.* = .{ .path = absolute, .owner = owner, .line = location.line, .column = location.column };

    try self.paths.append(self.path_allocator, row);
}

pub fn qualified(self: *Self, path: []const u8, member: []const u8, location: rx.ast.Location) Error!void {
    const temporary = self.temporary.allocator();
    const candidate = try std.fs.path.resolve(temporary, &.{ self.options.root_dir, path });
    const selected = try @import("../../sources.zig").modulePath(self.io, temporary, candidate, false, member, self.inputs);

    try self.local(selected, location, .call);
}

pub fn store(self: *Self, path: []const u8, location: rx.ast.Location, _: []const u8) Error!void {
    return self.local(path, location, .dependency);
}

pub fn import(self: *Self, reference: []const u8, location: rx.ast.Location, role: Reference, known: ?compiler.project.PackageMatch) Error!void {
    const route = compiler.project.importRoute(reference);

    switch (route) {
        .Invalid => return self.fail(location, "invalid module reference"),
        .Intrinsic, .Interface => return,
        .File, .Package => {},
    }

    var reporter: zx.Reporter = .{};
    const temporary = self.temporary.allocator();

    const target = compiler.project.resolveScopedTarget(.{ .source = temporary, .compiled = self.allocator }, self.owner, reference, route, self.options, self.scope(), known, &reporter, .{ .start = location.offset, .end = location.offset }) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return self.fail(location, reporter.diagnostic.?.message);
    };

    const required_type = role == .type_import and self.document != null;

    switch (target) {
        .source => |path| {
            defer temporary.free(path);

            try self.enqueue(path, if (required_type) self.document else null, location);
        },
        .compiled => |compiled| {
            const executable: ?bool = if (required_type) null else if (self.libraries) |libraries|
                (try libraries.add(self.io, compiled, self.options, self.inputs)).function != null

            else
                null;

            const issue = try @import("cli_source").rx_compiled_reference_issue.executeIn(temporary, &.{
                .type_import = required_type,
                .module_call = self.document != null and role == .call,
                .executable = executable,
            });

            if (issue) |message| return self.fail(location, message);
        },
    }
}
