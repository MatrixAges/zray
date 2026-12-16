const std = @import("std");
const project = @import("project.zig");
pub const catalog = @import("standard_source_catalog").modules;

pub const Augmented = struct {
    sources: []const project.Source,
    options: project.Options,
};

pub fn isSourceStandard(specifier: []const u8) bool {
    for (catalog) |item| {
        if (std.mem.eql(u8, item.specifier, specifier)) return true;
    }

    return false;
}

pub fn isSourcePath(path: []const u8) bool {
    for (catalog) |item| {
        if (std.mem.eql(u8, item.path, path)) return true;
    }

    return false;
}

pub fn augment(allocator: std.mem.Allocator, sources: []const project.Source, options: project.Options) std.mem.Allocator.Error!Augmented {
    if (catalog.len == 0) return .{ .sources = sources, .options = options };

    var next_sources = sources;
    var extra_sources: std.ArrayList(project.Source) = .empty;

    for (catalog) |item| {
        if (!hasSource(sources, item.path)) {
            try extra_sources.append(allocator, .{ .path = item.path, .source = item.source });
        }
    }

    if (extra_sources.items.len != 0) {
        const merged = try allocator.alloc(project.Source, sources.len + extra_sources.items.len);

        @memcpy(merged[0..sources.len], sources);
        @memcpy(merged[sources.len..], extra_sources.items);

        next_sources = merged;
    }

    var std_packages: std.ArrayList(project.Package) = .empty;
    var std_roots: std.ArrayList([]const u8) = .empty;

    for (catalog) |item| {
        if (!hasPackage(std_packages.items, item.specifier)) {
            try std_packages.append(allocator, .{ .specifier = item.specifier, .entry = item.module });
        }

        if (item.implementation_path.len != 0 and !hasText(std_roots.items, item.implementation_path)) {
            try std_roots.append(allocator, item.implementation_path);
        }
    }

    var next_options = options;

    next_options.packages = try appendMissingPackages(allocator, options.packages, std_packages.items);

    if (options.package_scopes.len != 0) {
        var scopes: std.ArrayList(project.PackageScope) = .empty;

        for (options.package_scopes) |scope| {
            var updated = scope;

            updated.packages = try appendMissingPackages(allocator, scope.packages, std_packages.items);

            try scopes.append(allocator, updated);
        }

        for (std_roots.items) |rel_root| {
            const resolved_root = try std.fs.path.resolve(allocator, &.{ options.root_dir, rel_root });

            if (!hasScopeRoot(scopes.items, resolved_root) and !hasScopeRoot(scopes.items, rel_root)) {
                try scopes.append(allocator, .{
                    .root = resolved_root,
                    .packages = std_packages.items,
                    .native_interfaces = options.native_interfaces,
                    .externals = options.externals,
                });
            }
        }

        next_options.package_scopes = try scopes.toOwnedSlice(allocator);
    }

    return .{ .sources = next_sources, .options = next_options };
}

fn hasSource(sources: []const project.Source, path: []const u8) bool {
    for (sources) |item| {
        if (std.mem.eql(u8, item.path, path)) return true;
    }

    return false;
}

fn hasPackage(packages: []const project.Package, specifier: []const u8) bool {
    for (packages) |pkg| {
        if (std.mem.eql(u8, pkg.specifier, specifier)) return true;
    }

    return false;
}

fn hasText(items: []const []const u8, value: []const u8) bool {
    for (items) |item| {
        if (std.mem.eql(u8, item, value)) return true;
    }

    return false;
}

fn hasScopeRoot(scopes: []const project.PackageScope, root: []const u8) bool {
    for (scopes) |scope| {
        if (std.mem.eql(u8, scope.root, root)) return true;
    }

    return false;
}

fn appendMissingPackages(allocator: std.mem.Allocator, existing: []const project.Package, extra: []const project.Package) std.mem.Allocator.Error![]const project.Package {
    var added: std.ArrayList(project.Package) = .empty;

    for (extra) |pkg| {
        if (!hasPackage(existing, pkg.specifier)) {
            try added.append(allocator, pkg);
        }
    }

    if (added.items.len == 0) return existing;

    const merged = try allocator.alloc(project.Package, existing.len + added.items.len);

    @memcpy(merged[0..existing.len], existing);
    @memcpy(merged[existing.len..], added.items);

    return merged;
}
