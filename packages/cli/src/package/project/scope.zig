const std = @import("std");
const compiler = @import("compiler");
const zx = @import("zx");
const memory = zx.memory;
const graph = @import("../graph.zig");
const Package = compiler.project.Package;
const abi = @import("cli_abi").layouts.@"zig:package_workspace_host";
pub const Graph = abi.ScopeGraph;

pub const Columns = struct {
    names: memory.TextColumn,
    dependencies: graph.DependencyColumns,
    view: Graph,
    pub fn init(self: *Columns, allocator: std.mem.Allocator, project: *const graph.Result) !void {
        const surfaces = try allocator.alloc(*const abi.Surface, project.packages.len);

        for (project.packages, surfaces) |*package, *surface| {
            surface.* = try viewSurface(allocator, project.root, package);
        }

        self.names = memory.borrowNestedColumn([]const u8, &.{ "manifest", "name" }, project.packages);
        self.dependencies = project.dependencyColumns();

        self.view = .{
            .count = project.packages.len,
            .names = @ptrCast(&self.names),
            .targets = @ptrCast(&self.dependencies.targets),
            .aliases = @ptrCast(&self.dependencies.names),
            .surfaces = surfaces,
        };
    }
};

fn viewSurface(allocator: std.mem.Allocator, root: []const u8, package: *const graph.Package) !*const abi.Surface {
    const exports = package.manifest.exports;
    const values = try allocator.alloc(abi.SurfaceExport, exports.len);
    const references = try allocator.alloc(*const abi.SurfaceExport, exports.len);
    const view = try allocator.create(abi.Surface);

    for (exports, values, references) |item, *value, *reference| {
        value.* = .{ .specifier = item.path, .source = item.source, .module = item.module };
        reference.* = value;
    }

    view.* = .{
        .root = root,
        .path = package.path,
        .exports = references,
        .entry = package.manifest.entry,
        .library = package.manifest.library,
    };

    return view;
}

pub fn materialize(allocator: std.mem.Allocator, scratch: std.mem.Allocator, surfaces: anytype, plans: anytype) ![]compiler.project.PackageScope {
    const scopes = try allocator.alloc(compiler.project.PackageScope, surfaces.len);
    const groups = try scratch.alloc([]const Package, surfaces.len);

    for (surfaces, scopes, groups) |surface, *output, *group| {
        const root = try allocator.dupe(u8, surface.root);
        const items = try scratch.alloc(Package, surface.rows.len);
        const artifact = if (surface.artifact) |path| try allocator.dupe(u8, path) else null;

        for (surface.rows, items) |entry, *item| {
            item.* = if (artifact) |path|
                .{ .specifier = entry.specifier, .compiled = .{ .instance = root, .artifact = path, .name = entry.module.? } }

            else
                .{ .specifier = entry.specifier, .entry = try allocator.dupe(u8, entry.source) };
        }

        output.* = .{ .root = root, .packages = &.{} };
        group.* = items;
    }

    for (scopes, plans) |*output, plan| {
        const packages = try allocator.alloc(Package, plan.len);

        for (plan, packages) |entry, *package| {
            package.* = groups[@intCast(entry.target)][@intCast(entry.row)];
            package.specifier = try allocator.dupe(u8, entry.specifier);
        }

        output.packages = packages;
    }

    return scopes;
}
