const std = @import("std");
const Inputs = @import("watch_inputs").Inputs;
const compiler = @import("compiler");
const source = @import("manifest.zig");
const Manifest = @import("manifest/model.zig").Manifest;
const memory = @import("zx").memory;
const rules = @import("cli_source");
const Entry = rules.workspace_project;
const Pending = Entry.zx_pending;

pub const Result = struct {
    scopes: []compiler.project.PackageScope = &.{},
    manifests: []const Manifest = &.{},
    entry: ?[]const u8 = null,
    owner: ?usize = null,
    diagnostic: ?[]const u8 = null,
};

fn errorPath(host: *const Inputs.StoreHost(Entry, initial)) ?[]const u8 {
    inline for (@typeInfo(Pending).@"struct".field_names) |field| {
        const current = @field(host, field).*;

        if (comptime @hasField(std.meta.Child(@TypeOf(current)), "workspace_path")) return current.workspace_path;
    }

    @compileError("Project discovery Store is missing");
}

fn initial(comptime Pointer: type) std.meta.Child(Pointer) {
    const T = std.meta.Child(Pointer);

    if (comptime @hasField(T, "workspace_path")) return .{ .nearest = null, .workspace_path = null };
    if (comptime @hasField(T, "items")) return .{ .items = &.{}, .roots = &.{} };

    return initialWorkspaceStore(Pointer);
}

pub fn loadWithInputs(io: std.Io, allocator: std.mem.Allocator, scratch: std.mem.Allocator, entry: []const u8, config_path: ?[]const u8, inputs: ?*Inputs) !Result {
    const observation = if (inputs) |tracking| tracking.context() else undefined;
    const execution = Inputs.executionAllocator(inputs, scratch);
    var stores = try Inputs.StoreHost(Entry, initial).init(execution, inputs);

    const outcome = Entry.executeIn(execution, &.{
        .registration = if (inputs != null) &observation else null,
        .config_path = config_path,
        .entry = entry,
        .limit = std.math.maxInt(usize),
        .windows = @import("builtin").os.tag == .windows,
    }, &stores, io) catch |err| {
        if (err != error.OutOfMemory) {
            if (errorPath(&stores)) |path| {
                return .{ .diagnostic = try std.fmt.allocPrint(allocator, "{s}: {s}", .{ path, @errorName(err) }) };
            }
        }

        return err;
    };

    if (outcome.diagnostic) |message| return .{ .diagnostic = try allocator.dupe(u8, message) };

    const owner = outcome.owner orelse return .{};
    const bindings = outcome.bindings.?;
    const planned = try rules.workspace_project_scopes.executeIn(allocator, &.{ .surfaces = bindings.surfaces, .plans = bindings.plans });
    const scopes = try allocator.alloc(compiler.project.PackageScope, planned.len);

    for (planned, scopes) |scope, *target| {
        target.* = .{ .root = scope.root, .packages = try @import("zx").columns.bridge([]const compiler.project.Package, allocator, scope.packages) };
    }

    const data = outcome.manifests.?;
    const manifests = try scratch.alloc(Manifest, data.len);

    for (data, manifests) |manifest, *target| target.* = try source.materialize(allocator, manifest, true);

    return .{ .scopes = scopes, .manifests = manifests, .entry = try allocator.dupe(u8, outcome.entry.?), .owner = @intCast(owner) };
}

pub fn validateWithInputs(io: std.Io, allocator: std.mem.Allocator, path: []const u8, scopes: []const compiler.project.PackageScope, inputs: ?*Inputs) !void {
    const observation = if (inputs) |tracking| tracking.context() else undefined;
    const roots = memory.borrowTextColumn("root", scopes);
    const scoped = rules.workspace_scoped_source;
    const execution = Inputs.executionAllocator(inputs, allocator);
    var host = try Inputs.StoreHost(scoped, null).init(execution, inputs);

    const status = try scoped.executeIn(execution, &.{
        .registration = if (inputs != null) &observation else null,
        .path = path,
        .roots = @ptrCast(&roots),
        .windows = @import("builtin").os.tag == .windows,
    }, &host, io);

    switch (status) {
        .Valid => {},
        .Missing => unreachable,
        .Outside => return error.UndeclaredPackageSource,
        .Alias => return error.PackageSourceMustUsePhysicalPath,
        .Undeclared => return error.SourceBelongsToUndeclaredPackage,
    }
}

pub fn initialWorkspaceStore(comptime Pointer: type) std.meta.Child(Pointer) {
    const T = std.meta.Child(Pointer);

    if (comptime @hasField(T, "manifests")) {
        return .{ .paths = &.{}, .manifests = &.{} };
    }

    if (comptime @hasField(T, "paths")) {
        return .{ .paths = &.{} };
    }

    return .{ .names = &.{}, .locations = &.{} };
}
