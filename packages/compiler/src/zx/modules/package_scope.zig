const std = @import("std");
const builtin = @import("builtin");
const zx = @import("zx");
pub const Package = struct { specifier: []const u8, entry: []const u8 = "", compiled: ?@import("compiled.zig").Target = null };
const interface = @import("interface.zig");
pub const lookup_batch_size = 32;
pub const Scope = struct { root: []const u8, packages: []const Package, native_interfaces: []const interface.Native = &.{}, externals: []const interface.External = &.{} };

pub fn nativeInterfaces(scopes: []const Scope, path: []const u8, fallback: []const interface.Native) []const interface.Native {
    if (scopes.len == 0) return fallback;

    const index = owner(scopes, path) orelse return &.{};

    return scopes[index].native_interfaces;
}

pub fn owner(scopes: []const Scope, path: []const u8) ?usize {
    return generatedOwner(scopes, path);
}

fn generatedOwner(scopes: []const Scope, path: []const u8) ?usize {
    if (scopes.len == 0) return null;

    const generated = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ProjectPackageOwner", "project_package_owner");
    const Input = std.meta.Child(generated.Input);
    const roots = @import("zx").memory.borrowTextColumn("root", scopes);
    var buffer: [1024]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    const input: Input = .{
        .roots = &.{ .items = @ptrCast(&roots), .length = roots.count },
        .path = path,
        .windows = builtin.os.tag == .windows,
    };

    const result = generated.executeIn(scratch.allocator(), &input) catch unreachable;

    return if (result.index) |id| @intCast(id) else null;
}

fn contains(root: []const u8, path: []const u8) bool {
    if (root.len > path.len) return false;

    const prefix = path[0..root.len];
    const same = if (builtin.os.tag == .windows) std.ascii.eqlIgnoreCase(root, prefix) else std.mem.eql(u8, root, prefix);

    if (!same) return false;
    if (root.len == path.len or (root.len > 0 and separator(root[root.len - 1]))) return true;

    return separator(path[root.len]);
}

fn separator(byte: u8) bool {
    return byte == '/' or (builtin.os.tag == .windows and byte == '\\');
}

pub const ImportScope = struct {
    const registry = @import("package_scope.zig");
    const boundary = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ProjectPackageBoundary", "project_package_boundary");
    pub const Boundary = boundary.Output;
    const Self = @This();
    scopes: []const registry.Scope,
    owner: ?usize,
    pub fn init(scopes: []const registry.Scope, path: []const u8) Self {
        return .{ .scopes = scopes, .owner = registry.owner(scopes, path) };
    }
    pub fn root(self: Self, fallback: []const u8) []const u8 {
        return if (self.owner) |index| self.scopes[index].root else fallback;
    }

    pub fn dependencies(self: Self, fallback: []const registry.Package) []const registry.Package {
        if (self.scopes.len == 0) return fallback;

        return if (self.owner) |index| self.scopes[index].packages else &.{};
    }
    pub fn nativeInterfaces(self: Self, fallback: []const interface.Native) []const interface.Native {
        if (self.scopes.len == 0) return fallback;

        return if (self.owner) |index| self.scopes[index].native_interfaces else &.{};
    }
    pub fn externals(self: Self, fallback: []const interface.External) []const interface.External {
        if (self.scopes.len == 0) return fallback;

        return if (self.owner) |index| self.scopes[index].externals else &.{};
    }
    pub fn checkOwner(self: Self, reporter: *zx.Reporter, span: zx.Span) zx.Error!void {
        if (self.scopes.len != 0 and self.owner == null) return report(.MissingOwner, reporter, span);
    }
    pub fn checkFile(self: Self, path: []const u8, reporter: *zx.Reporter, span: zx.Span) zx.Error!void {
        if (self.scopes.len == 0) return;

        const roots = @import("zx").memory.borrowTextColumn("root", self.scopes);

        const input: std.meta.Child(boundary.Input) = .{
            .roots = &.{ .items = @ptrCast(&roots), .length = roots.count },
            .path = path,
            .owner = self.owner,
            .windows = builtin.os.tag == .windows,
        };

        var buffer: [1024]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const status = boundary.executeIn(scratch.allocator(), &input) catch unreachable;

        return report(status, reporter, span);
    }
    pub fn report(status: Boundary, reporter: *zx.Reporter, span: zx.Span) zx.Error!void {
        switch (status) {
            .Allowed => {},
            .MissingOwner => return reporter.fail(.module, span, "source file does not belong to a declared package"),
            .Crossed => return reporter.fail(.module, span, "file import crosses a package boundary; declare and import the package dependency"),
        }
    }
};
