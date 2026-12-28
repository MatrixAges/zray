const std = @import("std");
const zx = @import("zx");
const project = @import("project.zig");
const data = @import("standard_source_catalog");
const is_bootstrap = @hasDecl(@import("root"), "is_bootstrap_generator") and @import("root").is_bootstrap_generator;
const selected = if (is_bootstrap) data.bootstrap else data.full;
pub const catalog = selected.modules;
pub const module_metas = &selected.module_metas;

const Rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "StandardSources", "standard_sources");

pub const Augmented = struct {
    sources: []const project.Source,
    options: project.Options,
};

pub fn isSourceStandard(specifier: []const u8) bool {
    for (selected.module_metas) |item| if (std.mem.eql(u8, item.specifier, specifier)) return true;

    return false;
}

pub fn isSourcePath(path: []const u8) bool {
    for (selected.modules) |item| if (std.mem.eql(u8, item.path, path)) return true;

    return false;
}

pub fn isJsonEntry(path: []const u8) bool {
    for (selected.module_metas) |item| {
        if (!std.mem.eql(u8, item.specifier, "std:json")) continue;
        if (std.mem.eql(u8, path, item.module)) return true;
        if (path.len > item.module.len and (path[path.len - item.module.len - 1] == '/' or (@import("builtin").os.tag == .windows and path[path.len - item.module.len - 1] == '\\')) and std.mem.eql(u8, path[path.len - item.module.len ..], item.module)) return true;
    }

    return std.mem.endsWith(u8, path, "src/json/index.zx") or (@import("builtin").os.tag == .windows and std.mem.endsWith(u8, path, "src\\json\\index.zx"));
}

pub fn augment(allocator: std.mem.Allocator, sources: []const project.Source, options: project.Options) std.mem.Allocator.Error!Augmented {
    return augmentWithSpecifiers(allocator, sources, options, &.{});
}

pub fn augmentWithSpecifiers(allocator: std.mem.Allocator, sources: []const project.Source, options: project.Options, extra_specifiers: []const []const u8) std.mem.Allocator.Error!Augmented {
    var temp = std.heap.ArenaAllocator.init(allocator);

    defer temp.deinit();

    const Input = Rule.ValueInput;
    const CatalogView = @FieldType(Input, "catalog");
    const SourcesView = @FieldType(Input, "sources");
    const PackagesView = @FieldType(Input, "packages");
    const ScopesView = @FieldType(Input, "scopes");
    const metas: []const data.ModuleMeta = &selected.module_metas;
    const entries: []const data.Entry = &selected.modules;
    const cat_specifiers = zx.memory.borrowTextColumn("specifier", metas);
    const cat_modules = zx.memory.borrowTextColumn("module", metas);
    const cat_impl_paths = zx.memory.borrowTextColumn("implementation_path", metas);
    const cat_paths = zx.memory.borrowTextColumn("path", entries);
    const cat_module_indices = zx.memory.borrowReadColumn(u16, "module_idx", entries);
    const cat_offsets = zx.memory.borrowReadColumn(u32, "offset", entries);
    const cat_lens = zx.memory.borrowReadColumn(u32, "len", entries);
    const src_paths = zx.memory.borrowTextColumn("path", sources);
    const src_contents = zx.memory.borrowTextColumn("source", sources);
    const pkg_specifiers = zx.memory.borrowTextColumn("specifier", options.packages);
    const pkg_entries = zx.memory.borrowTextColumn("entry", options.packages);
    const scope_roots = zx.memory.borrowTextColumn("root", options.package_scopes);
    const scope_pkg_specifiers = zx.memory.borrowNestedListColumn([]const u8, "packages", &.{"specifier"}, options.package_scopes);
    const scope_pkg_entries = zx.memory.borrowNestedListColumn([]const u8, "packages", &.{"entry"}, options.package_scopes);
    const compiled_specs = try collectCompiledSpecs(temp.allocator(), options);

    var input: Input = .{
        .catalog = .{
            .specifiers = zx.columns.pointer(@FieldType(CatalogView, "specifiers"), &cat_specifiers),
            .modules = zx.columns.pointer(@FieldType(CatalogView, "modules"), &cat_modules),
            .implementation_paths = zx.columns.pointer(@FieldType(CatalogView, "implementation_paths"), &cat_impl_paths),
            .meta_count = metas.len,
            .paths = zx.columns.pointer(@FieldType(CatalogView, "paths"), &cat_paths),
            .module_indices = zx.columns.pointer(@FieldType(CatalogView, "module_indices"), &cat_module_indices),
            .offsets = zx.columns.pointer(@FieldType(CatalogView, "offsets"), &cat_offsets),
            .lens = zx.columns.pointer(@FieldType(CatalogView, "lens"), &cat_lens),
            .count = entries.len,
        },
        .sources = .{
            .paths = zx.columns.pointer(@FieldType(SourcesView, "paths"), &src_paths),
            .contents = zx.columns.pointer(@FieldType(SourcesView, "contents"), &src_contents),
            .count = sources.len,
        },
        .packages = .{
            .specifiers = zx.columns.pointer(@FieldType(PackagesView, "specifiers"), &pkg_specifiers),
            .entries = zx.columns.pointer(@FieldType(PackagesView, "entries"), &pkg_entries),
            .count = options.packages.len,
        },
        .scopes = .{
            .roots = zx.columns.pointer(@FieldType(ScopesView, "roots"), &scope_roots),
            .pkg_specifiers = zx.columns.pointer(@FieldType(ScopesView, "pkg_specifiers"), &scope_pkg_specifiers),
            .pkg_entries = zx.columns.pointer(@FieldType(ScopesView, "pkg_entries"), &scope_pkg_entries),
            .count = options.package_scopes.len,
        },
        .root_dir = options.root_dir,
        .extra_specifiers = extra_specifiers,
        .compiled_specifiers = if (compiled_specs.len != 0) compiled_specs else null,
        .bundle = null,
    };

    const probe = Rule.executeCanonical(temp.allocator(), input) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else unreachable;

    if (!probe.needed) return .{ .sources = sources, .options = options };

    const bundle = try decompressBytes(allocator, selected.compressed_sources, selected.uncompressed_len);
    input.bundle = bundle;

    const plan = Rule.executeCanonical(temp.allocator(), input) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else unreachable;
    const next_sources = try buildSources(allocator, sources, bundle, plan.extra_source_indices);
    var next_options = options;
    next_options.packages = try appendPackages(allocator, options.packages, plan.added_pkg_indices);

    if (options.package_scopes.len != 0) {
        const compiled_std = try collectCompiledStdPackages(temp.allocator(), options.packages);
        const std_packages = try appendPackages(allocator, compiled_std, plan.all_std_indices);
        const scopes = try allocator.alloc(project.PackageScope, options.package_scopes.len + plan.resolved_std_roots.len);
        var offset: usize = 0;

        for (options.package_scopes, plan.scope_added_counts, scopes[0..options.package_scopes.len]) |scope, added_len, *slot| {
            const count: usize = @intCast(added_len);
            slot.* = scope;
            slot.packages = try appendPackages(allocator, scope.packages, plan.scope_added_pkg_indices[offset..][0..count]);
            offset += count;
        }

        for (plan.resolved_std_roots, scopes[options.package_scopes.len..]) |resolved_root, *slot| {
            slot.* = .{
                .trust = .system,
                .root = try allocator.dupe(u8, resolved_root),
                .packages = std_packages,
                .native_interfaces = options.native_interfaces,
                .externals = options.externals,
            };
        }

        next_options.package_scopes = scopes;
    }

    return .{ .sources = next_sources, .options = next_options };
}

