const std = @import("std");
const abi = @import("cli_abi").layouts.@"zig:package_graph_host";
const files = @import("../../install/files.zig");
const manifest = @import("../../manifest/input.zig");
const pkgs = @import("pkgs");
const host = @import("../host.zig");
const store = @import("package_store");

pub fn openLock(allocator: std.mem.Allocator, handle: *const anyopaque, root: []const u8) host.Error!?bool {
    const self = host.Context.get(handle);
    const loaded = (files.load(self.io, allocator, root, self.inputs) catch |err| return self.fail(err)) orelse return null;

    self.lock = loaded;

    return pkgs.workspace.manifest.matchesWorkspace(loaded.lock, self.members);
}

pub fn openMapping(allocator: std.mem.Allocator, handle: *const anyopaque, root: []const u8) host.Error!?*const abi.Mapping {
    const self = host.Context.get(handle);
    const lock = self.lock.?;
    const loaded = (files.readMapping(self.io, allocator, root, lock, self.inputs) catch |err| return self.fail(err)) orelse return null;
    const packages = lock.lock.packages;
    self.installed = allocator.alloc(@import("../../graph.zig").Package, packages.len) catch |err| return self.fail(err);
    const is_archive = allocator.alloc(bool, packages.len) catch |err| return self.fail(err);
    const sources = allocator.alloc([]const u8, packages.len) catch |err| return self.fail(err);

    for (packages, is_archive, sources) |package, *archive, *source| {
        archive.* = package.source == .archive;
        source.* = if (archive.*) package.source.archive.sha256 else package.source.workspace;
    }

    const expected = allocator.dupe(u8, &loaded.expected) catch |err| return self.fail(err);
    const view = allocator.create(abi.Mapping) catch |err| return self.fail(err);

    view.* = .{
        .version = loaded.value.format_version,
        .digest = loaded.value.lock_sha256,
        .expected = expected,
        .paths = loaded.value.paths,
        .is_archive = is_archive,
        .sources = sources,
        .root = root,
    };

    return view;
}

pub fn verifyReceipt(allocator: std.mem.Allocator, handle: *const anyopaque, parent: []const u8, digest: []const u8) host.Error!void {
    const self = host.Context.get(handle);
    const io = self.io;
    const receipt = std.fs.path.join(allocator, &.{ parent, store.constants.receipt_file }) catch |err| return self.fail(err);

    if (self.inputs) |observed| observed.add(io, receipt) catch |err| return self.fail(err);

    var directory = std.Io.Dir.cwd().openDir(io, parent, .{ .follow_symlinks = false }) catch |err| return self.fail(err);

    defer directory.close(io);
    store.receipt.verify(io, allocator, directory, digest) catch |err| return self.fail(err);
}

pub fn readInstalledArchive(handle: *const anyopaque, index: u64, directory: []const u8, path: []const u8) host.Error!bool {
    const self = host.Context.get(handle);
    const row: usize = @intCast(index);
    const data = manifest.readInstalled(self.io, self.manifests, path, self.inputs) catch |err| return self.fail(err);

    if (!pkgs.workspace.manifest.matches(data, self.lock.?.lock.packages[row])) return false;

    self.installed[row] = .{ .path = directory, .manifest = data };

    return true;
}
