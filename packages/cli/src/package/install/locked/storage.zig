const std = @import("std");
const host = @import("../host.zig");
const manifest = @import("../../manifest/input.zig");
const pkgs = @import("pkgs");

pub fn verifyLockedManifest(handle: *const anyopaque, row: u64, path: []const u8) host.Error!void {
    const self = host.Context.get(handle);
    var scratch = std.heap.ArenaAllocator.init(std.heap.smp_allocator);

    defer scratch.deinit();

    const memory = scratch.allocator();
    const data = manifest.readInstalled(self.io, memory, path, null) catch |err| return self.fail(err);

    if (!pkgs.workspace.manifest.matches(data, self.lock.?.lock.packages[@intCast(row)])) return self.fail(error.InstalledManifestDoesNotMatchLock);
}
