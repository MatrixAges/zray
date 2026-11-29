const std = @import("std");
const pkgs = @import("pkgs");
const memory = @import("zx").memory;
const arguments = @import("cli_source").package_install;
pub const Options = std.meta.Child(arguments.Output);
pub const usage = "zxc pkg install [pkg.yaml] [--index index.json] [--offline] [--frozen-lockfile]\n";
const rule = @import("cli_source").workflow;
const Store0 = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));
const Store1 = std.meta.Child(@FieldType(rule.zx_pending, "store_1"));

const StoreHost = struct {
    store_0: *Store0,
    store_1: *Store1,
    pub fn commit(self: *StoreHost, pending: anytype) error{}!void {
        if (pending.store_0) |next| self.store_0.* = next;
        if (pending.store_1) |next| self.store_1.* = next;
    }
};

fn emptyStore(comptime State: type) std.meta.Child(State) {
    if (comptime @hasField(std.meta.Child(State), "identities")) {
        return .{
            .index = &.{ .keys = &.{}, .values = &.{}, .buckets = &.{} },
            .identities = &.{},
        };
    }

    return .{ .packages = &.{}, .dependencies = &.{} };
}

pub fn run(io: std.Io, allocator: std.mem.Allocator, args: []const []const u8, environment: *const std.process.Environ.Map, output: *std.Io.Writer, errors: *std.Io.Writer) !bool {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const temporary = arena.allocator();
    const options = try arguments.executeIn(temporary, args);

    if (!options.valid) {
        try errors.writeAll(usage);

        return false;
    }

    const count = install(io, temporary, options.*, environment) catch |err| {
        if (err == error.OutOfMemory) return err;
        try errors.print("{s}: install: {s}\n", .{ options.path, @errorName(err) });

        return false;
    };

    try output.print("Installed {d} packages; pkg.lock.json is up to date.\n", .{count});

    return true;
}

fn install(io: std.Io, allocator: std.mem.Allocator, options: Options, environment: *const std.process.Environ.Map) !usize {
    const host = @import("install/host.zig");
    const root = try std.Io.Dir.cwd().realPathFileAlloc(io, std.fs.path.dirname(options.path) orelse ".", allocator);
    var workspace = try @import("workspace.zig").load(io, allocator, options.path);

    defer workspace.deinit();

    if (workspace.diagnostic != null) return error.InvalidWorkspace;

    const cache = try @import("toolchain_cache").root(allocator, environment);
    const previous = try @import("install/locked/storage.zig").loadLock(io, allocator, root);
    const reuse = if (previous) |lock| pkgs.workspace.manifest.matchesWorkspace(lock.lock, workspace.packages) else false;
    const packages: []const pkgs.Lock.Package = if (reuse) previous.?.lock.packages else &.{};
    const locked_workspace = try allocator.alloc(?[]const u8, packages.len);
    const local = try allocator.alloc(u8, packages.len);

    for (locked_workspace, local, packages) |*path, *flag, package| {
        path.* = if (package.source == .workspace) package.source.workspace else null;
        flag.* = @intFromBool(path.* != null);
    }

    var sample: pkgs.Lock.Package = undefined;
    sample.source = .{ .workspace = undefined };
    const locked_paths = memory.borrowProjectedText(packages, &sample, &sample.source.workspace);
    sample.source = .{ .archive = undefined };

    const names = memory.borrowTextColumn("name", packages);
    const versions = memory.borrowTextColumn("version", packages);
    const sources = memory.borrowProjectedText(packages, &sample, &sample.source.archive.archive);
    const digests = memory.borrowProjectedText(packages, &sample, &sample.source.archive.sha256);
    const edge_names = memory.borrowListColumn([]const u8, "dependencies", "name", packages);
    const requirements = memory.borrowListColumn([]const u8, "dependencies", "requirement", packages);
    const kinds = memory.borrowListColumn(bool, "dependencies", "development", packages);
    const members = pkgs.workspace.Members.manifests(workspace.packages);
    const declarations = pkgs.workspace.manifest.Manifests.borrow(&.{"manifest"}, workspace.packages);
    const Input = std.meta.Child(rule.Input);
    const Existing = std.meta.Child(std.meta.Child(@FieldType(Input, "previous")));

    const previous_view: Existing = .{
        .source = if (reuse) previous.?.source else "",
        .paths = @ptrCast(&locked_paths),
        .local = local,
        .declarations = &.{
            .names = @ptrCast(&names),
            .versions = @ptrCast(&versions),
            .edge_names = @ptrCast(&edge_names),
            .requirements = @ptrCast(&requirements),
            .kinds = @ptrCast(&kinds),
        },
    };

    const initial_0 = emptyStore(Store0);
    const initial_1 = emptyStore(Store1);
    var store_0: Store0 = &initial_0;
    var store_1: Store1 = &initial_1;
    var store: StoreHost = .{ .store_0 = &store_0, .store_1 = &store_1 };

    const result = try rule.executeIn(allocator, &.{
        .configuration = options.path,
        .index = options.index,
        .fetch = &.{ .cache = cache, .offline = options.offline },
        .members = members.count,
        .member_views = &.{
            .names = @ptrCast(&members.names),
            .paths = @ptrCast(&members.paths),
            .versions = @ptrCast(&members.versions),
            .count = members.count,
            .local = &.{},
        },
        .workspace_declarations = &.{
            .production_names = @ptrCast(&declarations.production_names),
            .production_requirements = @ptrCast(&declarations.production_requirements),
            .development_names = @ptrCast(&declarations.development_names),
            .development_requirements = @ptrCast(&declarations.development_requirements),
        },
        .previous = if (reuse) &previous_view else null,
        .maximum_edges = pkgs.Lock.maximum_dependencies,
        .maximum_packages = pkgs.Lock.maximum_packages,
        .maximum_bytes = host.maximum_bytes,
        .root = root,
        .has_lock = previous != null,
        .locked_workspace = locked_workspace,
        .locked_archives = &.{
            .names = @ptrCast(&names),
            .versions = @ptrCast(&versions),
            .sources = @ptrCast(&sources),
            .digests = @ptrCast(&digests),
        },
        .frozen = options.frozen,
    }, &store, io);

    return switch (result.status) {
        .Installed => @intCast(result.count.?),
        .LockFileMissing => error.LockFileMissing,
        .LockFileOutdated => error.LockFileOutdated,
        .WorkspaceChangedDuringInstall => error.WorkspaceChangedDuringInstall,
        .LockChangedDuringInstall => error.LockChangedDuringInstall,
        .PackageInstallationTooLarge => error.PackageInstallationTooLarge,
        .PackageArchiveIdentityMismatch => error.PackageArchiveIdentityMismatch,
        .ArchiveContainsWorkspace => error.ArchiveContainsWorkspace,
        .InvalidLockPackageCount => error.InvalidLockPackageCount,
        .InstalledManifestMissing => error.FileNotFound,
        .InvalidInstalledManifest => error.InvalidInstalledManifest,
        .InstalledManifestDoesNotMatchLock => error.InstalledManifestDoesNotMatchLock,
    };
}
