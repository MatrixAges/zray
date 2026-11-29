const std = @import("std");
const Inputs = @import("watch_inputs").Inputs;
const source = @import("manifest.zig");
const Manifest = @import("manifest/model.zig").Manifest;
const rules = @import("cli_source");
const Registration = @import("watch_inputs").observation.registration.Context;
const Entry = rules.workspace_collect;
const Pending = Entry.zx_pending;
const Store2 = std.meta.Child(@FieldType(Pending, "store_2"));
const Store0 = std.meta.Child(@FieldType(Pending, "store_0"));
const Store1 = std.meta.Child(@FieldType(Pending, "store_1"));
pub const Package = struct { path: []const u8, manifest: Manifest };

const StoreHost = struct {
    store_0: *Store0,
    store_1: *Store1,
    store_2: *Store2,
    pub fn commit(self: *StoreHost, pending: anytype) error{}!void {
        if (pending.store_0) |next| self.store_0.* = next;
        if (pending.store_1) |next| self.store_1.* = next;
        if (pending.store_2) |next| self.store_2.* = next;
    }
};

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
    var registration: Registration = if (request.inputs) |inputs| .{ .inputs = inputs } else undefined;
    const observed = &registration;
    var store_arena = std.heap.ArenaAllocator.init(result.arena.child_allocator);

    defer store_arena.deinit();

    const store_0_value = initialStore(Store0);
    const store_1_value = initialStore(Store1);
    const store_2_value = initialStore(Store2);
    var store_0: Store0 = &store_0_value;
    var store_1: Store1 = &store_1_value;
    var store_2: Store2 = &store_2_value;
    var host: StoreHost = .{ .store_0 = &store_0, .store_1 = &store_1, .store_2 = &store_2 };

    const outcome = Entry.execute(&store_arena, &.{
        .registration = if (request.inputs != null) @ptrCast(&observed) else null,
        .path = request.path,
        .member = null,
        .root = null,
    }, &host, io) catch |err| return if (err == error.ObservationFailure) registration.failure.? else err;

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

pub fn listWorkspaceDirectories(allocator: std.mem.Allocator, io: std.Io, path: []const u8) ![]const []const u8 {
    const dir = try std.Io.Dir.openDirAbsolute(io, path, .{ .iterate = true });

    defer dir.close(io);

    var iterator = dir.iterate();
    var children: std.ArrayList([]const u8) = .empty;

    while (try iterator.next(io)) |entry| {
        if (entry.kind == .directory) try children.append(allocator, try allocator.dupe(u8, entry.name));
    }

    return children.toOwnedSlice(allocator);
}

pub fn physicalPackagePath(allocator: std.mem.Allocator, io: std.Io, path: []const u8) !?[]const u8 {
    return std.Io.Dir.cwd().realPathFileAlloc(io, path, allocator) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
}

pub const readPackageFile = source.readPackageFile;
pub const parsePackageManifest = source.parsePackageManifest;

pub fn hasPackageManifest(io: std.Io, path: []const u8) std.Io.Dir.AccessError!bool {
    std.Io.Dir.cwd().access(io, path, .{}) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };

    return true;
}
