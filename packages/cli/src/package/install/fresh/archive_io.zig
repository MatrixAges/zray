const std = @import("std");
const manifest_input = @import("../../manifest.zig");
const fresh = @import("storage.zig");
const pkgs = @import("pkgs");
const abi = @import("cli_abi").layouts.@"zig:installation_host";

fn releaseOf(value: *const abi.Release, source: []const u8) pkgs.Index.Release {
    return .{ .version = value.version, .archive = source, .sha256 = value.sha256 };
}

pub fn fetchArchive(allocator: std.mem.Allocator, io: std.Io, base: []const u8, cache: []const u8, offline: bool, source: []const u8, release: *const abi.Release) ![]const u8 {
    return @import("package_store").prepare(io, allocator, releaseOf(release, source), base, cache, offline);
}

pub fn readArchive(allocator: std.mem.Allocator, io: std.Io, path: []const u8) !*const abi.ArchiveIdentity {
    const manifest = try manifest_input.readInstalled(io, allocator, path, null);

    const archive = try allocator.create(struct {
        declarations: fresh.BorrowedDeclarations,
        identity: abi.ArchiveIdentity,
    });

    archive.declarations.init(&manifest);

    archive.identity = .{
        .name = manifest.name,
        .version = manifest.version,
        .has_workspace = manifest.workspace != null,
        .declarations = &archive.declarations.view,
    };

    return &archive.identity;
}
