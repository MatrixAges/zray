const std = @import("std");
const Inputs = @import("watch_inputs").Inputs;
const source = @import("manifest.zig");
const Manifest = @import("manifest/model.zig").Manifest;
const rules = @import("cli_source");
const Entry = rules.workspace_collect;
pub const Package = struct { path: []const u8, manifest: Manifest };

pub fn initialStore(comptime Pointer: type) std.meta.Child(Pointer) {
    const T = std.meta.Child(Pointer);

    if (comptime @hasField(T, "manifests")) {
        return .{ .paths = &.{}, .manifests = &.{} };
    }

    if (comptime @hasField(T, "paths")) {
        return .{ .paths = &.{} };
    }

    return .{ .names = &.{}, .locations = &.{} };
}

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    root: []const u8 = "",
    packages: []const Package = &.{},
    diagnostic: ?[]const u8 = null,
    pub fn deinit(self: *Result) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

pub fn load(io: std.Io, allocator: std.mem.Allocator, path: []const u8) !Result {
    return loadPrepared(io, allocator, .{ .path = path });
}

pub const Request = struct {
    path: []const u8,
    inputs: ?*Inputs = null,
    manifests: ?std.mem.Allocator = null,
};

pub fn loadPrepared(io: std.Io, allocator: std.mem.Allocator, request: Request) !Result {
    var result: Result = .{ .arena = .init(allocator) };

    errdefer result.deinit();

    result.packages = collect(io, &result, request) catch |err| {
        if (err == error.OutOfMemory) return err;
        if (result.diagnostic == null) result.diagnostic = try std.fmt.allocPrint(result.arena.allocator(), "{s}: {s}", .{ request.path, @errorName(err) });

        return result;
    };

    return result;
}

fn collect(io: std.Io, result: *Result, request: Request) ![]const Package {
    const allocator = result.arena.allocator();
    const manifests = request.manifests orelse allocator;
    const observation = if (request.inputs) |inputs| inputs.context() else undefined;
    var store_arena = std.heap.ArenaAllocator.init(result.arena.child_allocator);

    defer store_arena.deinit();

    const execution = Inputs.executionAllocator(request.inputs, store_arena.allocator());
    var host = try Inputs.StoreHost(Entry, initialStore).init(execution, request.inputs);

    const outcome = try Entry.executeIn(execution, &.{
        .registration = if (request.inputs != null) &observation else null,
        .path = request.path,
        .member = null,
        .root = null,
    }, &host, io);

    if (outcome.diagnostic) |message| {
        result.diagnostic = try allocator.dupe(u8, message);

        return error.InvalidWorkspace;
    }

    const snapshot = outcome.snapshot.?;
    const members = snapshot.members;
    const packages = try allocator.alloc(Package, members.paths.len + 1);
    result.root = try allocator.dupe(u8, snapshot.root);

    packages[0] = .{
        .path = rules.workspace_constants.@"zx.constants".root_path,
        .manifest = try source.materialize(manifests, snapshot.known.manifest, true),
    };

    for (members.paths, members.manifests, packages[1..]) |path, data, *package| {
        package.* = .{
            .path = try allocator.dupe(u8, path),
            .manifest = try source.materialize(manifests, data.manifest, true),
        };
    }

    return packages;
}

pub const parsePackageManifest = source.parsePackageManifest;
pub const scanManifestLayout = source.scanManifestLayout;
