const std = @import("std");
const compiler = @import("compiler");
const Inputs = @import("watch_inputs").Inputs;
const zx = @import("zx");
const abi = @import("cli_abi").layouts;
const rules = @import("cli_source");
const Self = @This();
const Entry = rules.native_scope_load;
pub const Manifest = abi.@"zig:package_workspace_host".ManifestData;
const Request = std.meta.Child(Entry.Input);
const Owned = std.meta.Elem(@FieldType(Request, "published"));
const Compiled = std.meta.Child(std.meta.Child(@FieldType(Request, "library")));
const CompiledModules = std.meta.Child(@FieldType(Compiled, "modules"));
const Finish = std.meta.Child(rules.native_scope_finish.Output);
pub const NativeSettings = @FieldType(Finish, "settings");

pub const Result = struct {
    config: std.meta.Child(@FieldType(Finish, "config")),
    abi_scope: @FieldType(Finish, "abi_scope"),
    externals: []const compiler.project.External,
    interfaces: []const compiler.project.NativeInterface,
    settings: NativeSettings,
};

io: std.Io,
allocator: std.mem.Allocator,
inputs: ?*Inputs,
scopes: []compiler.project.PackageScope,
manifests: []const *const Manifest,
compiled: ?compiler.library.Result = null,

compiled_modules: CompiledModules = undefined,
compiled_view: Compiled = undefined,
pub fn close(self: *Self) void {
    if (self.compiled) |*binding| binding.deinit();
}

pub fn take(self: *Self, owner: usize, published: []const Owned) !Result {
    for (published, 0..) |module, row| {
        const scope = &self.scopes[row];

        scope.native_interfaces = try zx.columns.bridge([]const compiler.project.NativeInterface, self.allocator, module.declarations.native);
        scope.externals = try zx.columns.bridge([]const compiler.project.External, self.allocator, module.declarations.externals);
    }

    const result = try rules.native_scope_finish.executeIn(self.allocator, &.{
        .manifest = self.manifests[owner], .published = published, .owner = owner,
    });

    return .{
        .config = result.config.*,
        .abi_scope = result.abi_scope,
        .externals = try zx.columns.bridge([]const compiler.project.External, self.allocator, result.config.externals),
        .interfaces = try zx.columns.bridge([]const compiler.project.NativeInterface, self.allocator, result.interfaces),
        .settings = result.settings,
    };
}

pub fn openNativeScopeArtifact(self: *Self, root: []const u8, path: []const u8) !*const Compiled {
    self.close();

    self.compiled = null;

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
