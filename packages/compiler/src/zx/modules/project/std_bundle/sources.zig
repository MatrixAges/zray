const std = @import("std");
const catalog = @import("standard_source_catalog");
const project = @import("../../project.zig");
const standard_sources = project.standard_sources;

pub const Prepared = struct {
    sources: []const project.Source,
    packages: []const project.Package,
    scopes: []const project.PackageScope,
    root_paths: []const []const u8,
    units: []project.Unit,
    load_states: []project.Loading.State,
};

pub fn prepare(arena: std.mem.Allocator, scratch: std.mem.Allocator) !Prepared {
    const metas = &catalog.full.module_metas;
    const bundle = try standard_sources.decompressFull(arena);
    var raw_sources: std.ArrayList(project.Source) = .empty;
    var packages: std.ArrayList(project.Package) = .empty;
    var scopes: std.ArrayList(project.PackageScope) = .empty;
    var root_paths: std.ArrayList([]const u8) = .empty;

    for (metas) |meta| if (meta.bundle) { try packages.append(arena, .{ .specifier = meta.specifier, .entry = meta.module }); try root_paths.append(arena, meta.module); };
    for (metas) |meta| if (meta.bundle) { if (!for (scopes.items) |s| { if (std.mem.eql(u8, s.root, meta.implementation_path)) break true; } else false) try scopes.append(arena, .{ .trust = .system, .root = meta.implementation_path, .packages = packages.items }); };
    for (catalog.full.modules) |entry| { const meta = metas[entry.module_idx]; if (meta.bundle) try raw_sources.append(arena, .{ .trust = .system, .internal_exports = if (std.mem.eql(u8, entry.path, meta.module)) standard_sources.internalExports(meta.specifier) else &.{}, .path = entry.path, .source = bundle[entry.offset..][0..entry.len] }); }

    const sources = switch (try project.prepareSources(arena, raw_sources.items, .{ .entry = "", .packages = packages.items, .package_scopes = scopes.items })) {
        .sources => |items| items,
        .diagnostic => return error.InvalidSource,
    };

    const units = try scratch.alloc(project.Unit, sources.len);

    for (sources, units) |s, *u| u.* = .{ .path = s.path, .origin = (try project.standardOrigin(arena, s.path, true)) orelse s.path };

    return .{ .sources = sources, .packages = packages.items, .scopes = scopes.items, .root_paths = root_paths.items, .units = units, .load_states = try project.Loading.states(scratch, units.len) };
}