pub fn decompressFull(allocator: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
    return decompressBytes(allocator, data.full.compressed_sources, data.full.uncompressed_len);
}

fn decompressBytes(allocator: std.mem.Allocator, compressed: []const u8, len: usize) std.mem.Allocator.Error![]u8 {
    const bundle = try allocator.alloc(u8, len);
    var reader = std.Io.Reader.fixed(compressed);
    var decoder = std.compress.flate.Decompress.init(&reader, .raw, &.{});
    var writer = std.Io.Writer.fixed(bundle);

    decoder.reader.streamExact(&writer, bundle.len) catch @panic("invalid standard source bundle");

    return bundle;
}

fn collectCompiledSpecs(allocator: std.mem.Allocator, options: project.Options) std.mem.Allocator.Error![]const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;

    try addCompiledSpecs(allocator, &list, options.packages);
    for (options.package_scopes) |scope| try addCompiledSpecs(allocator, &list, scope.packages);

    return list.items;
}

fn addCompiledSpecs(allocator: std.mem.Allocator, list: *std.ArrayList([]const u8), pkgs: []const project.Package) std.mem.Allocator.Error!void {
    for (pkgs) |pkg| {
        if (pkg.compiled == null) continue;

        const seen = for (list.items) |item| {
            if (std.mem.eql(u8, item, pkg.specifier)) break true;
        } else false;

        if (!seen) try list.append(allocator, pkg.specifier);
    }
}

fn collectCompiledStdPackages(allocator: std.mem.Allocator, packages: []const project.Package) std.mem.Allocator.Error![]const project.Package {
    var list: std.ArrayList(project.Package) = .empty;

    for (packages) |pkg| if (pkg.compiled != null and isSourceStandard(pkg.specifier)) try list.append(allocator, pkg);

    return list.items;
}

pub fn internalExports(specifier: []const u8) []const []const u8 {
    const visibility = data.visibility;

    for (visibility.owners, 0..) |owner, start| {
        if (!std.mem.eql(u8, owner, specifier)) continue;

        var end = start + 1;

        while (end < visibility.owners.len and std.mem.eql(u8, visibility.owners[end], owner)) end += 1;

        return visibility.names[start..end];
    }

    return &.{};
}

fn buildSources(allocator: std.mem.Allocator, sources: []const project.Source, bundle: []const u8, indices: []const u64) std.mem.Allocator.Error![]const project.Source {
    if (indices.len == 0) return sources;

    const next = try allocator.alloc(project.Source, sources.len + indices.len);

    @memcpy(next[0..sources.len], sources);

    for (indices, next[sources.len..]) |idx, *slot| {
        const item = catalog[@intCast(idx)];
        const meta = selected.module_metas[item.module_idx];

        slot.* = .{
            .trust = .system,
            .internal_exports = if (std.mem.eql(u8, item.path, meta.module)) internalExports(meta.specifier) else &.{},
            .path = item.path,
            .source = bundle[item.offset..][0..item.len],
        };
    }

    return next;
}

fn appendPackages(allocator: std.mem.Allocator, existing: []const project.Package, indices: []const u64) std.mem.Allocator.Error![]const project.Package {
    if (indices.len == 0) return existing;

    const next = try allocator.alloc(project.Package, existing.len + indices.len);

    @memcpy(next[0..existing.len], existing);

    for (indices, next[existing.len..]) |idx, *slot| {
        const item = selected.module_metas[@intCast(idx)];

        slot.* = .{ .specifier = item.specifier, .entry = item.module };
    }

    return next;
}
