const std = @import("std");
const Inputs = @import("watch_inputs").Inputs;
const Registration = @import("watch_inputs").observation.registration.Context;
const workspace = @import("workspace.zig");
const Manifest = @import("manifest/model.zig").Manifest;
const manifest_input = @import("manifest.zig");
const pkgs = @import("pkgs");
const memory = @import("zx").memory;
const native_graph = @import("cli_abi").layouts.@"zig:package_graph_host";
const native_install = @import("cli_abi").layouts.@"zig:installation_host";
pub const Dependency = struct { name: []const u8, target: usize, development: bool };
pub const DependencyColumns = struct { targets: memory.ListColumn, names: memory.ListColumn };
pub const Package = struct { path: []const u8, manifest: Manifest, dependencies: []const Dependency = &.{} };

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    root: []const u8 = "",
    packages: []Package = &.{},
    locked: ?LockedDependencies = null,
    diagnostic: ?[]const u8 = null,
    pub fn write(self: *const Result, output: *std.Io.Writer) std.Io.Writer.Error!void {
        const options: std.json.Stringify.Options = .{ .whitespace = .indent_2 };

        if (self.locked) |*locked| {
            var writer: std.json.Stringify = .{ .writer = output, .options = options };

            try writer.beginArray();

            for (self.packages, 0..) |*package, row| {
                try writer.write(.{
                    .path = package.path,
                    .manifest = package.manifest,
                    .dependencies = Edges{ .locked = locked, .row = row },
                });
            }

            try writer.endArray();
        } else try std.json.Stringify.value(self.packages, options, output);
    }

    pub fn deinit(self: *Result) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

const LockedDependencies = struct {
    columns: DependencyColumns,
    kinds: memory.ListColumn,
    fn get(self: *const LockedDependencies, owner: usize, index: usize) Dependency {
        return .{
            .name = memory.readListText(&self.columns.names, owner, index) catch unreachable,
            .target = @intCast(memory.readListIndex(&self.columns.targets, owner, index) catch unreachable),
            .development = memory.readListBool(&self.kinds, owner, index) catch unreachable,
        };
    }
};

const Edges = struct {
    locked: *const LockedDependencies,
    row: usize,
    pub fn jsonStringify(self: Edges, writer: *std.json.Stringify) std.Io.Writer.Error!void {
        try writer.beginArray();

        const count = memory.listLength(&self.locked.columns.targets, self.row) catch unreachable;

        for (0..@intCast(count)) |index| try writer.write(self.locked.get(self.row, index));
        try writer.endArray();
    }
};

pub fn load(io: std.Io, allocator: std.mem.Allocator, path: []const u8) !Result {
    return loadPrepared(io, allocator, .{ .path = path }, null);
}

pub fn loadPrepared(io: std.Io, allocator: std.mem.Allocator, request: workspace.Request, members: ?*const workspace.Result) !Result {
    var result: Result = .{ .arena = .init(allocator) };

    errdefer result.deinit();

    resolve(io, &result, request, members) catch |err| {
        if (err == error.OutOfMemory) return err;
        if (result.diagnostic == null) result.diagnostic = try std.fmt.allocPrint(result.arena.allocator(), "{s}: {s}", .{ request.path, @errorName(err) });
    };

    return result;
}

