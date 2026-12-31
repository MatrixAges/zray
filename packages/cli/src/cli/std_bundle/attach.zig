const std = @import("std");
const compiler = @import("compiler");

pub const instance: []const u8 = "zxc:std";

fn hasPackage(packages: []const compiler.project.Package, specifier: []const u8) bool {
    for (packages) |pkg| if (std.mem.eql(u8, pkg.specifier, specifier)) return true;

    return false;
}

fn extendPackages(allocator: std.mem.Allocator, existing: []const compiler.project.Package, bundle_path: []const u8) std.mem.Allocator.Error![]const compiler.project.Package {
    const metas = compiler.project.standard_sources.module_metas;
    var extra: usize = 0;

    for (metas) |meta| if (meta.bundle and !hasPackage(existing, meta.specifier)) { extra += 1; };
    if (extra == 0) return existing;

    const next = try allocator.alloc(compiler.project.Package, existing.len + extra);

    @memcpy(next[0..existing.len], existing);

    var idx = existing.len;

    for (metas) |meta| if (meta.bundle and !hasPackage(existing, meta.specifier)) {
        next[idx] = .{ .specifier = meta.specifier, .entry = "", .compiled = .{ .instance = instance, .artifact = bundle_path, .name = meta.specifier } };
        idx += 1;
    };

    return next;
}

pub fn attach(allocator: std.mem.Allocator, project: *compiler.project.Options, bundle_path: []const u8) std.mem.Allocator.Error!void {
    project.packages = try extendPackages(allocator, project.packages, bundle_path);

    if (project.package_scopes.len == 0) return;

    const scopes = try allocator.alloc(compiler.project.PackageScope, project.package_scopes.len);

    for (project.package_scopes, scopes) |scope, *slot| {
        slot.* = scope;
        slot.packages = try extendPackages(allocator, scope.packages, bundle_path);
    }

    project.package_scopes = scopes;
}
