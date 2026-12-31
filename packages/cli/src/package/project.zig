const std = @import("std");
const Inputs = @import("watch_inputs").Inputs;
const compiler = @import("compiler");
const Manifest = @import("cli_abi").layouts.@"zig:package_workspace_host".ManifestData;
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

        if (comptime @hasField(@import("zx").facade.DerefOne(@TypeOf(current)), "workspace_path")) return current.workspace_path;
    }

    @compileError("Project discovery Store is missing");
}

fn initial(comptime T: type) T {
    if (comptime @hasField(T, "workspace_path")) return .{ .nearest = null, .workspace_path = null };
    if (comptime @hasField(T, "items")) return .{ .items = &.{}, .roots = &.{} };

    return initialWorkspaceStore(T);
}

pub fn loadWithInputs(io: std.Io, allocator: std.mem.Allocator, scratch: std.mem.Allocator, entry: []const u8, config_path: ?[]const u8, inputs: ?*Inputs) !Result {
    const observation = if (inputs) |tracking| tracking.context() else undefined;
    const execution = Inputs.executionAllocator(inputs, scratch);
    var stores = try Inputs.StoreHost(Entry, initial).init(execution, inputs);

    const outcome = Entry.executeIn(execution, .{
        .registration = if (inputs != null) observation else null,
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

    const project_result = @import("zx").facade.Operation(rules.scopes_ops, "ProjectResult", "project_result");
    const publication = try project_result.executeIn(allocator, outcome);
    const scopes = try allocator.alloc(compiler.project.PackageScope, publication.scopes.len);

    for (publication.scopes, scopes) |scope, *target| {
        target.* = .{
            .root = scope.root,
            .packages = try @import("zx").columns.bridge([]const compiler.project.Package, allocator, scope.packages),
            .path_prefixes = try @import("zx").columns.bridge([]const compiler.project.PathPrefix, allocator, scope.path_prefixes),
            .external = scope.external,
            .package_name = scope.package_name,
            .allowed_caps = scope.allowed_caps,
            .allow_ffi = scope.allow_ffi,
            .via_chain = scope.via_chain,
        };
    }

    return .{ .scopes = scopes, .manifests = publication.manifests, .entry = publication.entry, .owner = if (publication.owner) |owner| @intCast(owner) else null, .diagnostic = publication.diagnostic };
}

pub fn validateWithInputs(io: std.Io, allocator: std.mem.Allocator, path: []const u8, scopes: []const compiler.project.PackageScope, inputs: ?*Inputs) !void {
    const observation = if (inputs) |tracking| tracking.context() else undefined;
    const roots = memory.borrowTextColumn("root", scopes);
    const scoped = rules.workspace_scoped_source;
    const execution = Inputs.executionAllocator(inputs, allocator);
    var host = try Inputs.StoreHost(scoped, null).init(execution, inputs);

    const status = try scoped.executeIn(execution, .{
        .registration = if (inputs != null) observation else null,
        .path = path,
        .roots = @import("zx").columns.columns(@FieldType(scoped.Input, "roots"), roots),
        .windows = @import("builtin").os.tag == .windows,
    }, &host, io);

    return switch (status) {
        .Valid => {},
        .Missing => unreachable,
        inline else => |reason| @field(anyerror, @tagName(reason)),
    };
}

pub fn initialWorkspaceStore(comptime T: type) T {
    if (comptime @hasField(T, "manifests")) {
        return .{ .paths = &.{}, .manifests = &.{} };
    }

    if (comptime @hasField(T, "paths")) {
        return .{ .paths = &.{} };
    }

    return .{ .names = &.{}, .locations = &.{} };
}
