const std = @import("std");
const pkgs = @import("pkgs");
const memory = @import("zx").memory;
const arguments = @import("cli_source").package_install;
pub const Options = std.meta.Child(arguments.Output);
pub const usage = "zxc pkg install [pkg.yaml] [--index index.json] [--offline] [--frozen-lockfile]\n";
const rule = @import("cli_source").workflow;
const ArchiveStore = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

const StoreHost = struct {
    store_0: *ArchiveStore,
    pub fn commit(self: *StoreHost, pending: anytype) error{}!void {
        if (pending.store_0) |next| self.store_0.* = next;
    }
};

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
    const files = @import("install/files.zig");
    var failure: ?anyerror = null;
    var session = try host.Context.init(io, allocator, options, environment, &failure);
    const previous = try files.load(io, allocator, session.root, null);

    if (previous) |lock| session.lock = .{ .lock = lock.lock, .source = lock.source };

    const reuse = if (previous) |lock| pkgs.workspace.manifest.matchesWorkspace(lock.lock, session.members) else false;
    const packages: []const pkgs.Lock.Package = if (reuse) session.lock.?.lock.packages else &.{};
    const locked_workspace = try allocator.alloc(?[]const u8, packages.len);

    for (locked_workspace, packages) |*path, package| {
        path.* = if (package.source == .workspace) package.source.workspace else null;
    }

    var sample: pkgs.Lock.Package = undefined;
    sample.source = .{ .archive = undefined };

    const names = memory.borrowTextColumn("name", packages);
    const versions = memory.borrowTextColumn("version", packages);
    const sources = memory.borrowProjectedText(packages, &sample, &sample.source.archive.archive);
    const digests = memory.borrowProjectedText(packages, &sample, &sample.source.archive.sha256);
    const reference = &session;

    var archives: ArchiveStore = &.{
        .index = &.{ .keys = &.{}, .values = &.{}, .buckets = &.{} },
        .identities = &.{},
    };

    var store: StoreHost = .{ .store_0 = &archives };

    const result = rule.executeIn(allocator, &.{
        .session = @ptrCast(&reference),
        .fetch = &.{ .cache = session.cache, .offline = options.offline },
        .members = session.members.len,
        .maximum_edges = pkgs.Lock.maximum_dependencies,
        .maximum_packages = pkgs.Lock.maximum_packages,
        .maximum_bytes = files.maximum_bytes,
        .root = session.root,
        .has_lock = previous != null,
        .locked_workspace = locked_workspace,
        .locked_archives = &.{
            .names = @ptrCast(&names),
            .versions = @ptrCast(&versions),
            .sources = @ptrCast(&sources),
            .digests = @ptrCast(&digests),
        },
        .reuse = reuse,
        .frozen = options.frozen,
    }, &store, io) catch |err| switch (err) {
        error.InstallHostFailure => return failure.?,
        else => return err,
    };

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
    };
}
