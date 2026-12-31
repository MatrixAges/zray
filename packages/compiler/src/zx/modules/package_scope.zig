const std = @import("std");
const builtin = @import("builtin");
const zx = @import("zx");
pub const Package = struct { specifier: []const u8, entry: []const u8 = "", compiled: ?@import("compiled.zig").Target = null };
pub const PathPrefix = struct { name: []const u8, target: []const u8 };
const interface = @import("interface.zig");
pub const PackageTrust = enum { user, system };

pub const Scope = struct {
    trust: PackageTrust = .user,
    root: []const u8,
    packages: []const Package,
    path_prefixes: []const PathPrefix = &.{},
    native_interfaces: []const interface.Native = &.{},
    externals: []const interface.External = &.{},
    external: bool = false,
    package_name: []const u8 = "",
    allowed_caps: []const []const u8 = &.{},
    allow_ffi: bool = false,
    via_chain: []const []const u8 = &.{},
};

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
    const Input = generated.ValueInput;
    const roots = @import("zx").memory.borrowTextColumn("root", scopes);
    var buffer: [1024]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);
    const RootsView = @FieldType(Input, "roots");
    const roots_view: RootsView = .{ .items = zx.columns.pointer(@FieldType(RootsView, "items"), &roots), .length = roots.count };

    const input: Input = .{
        .roots = roots_view,
        .path = path,
        .windows = builtin.os.tag == .windows,
    };

    const result = generated.executeCanonical(scratch.allocator(), input) catch unreachable;

    return if (result.index) |id| @intCast(id) else null;
}

pub const ImportScope = struct {
    const registry = @import("package_scope.zig");
    const boundary = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ProjectPackageBoundary", "project_package_boundary");
    pub const Boundary = boundary.ValueOutput;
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

    pub fn pathPrefixes(self: Self, fallback: []const registry.PathPrefix) []const registry.PathPrefix {
        if (self.scopes.len == 0) return fallback;

        return if (self.owner) |index| self.scopes[index].path_prefixes else &.{};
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
    pub fn report(status: Boundary, reporter: *zx.Reporter, span: zx.Span) zx.Error!void {
        switch (status) {
            .Allowed => {},
            .MissingOwner => return reporter.fail(.module, span, "source file does not belong to a declared package"),
            .Crossed => return reporter.fail(.module, span, "file import crosses a package boundary; declare and import the package dependency"),
        }
    }
};
