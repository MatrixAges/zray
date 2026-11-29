const std = @import("std");
const workspace = @import("../workspace.zig");
const pkgs = @import("pkgs");
pub const maximum_bytes = 32 * 1024 * 1024;
const abi = @import("cli_abi").layouts.@"zig:installation_host";
const Lock = pkgs.Lock;
const memory = @import("zx").memory;
const compare = @import("pkgs_source").workspace_compare;

pub fn publicationLock(allocator: std.mem.Allocator, io: std.Io, configuration: []const u8, previous: ?*const abi.Previous, packages: []const *const abi.Package, dependencies: []const []const []const *const abi.Edge) !?[]const u8 {
    const fresh = if (previous == null) try assembleLock(allocator, packages, dependencies) else null;
    var current = try workspace.load(io, allocator, configuration);

    defer current.deinit();

    if (current.diagnostic != null) return null;

    if (previous) |existing| {
        const paths = memory.borrowTextColumn("path", current.packages);
        const manifests = pkgs.workspace.manifest.Manifests.borrow(&.{"manifest"}, current.packages);

        const ordinal = try compare.executeIn(allocator, &.{
            .manifests = &manifests.input(),
            .locked = @ptrCast(existing.declarations),
            .paths = @ptrCast(&paths),
            .count = current.packages.len,
            .ordinal = 0,
            .local = existing.local,
            .length = existing.local.len,
            .locked_paths = @ptrCast(existing.paths),
        });

        return if (ordinal != null and ordinal.? == current.packages.len) existing.source else null;
    }

    if (!pkgs.workspace.manifest.matchesWorkspace(fresh.?, current.packages)) return null;

    return try std.json.Stringify.valueAlloc(allocator, fresh.?, .{ .whitespace = .indent_2 });
}

fn assembleLock(allocator: std.mem.Allocator, packages: []const *const abi.Package, dependencies: []const []const []const *const abi.Edge) !Lock {
    const rows = try allocator.alloc(Lock.Package, packages.len);

    for (rows, packages, dependencies) |*row, package, batches| {
        var count: usize = 0;

        for (batches) |batch| count += batch.len;

        const edges = try allocator.alloc(Lock.Dependency, count);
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

    const lock: Lock = .{ .format_version = 1, .packages = rows };

    try lock.validate(allocator);

    return lock;
}
