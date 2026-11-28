const std = @import("std");
const host = @import("../host.zig");
const manifest_input = @import("../../manifest/input.zig");
const fresh = @import("storage.zig");
const pkgs = @import("pkgs");
const abi = @import("cli_abi").layouts.@"zig:installation_host";

fn releaseOf(value: *const abi.Release, source: []const u8) pkgs.Index.Release {
    return .{ .version = value.version, .archive = source, .sha256 = value.sha256 };
}

pub fn fetchArchive(allocator: std.mem.Allocator, io: std.Io, handle: *const anyopaque, base: []const u8, cache: []const u8, offline: bool, source: []const u8, release: *const abi.Release) host.Error![]const u8 {
    const session = host.Context.get(handle);

    return @import("package_store").prepare(io, allocator, releaseOf(release, source), base, cache, offline) catch |err| session.fail(err);
}

pub fn readArchive(handle: *const anyopaque, path: []const u8) host.Error!*const abi.ArchiveIdentity {
    const build = fresh.State.get(handle);
    const session = build.session;
    const allocator = session.allocator;
    const manifest = manifest_input.readInstalled(session.io, allocator, path, null) catch |err| return session.fail(err);
    build.archive_manifest = manifest;

    build.archive_identity = .{
        .name = manifest.name,
        .version = manifest.version,
        .has_workspace = manifest.workspace != null,
    };

    return &build.archive_identity;
}

pub fn recordArchive(handle: *const anyopaque, source: []const u8, digest: []const u8) host.Error!u64 {
    const build = fresh.State.get(handle);
    const session = build.session;
    const allocator = session.allocator;
    const data = &build.archive_manifest;
    const row = build.packages.items.len;

    build.packages.append(allocator, .{
        .name = data.name,
        .version = data.version,
        .source = .{ .archive = .{ .archive = source, .sha256 = digest } },
        .dependencies = &.{},
    }) catch |err| return session.fail(err);

    build.archive_declarations.append(allocator, .{ .dependencies = data.dependencies, .dev_dependencies = data.dev_dependencies }) catch |err| return session.fail(err);

    return row;
}
