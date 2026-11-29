const std = @import("std");
const Inputs = @import("watch_inputs").Inputs;
const source = @import("manifest.zig");
const Manifest = @import("manifest/model.zig").Manifest;
const rules = @import("cli_source");
const Registration = @import("watch_inputs").observation.registration.Context;
const layouts = @import("cli_abi").layouts.@"zig:package_workspace_host";
const Entry = rules.workspace_collect;
const constants = rules.workspace_constants.@"zx.constants";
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

fn initEmptyStore(comptime Pointer: type) std.meta.Child(Pointer) {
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
    root: ?source.Known = null,
    member: ?source.Known = null,
};

pub fn loadPrepared(io: std.Io, allocator: std.mem.Allocator, request: Request) !Result {
    var result: Result = .{ .arena = .init(allocator) };

    errdefer result.deinit();

    if (request.inputs) |observed| try observed.add(io, request.path);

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

    const path = request.path;
    const parent = std.fs.path.dirname(path) orelse constants.root_path;
    result.root = try std.Io.Dir.cwd().realPathFileAlloc(io, parent, allocator);

    const root = try read(io, result, path, request.inputs, manifests, request.root);
    const store_0_value = initEmptyStore(Store0);
    const store_1_value = initEmptyStore(Store1);
    const store_2_value = initEmptyStore(Store2);
    var store_0: Store0 = &store_0_value;
    var store_1: Store1 = &store_1_value;
    var store_2: Store2 = &store_2_value;
    var host: StoreHost = .{ .store_0 = &store_0, .store_1 = &store_1, .store_2 = &store_2 };
    const temporary = store_arena.allocator();

    const outcome = Entry.execute(&store_arena, &.{
        .root = result.root,
        .registration = if (request.inputs != null) @ptrCast(&observed) else null,
        .known = if (request.member) |member| &.{
            .path = member.file.path,
            .physical = member.file.physical,
            .manifest = try source.view(temporary, member.data),
        } else null,
        .patterns = if (root.workspace) |workspace| workspace.packages else &.{},
        .root_name = root.name,
        .path = path,
    }, &host, io) catch |err| return if (err == error.ObservationFailure) registration.failure.? else err;

    if (outcome.diagnostic) |message| {
        result.diagnostic = try allocator.dupe(u8, message);

        return error.InvalidWorkspace;
    }

    const packages = try allocator.alloc(Package, outcome.paths.len + 1);

    packages[0] = .{ .path = constants.root_path, .manifest = root };

    for (outcome.paths, outcome.manifests, packages[1..]) |member, data, *package| {
        const reused = if (request.member) |known| known.matches(.{ .path = data.path, .physical = data.physical }) else false;

        package.* = .{
            .path = try allocator.dupe(u8, member),
            .manifest = if (reused) request.member.?.data else try source.materialize(manifests, data.manifest, true),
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

pub fn locateMember(allocator: std.mem.Allocator, io: std.Io, root: []const u8, path: []const u8) !?*const layouts.ManifestLocation {
    const physical = std.Io.Dir.cwd().realPathFileAlloc(io, path, allocator) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };

    const relative = try std.fs.path.relative(allocator, root, null, root, physical);
    var scratch = std.heap.FixedBufferAllocator.init(&.{});

    const within = rules.workspace_manifest_within.executeValue(scratch.allocator(), .{
        .path = relative,
        .absolute = std.fs.path.isAbsolute(relative),
    }) catch unreachable;

    const location = try allocator.create(layouts.ManifestLocation);

    location.* = .{ .physical = physical, .within = within };

    return location;
}

pub const readPackageFile = source.readPackageFile;
pub const parsePackageManifest = source.parsePackageManifest;

fn read(io: std.Io, result: *Result, path: []const u8, inputs: ?*Inputs, manifests: std.mem.Allocator, known: ?source.Known) !Manifest {
    const allocator = result.arena.allocator();
    const file = try source.locate(io, allocator, path, inputs);
    const relative = try std.fs.path.relative(allocator, result.root, null, result.root, file.physical);
    var scratch = std.heap.FixedBufferAllocator.init(&.{});

    const within = rules.workspace_manifest_within.executeValue(scratch.allocator(), .{
        .path = relative,
        .absolute = std.fs.path.isAbsolute(relative),
    }) catch unreachable;

    if (!within) {
        result.diagnostic = try std.fmt.allocPrint(allocator, "{s}: manifest escapes the workspace root", .{path});

        return error.InvalidWorkspace;
    }

    if (known) |prepared| {
        if (prepared.matches(file)) return prepared.data;
    }

    return switch (try source.decode(io, manifests, file, inputs)) {
        .data => |data| data,
        .diagnostic => |issue| {
            result.diagnostic = try source.diagnostic(allocator, path, issue);

            return error.InvalidWorkspace;
        },
    };
}

pub fn portablePath(allocator: std.mem.Allocator, path: []const u8) std.mem.Allocator.Error![]const u8 {
    return rules.workspace_portable_path.executeValue(allocator, path) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => unreachable,
    };
}
