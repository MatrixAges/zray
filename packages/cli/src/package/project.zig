const std = @import("std");
const Inputs = @import("watch_inputs").Inputs;
const compiler = @import("compiler");
const discover = @import("discover.zig");
const graph = @import("graph.zig");
const Manifest = @import("manifest/model.zig").Manifest;
const effects = @import("../cli/sources/effects.zig");
const Error = effects.Error;
const rules = @import("cli_source");
pub const scope = @import("project/scope.zig");

pub const Result = struct {
    scopes: []compiler.project.PackageScope = &.{},
    manifests: []const Manifest = &.{},
    entry: ?[]const u8 = null,
    owner: ?usize = null,
    diagnostic: ?[]const u8 = null,
};

pub const State = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    scratch: std.mem.Allocator,
    entry: []const u8,
    inputs: ?*Inputs,
    search: discover.Search = .{},
    discovered: discover.Result = .{},
    graph: ?graph.Result = null,
    columns: scope.Columns = undefined,
    result: Result = .{},
    failure: effects.Failure = .{},
    pub fn get(handle: *const anyopaque) *State {
        return effects.state(State, handle);
    }
};

const Entry = rules.workspace_project;
const StoreState = std.meta.Child(@FieldType(Entry.zx_pending, "store_0"));

const StoreHost = struct {
    store_0: *StoreState,
    pub fn commit(self: *StoreHost, pending: anytype) error{}!void {
        if (pending.store_0) |next| self.store_0.* = next;
    }
};

pub fn loadWithInputs(io: std.Io, allocator: std.mem.Allocator, scratch: std.mem.Allocator, entry: []const u8, config_path: ?[]const u8, inputs: ?*Inputs) !Result {
    var state: State = .{
        .io = io,
        .allocator = allocator,
        .scratch = scratch,
        .entry = entry,
        .inputs = inputs,
    };

    defer state.discovered.deinit();
    defer if (state.graph) |*loaded| loaded.deinit();

    const reference = &state;
    const initial: std.meta.Child(StoreState) = .{ .items = &.{}, .roots = &.{} };
    var surfaces: StoreState = &initial;
    var stores: StoreHost = .{ .store_0 = &surfaces };

    const outcome = Entry.executeIn(scratch, &.{
        .project = @ptrCast(&reference),
        .config_path = config_path,
        .entry = entry,
        .windows = @import("builtin").os.tag == .windows,
    }, &stores, io) catch |err| return state.failure.unwrap(err);

    if (outcome.owner) |owner| {
        const bindings = outcome.bindings.?;
        const scopes = try scope.materialize(allocator, scratch, bindings.surfaces, bindings.plans);

        try publishProject(&state, scopes, owner, outcome.entry.?);
    } else if (outcome.diagnostic) |message| {
        state.result.diagnostic = try allocator.dupe(u8, message);
    } else if (outcome.outside_package) {
        state.result.diagnostic = rules.workspace_project_constants.@"zx.constants".outside_package;
    }

    return state.result;
}

pub fn findProjectConfiguration(handle: *const anyopaque) Error!?[]const u8 {
    const self = State.get(handle);

    self.discovered = discover.find(self) catch |err| return self.failure.save(err);

    if (self.discovered.diagnostic) |message| {
        self.result.diagnostic = self.allocator.dupe(u8, message) catch |err| return self.failure.save(err);

        return null;
    }

    return self.discovered.path;
}

pub fn loadProjectGraph(handle: *const anyopaque, path: []const u8) Error!?*const scope.Graph {
    const self = State.get(handle);

    self.graph = graph.loadPrepared(self.io, std.heap.smp_allocator, .{
        .path = path,
        .inputs = self.inputs,
        .manifests = self.allocator,
        .root = self.discovered.root,
    }, if (self.discovered.members) |*members| members else null) catch |err| return self.failure.save(err);

    if (self.graph.?.diagnostic) |message| {
        self.result.diagnostic = self.allocator.dupe(u8, message) catch |err| return self.failure.save(err);

        return null;
    }

    self.columns.init(self.scratch, &self.graph.?) catch |err| return self.failure.save(err);

    return &self.columns.view;
}

fn publishProject(self: *State, scopes: []compiler.project.PackageScope, owner: u64, entry: []const u8) !void {
    const manifests = try self.scratch.alloc(Manifest, scopes.len);

    for (self.graph.?.packages, manifests) |package, *manifest| manifest.* = package.manifest;

    self.result = .{ .scopes = scopes, .manifests = manifests, .entry = try self.allocator.dupe(u8, entry), .owner = @intCast(owner) };
}
