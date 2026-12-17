const std = @import("std");
const project = @import("project.zig");
const data = @import("standard_source_catalog");
pub const catalog = data.modules;

pub const Augmented = struct {
    sources: []const project.Source,
    options: project.Options,
};

pub fn isSourceStandard(specifier: []const u8) bool {
    for (catalog) |item| if (std.mem.eql(u8, item.specifier, specifier)) return true;

    return false;
}

pub fn isSourcePath(path: []const u8) bool {
    for (catalog) |item| if (std.mem.eql(u8, item.path, path)) return true;

    return false;
}

pub fn augment(allocator: std.mem.Allocator, sources: []const project.Source, options: project.Options) std.mem.Allocator.Error!Augmented {
    var std_packages: std.ArrayList(project.Package) = .empty;

    try discover(allocator, &std_packages, sources, options);

    if (std_packages.items.len == 0) return .{ .sources = sources, .options = options };

    const bundle = try allocator.alloc(u8, data.uncompressed_len);
    var reader = std.Io.Reader.fixed(data.compressed_sources);
    var decoder = std.compress.flate.Decompress.init(&reader, .raw, &.{});
    var writer = std.Io.Writer.fixed(bundle);

    decoder.reader.streamExact(&writer, bundle.len) catch @panic("invalid standard source bundle");

    var std_roots: std.ArrayList([]const u8) = .empty;
    var extra_sources: std.ArrayList(project.Source) = .empty;
    var index: usize = 0;

    while (index < std_packages.items.len) : (index += 1) {
        const start = extra_sources.items.len;

        for (catalog) |item| {
            if (!std.mem.eql(u8, item.specifier, std_packages.items[index].specifier)) continue;

            if (!hasText(std_roots.items, item.implementation_path)) {
                try std_roots.append(allocator, item.implementation_path);
            }

            if (!hasSource(sources, item.path)) {
                try extra_sources.append(allocator, .{
                    .path = item.path,
                    .source = bundle[item.offset..][0..item.len],
                });
            }
        }

        try discover(allocator, &std_packages, extra_sources.items[start..], null);
    }

    const next_sources = if (extra_sources.items.len == 0)
        sources
    else
        try std.mem.concat(allocator, project.Source, &.{ sources, extra_sources.items });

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

fn discover(
    allocator: std.mem.Allocator,
    packages: *std.ArrayList(project.Package),
    sources: []const project.Source,
    options: ?project.Options,
) !void {
    for (catalog, 0..) |item, i| {
        if (i != 0 and std.mem.eql(u8, catalog[i - 1].specifier, item.specifier)) continue;
        if (hasPackage(packages.items, item.specifier)) continue;

        const needed = for (sources) |source| {
            if (references(source.source, item.specifier)) break true;
        } else if (options) |opts| blk: {
            if (configured(opts.packages, item)) break :blk true;

            for (opts.package_scopes) |scope| {
                if (configured(scope.packages, item)) break :blk true;
            }

            break :blk false;
        } else false;

        if (needed) try packages.append(allocator, .{ .specifier = item.specifier, .entry = item.module });
    }
}

fn configured(packages: []const project.Package, item: data.Entry) bool {
    for (packages) |pkg| {
        if (std.mem.eql(u8, pkg.specifier, item.specifier) or std.mem.eql(u8, pkg.entry, item.specifier) or
            std.mem.eql(u8, pkg.entry, item.module)) return true;
    }

    return false;
}

fn references(source: []const u8, specifier: []const u8) bool {
    var pos: usize = 0;

    while (std.mem.indexOfPos(u8, source, pos, specifier)) |start| {
        pos = start + specifier.len;

        if (start == 0 or pos == source.len) continue;

        const quote = source[start - 1];

        if ((quote == '"' or quote == '\'') and source[pos] == quote) return true;
    }

    return false;
}

fn hasSource(sources: []const project.Source, path: []const u8) bool {
    for (sources) |item| if (std.mem.eql(u8, item.path, path)) return true;

    return false;
}

fn hasPackage(packages: []const project.Package, specifier: []const u8) bool {
    for (packages) |pkg| if (std.mem.eql(u8, pkg.specifier, specifier)) return true;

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

    return std.mem.concat(allocator, project.Package, &.{ existing, added.items });
}
