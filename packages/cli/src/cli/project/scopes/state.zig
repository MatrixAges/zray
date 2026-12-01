const std = @import("std");
const compiler = @import("compiler");
const Inputs = @import("watch_inputs").Inputs;
const zx = @import("zx");
const abi = @import("cli_abi").layouts;
const rules = @import("cli_source");
const model = @import("../../../package/manifest/model.zig");
const manifest_input = @import("../../../package/manifest.zig");
const Self = @This();
const Entry = rules.native_scope_load;
pub const Manifest = abi.@"zig:package_workspace_host".ManifestData;
pub const Publication = std.meta.Child(@FieldType(Entry.zx_pending, "store_1"));
const Owned = std.meta.Child(@FieldType(std.meta.Child(Publication), "owned"));
const Request = std.meta.Child(Entry.Input);
const Compiled = std.meta.Child(std.meta.Child(@FieldType(Request, "library")));
const Aggregate = rules.collect_native_scope_publication;
const CompiledModules = std.meta.Child(@FieldType(Compiled, "modules"));
pub const NativeSettings = struct { name: []const u8, root: []const u8, include_paths: []const []const u8 };
pub const Result = struct { config: model.Manifest, interfaces: []const compiler.project.NativeInterface, settings: []const NativeSettings };

io: std.Io,
allocator: std.mem.Allocator,
inputs: ?*Inputs,
scopes: []compiler.project.PackageScope,
manifests: []const *const Manifest,
compiled: ?compiler.library.Result = null,
published_compiled: ?compiler.library.Result = null,
compiled_modules: CompiledModules = undefined,

compiled_view: Compiled = undefined,
pub fn close(self: *Self) void {
    if (self.compiled) |*binding| binding.deinit();
    if (self.published_compiled) |*binding| binding.deinit();
}

pub fn finishScope(self: *Self) void {
    // Published alias rows borrow the compiled artifact until the next commit.
    if (self.published_compiled) |*binding| binding.deinit();

    self.published_compiled = self.compiled;
    self.compiled = null;
}

pub fn take(self: *Self, config_value: *const Manifest, published: Aggregate.Input) !Result {
    const owner = self.allocator;
    const aggregate = try Aggregate.executeIn(owner, published);
    const bridge = zx.columns.bridge;
    var config = try manifest_input.materialize(owner, config_value, false);

    config.native_modules = try bridge([]const model.NativeModule, owner, aggregate.modules);
    config.native_interfaces = try bridge([]const model.NativeInterface, owner, aggregate.declarations);
    config.externals = try bridge([]const compiler.project.External, owner, aggregate.externals);
    config.libraries = aggregate.libraries;
    config.library_paths = aggregate.library_paths;

    return .{
        .config = config,
        .interfaces = try bridge([]const compiler.project.NativeInterface, owner, aggregate.interfaces),
        .settings = try bridge([]const NativeSettings, owner, aggregate.settings),
    };
}

pub fn publish(self: *Self, value: Publication) !Owned {
    const allocator = self.allocator;
    const manifest = self.manifests[@intCast(value.row)];
    const scope = &self.scopes[@intCast(value.row)];

    const owned = try rules.native_scope_own_module.executeIn(allocator, &.{
        .manifest = manifest,
        .declarations = value.declarations.?,
        .paths = value.paths,
        .settings = value.settings,
        .modules = value.modules,
    });

    scope.native_interfaces = try zx.columns.bridge([]const compiler.project.NativeInterface, allocator, owned.declarations.native);
    scope.externals = try zx.columns.bridge([]const compiler.project.External, allocator, owned.declarations.externals);

    return zx.columns.bridge(Owned, allocator, owned);
}

pub fn openNativeScopeArtifact(self: *Self, root: []const u8, path: []const u8) !*const Compiled {
    self.compiled = try @import("../../library/inputs.zig").openArtifact(std.heap.page_allocator, .{
        .io = self.io,
        .path = path,
        .scopes = self.scopes,
        .inputs = self.inputs,
    });

    self.compiled_modules = zx.columns.columns(CompiledModules, self.compiled.?.program.native_modules);
    self.compiled_view = .{ .modules = &self.compiled_modules, .instance = root };

    return &self.compiled_view;
}

pub fn readNativeScopeInterface(self: *Self, allocator: std.mem.Allocator, declaration: *const abi.@"zig:package_workspace_host".YamlNativeInterface, absolute: []const u8) !*const abi.@"zig:native_scope_host".LoadedInterface {
    const path = try self.allocator.dupe(u8, absolute);

    if (self.inputs) |observed| try observed.add(self.io, path);

    const source = try @import("../../sources/text.zig").read(self.io, self.allocator, path, null);

    if (self.inputs) |observed| try observed.record(self.io, path, source.bytes);

    const loaded = try allocator.create(abi.@"zig:native_scope_host".LoadedInterface);

    loaded.* = .{
        .specifier = declaration.specifier,
        .path = path,
        .source = source.bytes,
        .namespace = declaration.namespace,
    };

    return loaded;
}