fn resolve(io: std.Io, result: *Result, original: workspace.Request, captured: ?*const workspace.Result) !void {
    const allocator = result.arena.allocator();
    const manifests = original.manifests orelse allocator;
    var fresh: ?workspace.Result = null;

    defer if (fresh) |*snapshot| snapshot.deinit();

    const discovered = captured orelse block: {
        var request = original;
        request.manifests = manifests;
        fresh = try workspace.loadPrepared(io, result.arena.child_allocator, request);

        break :block &fresh.?;
    };

    if (discovered.diagnostic) |message| {
        result.diagnostic = try allocator.dupe(u8, message);

        return error.InvalidPackageGraph;
    }

    result.root = try allocator.dupe(u8, discovered.root);

    const location = pkgs.workspace.manifest.inspect(discovered.packages);
    const missing = if (location.found) &discovered.packages[@intCast(location.row)] else null;

    const missing_name = if (missing) |member| label: {
        const declarations = if (location.development) member.manifest.dev_dependencies else member.manifest.dependencies;

        break :label declarations[@intCast(location.edge)].name;
    } else "";

    var registration: Registration = if (original.inputs) |inputs| .{ .inputs = inputs } else undefined;
    const observed = &registration;
    const member_paths = memory.borrowTextColumn("path", discovered.packages);
    const declarations = pkgs.workspace.manifest.Manifests.borrow(&.{"manifest"}, discovered.packages);

    const outcome = @import("cli_source").graph_load.executeIn(allocator, &.{
        .registration = if (original.inputs != null) @ptrCast(&observed) else null,
        .member_paths = @ptrCast(&member_paths),
        .member_count = discovered.packages.len,
        .root = result.root,
        .external = location.found,
        .missing_path = if (missing) |member| member.path else "",
        .missing_name = missing_name,
        .limit = std.math.maxInt(usize),
        .declarations = &.{
            .names = @ptrCast(&declarations.names),
            .versions = @ptrCast(&declarations.versions),
            .production_names = @ptrCast(&declarations.production_names),
            .production_requirements = @ptrCast(&declarations.production_requirements),
            .development_names = @ptrCast(&declarations.development_names),
            .development_requirements = @ptrCast(&declarations.development_requirements),
        },
    }, io) catch |err| return if (err == error.ObservationFailure) registration.failure.? else err;

    result.diagnostic = outcome.diagnostic;

    if (!location.found) {
        const packages = try allocator.alloc(Package, discovered.packages.len);

        for (discovered.packages, packages) |member, *package| {
            package.* = .{
                .path = try allocator.dupe(u8, member.path),
                .manifest = member.manifest,
            };
        }

        if (outcome.workspace) |assembled| {
            const edges = try allocator.alloc(Dependency, assembled.edges.len);

            for (assembled.edges, edges) |source, *edge| {
                edge.* = .{
                    .name = source.name,
                    .target = @intCast(source.target),
                    .development = source.development,
                };
            }

            for (packages, 0..) |*package, row| {
                const first: usize = @intCast(assembled.offsets[row]);
                const last: usize = @intCast(assembled.offsets[row + 1]);
                package.dependencies = edges[first..last];
            }
        }

        result.packages = packages;
    }

    if (outcome.receipt) |status| switch (status) {
        .Missing, .Valid => unreachable,
        inline else => |reason| return @field(anyerror, @tagName(reason)),
    };

    if (outcome.installed) |installed| {
        const packages = try allocator.alloc(Package, installed.len);

        for (installed, packages) |row, *package| {
            package.* = .{
                .path = row.path,
                .manifest = if (row.member) |member|
                    discovered.packages[@intCast(member)].manifest
                else
                    try manifest_input.materialize(manifests, row.manifest.?, original.manifests != null),
            };
        }

        const origins = outcome.origins.?;
        result.packages = packages;

        result.locked = .{
            .columns = .{
                .targets = @as(*const memory.ListColumn, @ptrCast(origins.targets)).*,
                .names = @as(*const memory.ListColumn, @ptrCast(origins.locked.edge_names)).*,
            },
            .kinds = @as(*const memory.ListColumn, @ptrCast(origins.locked.kinds)).*,
        };
    }

    switch (outcome.status) {
        .Valid => {},
        .PackagesNotInstalled => return error.PackagesNotInstalled,
        .LockFileOutdated => return error.LockFileOutdated,
        .InvalidPackageInstallation => return error.InvalidPackageInstallation,
        .InstalledManifestDoesNotMatchLock => return error.InstalledManifestDoesNotMatchLock,
        .InvalidInstalledManifest => return error.InvalidInstalledManifest,
        .InstalledManifestMissing => return error.FileNotFound,
        .InvalidPackageGraph => return error.InvalidPackageGraph,
        .InvalidVersion => return error.InvalidVersion,
        .Overflow => return error.Overflow,
    }
}

pub fn parseGraphLock(allocator: std.mem.Allocator, source: []const u8) !*const native_graph.Origins {
    const parsed = try pkgs.Lock.parse(allocator, source);

    return projectLock(allocator, parsed.value);
}

