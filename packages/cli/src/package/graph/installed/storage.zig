const std = @import("std");
const abi = @import("cli_abi").layouts.@"zig:package_graph_host";
const install = @import("../../install/host.zig");
const manifest = @import("../../manifest/input.zig");
const Workspace = @import("../../workspace.zig");
const Inputs = @import("watch_inputs").Inputs;
const pkgs = @import("pkgs");
const package_store = @import("package_store");
const native = @import("../../../cli/sources/effects.zig");

pub const Context = struct {
    members: []const Workspace.Package,
    inputs: ?*Inputs,
    manifests: std.mem.Allocator,
    lock: ?pkgs.Lock = null,
    installed: []@import("../../graph.zig").Package = &.{},
};

pub fn openLock(allocator: std.mem.Allocator, io: std.Io, handle: *const anyopaque, root: []const u8) anyerror!?*const abi.LockHeader {
    const self = native.state(Context, handle);
    const loaded = (try install.loadLock(io, allocator, root, self.inputs)) orelse return null;
    const header = try allocator.create(abi.LockHeader);
    self.lock = loaded.lock;
    header.* = .{ .current = pkgs.workspace.manifest.matchesWorkspace(loaded.lock, self.members), .source = loaded.source };

    return header;
}

pub fn openMapping(allocator: std.mem.Allocator, io: std.Io, handle: *const anyopaque, root: []const u8, path: []const u8) anyerror!?*const abi.Mapping {
    const self = native.state(Context, handle);
    const source = (try install.readLockFile(io, allocator, path, self.inputs)) orelse return null;

    const value = try std.json.parseFromSliceLeaky(struct {
        format_version: u32,
        lock_sha256: []const u8,
        paths: []const []const u8,
    }, allocator, source, .{});

    const packages = self.lock.?.packages;

    self.installed = try allocator.alloc(@import("../../graph.zig").Package, packages.len);
    const is_archive = try allocator.alloc(bool, packages.len);
    const sources = try allocator.alloc([]const u8, packages.len);

    for (packages, is_archive, sources) |package, *archive, *path_or_digest| {
        archive.* = package.source == .archive;
        path_or_digest.* = if (archive.*) package.source.archive.sha256 else package.source.workspace;
    }

    const view = try allocator.create(abi.Mapping);

    view.* = .{
        .version = value.format_version,
        .digest = value.lock_sha256,
        .paths = value.paths,
        .is_archive = is_archive,
        .sources = sources,
        .root = root,
    };

    return view;
}

pub fn verifyReceipt(allocator: std.mem.Allocator, io: std.Io, handle: *const anyopaque, parent: []const u8, digest: []const u8) anyerror!void {
    const self = native.state(Context, handle);
    const receipt = try std.fs.path.join(allocator, &.{ parent, package_store.constants.receipt_file });

    if (self.inputs) |observed| try observed.add(io, receipt);

    try package_store.receipt.verify(io, allocator, parent, digest);
}

pub fn readInstalledArchive(io: std.Io, handle: *const anyopaque, index: u64, path: []const u8) anyerror!bool {
    const self = native.state(Context, handle);
    const row: usize = @intCast(index);
    const data = try manifest.readInstalled(io, self.manifests, path, self.inputs);

    if (!pkgs.workspace.manifest.matches(data, self.lock.?.packages[row])) return false;

    self.installed[row] = .{ .path = "", .manifest = data };

    return true;
}
