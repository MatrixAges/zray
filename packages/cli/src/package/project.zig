const std = @import("std");
const Inputs = @import("watch_inputs").Inputs;
const Registration = @import("watch_inputs").observation.registration.Context;
const compiler = @import("compiler");
const source = @import("manifest.zig");
const Manifest = @import("manifest/model.zig").Manifest;
const workspace = @import("workspace.zig");
const ManifestDependency = @import("manifest/model.zig").Dependency;
const pkgs = @import("pkgs");
const memory = @import("zx").memory;
const abi = @import("cli_abi").layouts.@"zig:package_workspace_host";
const rules = @import("cli_source");
const Entry = rules.workspace_project;
const Package = compiler.project.Package;
const Pending = Entry.zx_pending;

pub const Result = struct {
    scopes: []compiler.project.PackageScope = &.{},
    manifests: []const Manifest = &.{},
    entry: ?[]const u8 = null,
    owner: ?usize = null,
    diagnostic: ?[]const u8 = null,
};

fn Store(comptime field: []const u8) type {
    return std.meta.Child(@FieldType(Pending, field));
}

const StoreHost = struct {
    store_0: *Store("store_0"),
    store_1: *Store("store_1"),
    store_2: *Store("store_2"),
    store_3: *Store("store_3"),
    store_4: *Store("store_4"),
    pub fn commit(self: *StoreHost, pending: Pending) error{}!void {
        inline for (@typeInfo(Pending).@"struct".field_names) |field| {
            if (@field(pending, field)) |next| @field(self, field).* = next;
        }
    }
    fn errorPath(self: *const StoreHost) ?[]const u8 {
        inline for (@typeInfo(Pending).@"struct".field_names) |field| {
            const current = @field(self, field).*;

            if (comptime @hasField(std.meta.Child(@TypeOf(current)), "workspace_path")) return current.workspace_path;
        }

        @compileError("Project discovery Store is missing");
    }
};

fn initial(comptime Pointer: type) std.meta.Child(Pointer) {
    const T = std.meta.Child(Pointer);

    if (comptime @hasField(T, "workspace_path")) return .{ .nearest = null, .workspace_path = null };
    if (comptime @hasField(T, "items")) return .{ .items = &.{}, .roots = &.{} };

    return workspace.initialStore(Pointer);
}

pub fn loadWithInputs(io: std.Io, allocator: std.mem.Allocator, scratch: std.mem.Allocator, entry: []const u8, config_path: ?[]const u8, inputs: ?*Inputs) !Result {
    var registration: Registration = if (inputs) |observed| .{ .inputs = observed } else undefined;
    const observed = &registration;
    var store_0: Store("store_0") = &initial(Store("store_0"));
    var store_1: Store("store_1") = &initial(Store("store_1"));
    var store_2: Store("store_2") = &initial(Store("store_2"));
    var store_3: Store("store_3") = &initial(Store("store_3"));
    var store_4: Store("store_4") = &initial(Store("store_4"));

    var stores: StoreHost = .{
        .store_0 = &store_0,
        .store_1 = &store_1,
        .store_2 = &store_2,
        .store_3 = &store_3,
        .store_4 = &store_4,
    };

    const outcome = Entry.executeIn(scratch, &.{
        .registration = if (inputs != null) @ptrCast(&observed) else null,
        .config_path = config_path,
        .entry = entry,
        .limit = std.math.maxInt(usize),
        .windows = @import("builtin").os.tag == .windows,
    }, &stores, io) catch |err| {
        const cause = if (err == error.ObservationFailure) registration.failure.? else err;

        if (cause != error.OutOfMemory) {
            if (stores.errorPath()) |path| {
                return .{ .diagnostic = try std.fmt.allocPrint(allocator, "{s}: {s}", .{ path, @errorName(cause) }) };
            }
        }

        return cause;
    };

    if (outcome.diagnostic) |message| return .{ .diagnostic = try allocator.dupe(u8, message) };
    if (outcome.outside_package) return .{ .diagnostic = rules.workspace_project_constants.@"zx.constants".outside_package };

    const owner = outcome.owner orelse return .{};
    const bindings = outcome.bindings.?;
    const scopes = try materializeScopes(allocator, scratch, bindings.surfaces, bindings.plans);
    const data = outcome.manifests.?;
    const manifests = try scratch.alloc(Manifest, data.len);

    for (data, manifests) |manifest, *target| target.* = try source.materialize(allocator, manifest, true);

    return .{ .scopes = scopes, .manifests = manifests, .entry = try allocator.dupe(u8, outcome.entry.?), .owner = @intCast(owner) };
}

pub fn projectMemberColumns(allocator: std.mem.Allocator, paths: []const []const u8, manifests: []const *const abi.ManifestData) !*const abi.ProjectMembers {
    const GraphMember = struct {
        path: []const u8,
        manifest: struct {
            name: []const u8,
            version: []const u8,
            dependencies: []const ManifestDependency,
            dev_dependencies: []const ManifestDependency,
        },
    };

    const members = try allocator.alloc(GraphMember, manifests.len);

    for (members, paths, manifests) |*member, path, manifest| {
        member.* = .{
            .path = path,
            .manifest = .{
                .name = manifest.name,
                .version = manifest.version,
                .dependencies = try dependencyRows(allocator, manifest.dependencies),
                .dev_dependencies = try dependencyRows(allocator, manifest.dev_dependencies),
            },
        };
    }

    const view = try allocator.create(struct {
        paths: memory.TextColumn,
        columns: pkgs.workspace.manifest.Manifests,
        declarations: abi.MemberColumns,
        result: abi.ProjectMembers,
    });

    view.paths = memory.borrowTextColumn("path", members);
    view.columns = pkgs.workspace.manifest.Manifests.borrow(&.{"manifest"}, members);

    inline for (@typeInfo(abi.MemberColumns).@"struct".field_names) |name| {
        @field(view.declarations, name) = @ptrCast(&@field(view.columns, name));
    }

    view.result = .{
        .paths = @ptrCast(&view.paths),
        .declarations = &view.declarations,
    };

    return &view.result;
}

fn dependencyRows(allocator: std.mem.Allocator, values: []const *const abi.YamlDependency) ![]const ManifestDependency {
    const rows = try allocator.alloc(ManifestDependency, values.len);

    for (values, rows) |value, *row| {
        row.* = .{ .name = value.name, .requirement = value.requirement };
    }

    return rows;
}

fn materializeScopes(allocator: std.mem.Allocator, scratch: std.mem.Allocator, surfaces: anytype, plans: anytype) ![]compiler.project.PackageScope {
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

pub fn validateWithInputs(io: std.Io, allocator: std.mem.Allocator, path: []const u8, scopes: []const compiler.project.PackageScope, inputs: ?*Inputs) !void {
    var registration: Registration = if (inputs) |observed| .{ .inputs = observed } else undefined;
    const observed = &registration;
    const roots = memory.borrowTextColumn("root", scopes);

    const status = rules.workspace_scoped_source.executeIn(allocator, &.{
        .registration = if (inputs != null) @ptrCast(&observed) else null,
        .path = path,
        .roots = @ptrCast(&roots),
        .windows = @import("builtin").os.tag == .windows,
    }, io) catch |err| return if (err == error.ObservationFailure) registration.failure.? else err;

    switch (status) {
        .Valid => {},
        .Outside => return error.UndeclaredPackageSource,
        .Alias => return error.PackageSourceMustUsePhysicalPath,
        .Undeclared => return error.SourceBelongsToUndeclaredPackage,
    }
}