fn projectLock(allocator: std.mem.Allocator, lock: pkgs.Lock) !*const native_graph.Origins {
    const packages = lock.packages;
    const flags = try allocator.alloc(u8, packages.len);

    pkgs.workspace.graph.prepare(flags, packages, .lock);

    const projection = try allocator.create(struct {
        names: memory.TextColumn,
        versions: memory.TextColumn,
        paths: memory.TextColumn,
        sources: memory.TextColumn,
        digests: memory.TextColumn,
        edge_names: memory.ListColumn,
        requirements: memory.ListColumn,
        kinds: memory.ListColumn,
        targets: memory.ListColumn,
        locked: native_graph.Locked,
        view: native_graph.Origins,
    });

    var sample: pkgs.Lock.Package = undefined;
    sample.source = .{ .workspace = undefined };
    projection.names = memory.borrowTextColumn("name", packages);
    projection.versions = memory.borrowTextColumn("version", packages);
    projection.paths = memory.borrowProjectedText(packages, &sample, &sample.source.workspace);
    sample.source = .{ .archive = undefined };
    projection.sources = memory.borrowProjectedText(packages, &sample, &sample.source.archive.archive);
    projection.digests = memory.borrowProjectedText(packages, &sample, &sample.source.archive.sha256);
    projection.edge_names = memory.borrowListColumn([]const u8, "dependencies", "name", packages);
    projection.requirements = memory.borrowListColumn([]const u8, "dependencies", "requirement", packages);
    projection.kinds = memory.borrowListColumn(bool, "dependencies", "development", packages);
    projection.targets = memory.borrowListColumn(usize, "dependencies", "target", packages);

    projection.locked = .{
        .names = @ptrCast(&projection.names),
        .versions = @ptrCast(&projection.versions),
        .edge_names = @ptrCast(&projection.edge_names),
        .requirements = @ptrCast(&projection.requirements),
        .kinds = @ptrCast(&projection.kinds),
    };

    projection.view = .{
        .local = flags,
        .count = packages.len,
        .workspace_paths = @ptrCast(&projection.paths),
        .archive_sources = @ptrCast(&projection.sources),
        .archive_digests = @ptrCast(&projection.digests),
        .locked = &projection.locked,
        .targets = @ptrCast(&projection.targets),
    };

    return &projection.view;
}

pub fn parseGraphMapping(allocator: std.mem.Allocator, source: []const u8) !*const native_graph.Mapping {
    const result = try allocator.create(native_graph.Mapping);
    result.* = try std.json.parseFromSliceLeaky(native_graph.Mapping, allocator, source, .{});

    return result;
}

pub fn sealLock(allocator: std.mem.Allocator, packages: []const *const native_install.Package, dependencies: []const []const []const *const native_install.Edge) !*const native_install.Previous {
    const lock = try assembleLock(allocator, packages, dependencies);
    const projection = try projectLock(allocator, lock);
    const view = try allocator.create(native_install.Previous);

    view.* = .{
        .declarations = @ptrCast(projection.locked),
        .paths = @ptrCast(projection.workspace_paths),
        .local = projection.local,
        .source = try std.json.Stringify.valueAlloc(allocator, lock, .{ .whitespace = .indent_2 }),
    };

    return view;
}

fn assembleLock(allocator: std.mem.Allocator, packages: []const *const native_install.Package, dependencies: []const []const []const *const native_install.Edge) !pkgs.Lock {
    const rows = try allocator.alloc(pkgs.Lock.Package, packages.len);

    for (rows, packages, dependencies) |*row, package, batches| {
        var count: usize = 0;

        for (batches) |batch| count += batch.len;

        const edges = try allocator.alloc(pkgs.Lock.Dependency, count);
        var offset: usize = 0;

        for (batches) |batch| {
            for (batch, edges[offset..][0..batch.len]) |edge, *target| {
                target.* = .{
                    .name = edge.name,
                    .requirement = edge.requirement,
                    .target = @intCast(edge.target),
                    .development = edge.development,
                };
            }

            offset += batch.len;
        }

        row.* = .{
            .name = package.name,
            .version = package.version,
            .source = if (package.workspace) |path|
                .{ .workspace = path }
            else archive: {
                const archive = package.archive.?;

                break :archive .{ .archive = .{ .archive = archive.source, .sha256 = archive.sha256 } };
            },
            .dependencies = edges,
        };
    }

    const lock: pkgs.Lock = .{ .format_version = 1, .packages = rows };

    try lock.validate(allocator);

    return lock;
}
