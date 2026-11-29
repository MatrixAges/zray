const std = @import("std");
const compiler = @import("compiler");
const Inputs = @import("watch_inputs").Inputs;
const model = @import("../../../package/manifest/model.zig");
const zx = @import("zx");
const memory = zx.memory;
const abi = @import("cli_abi").layouts.@"zig:native_scope_host";
const Self = @This();
const name_workspace_slots = 32;
const Entry = @import("cli_source").native_scope_load;
const Request = std.meta.Child(Entry.Input);
pub const Publication = std.meta.Child(@FieldType(Entry.zx_pending, "store_1"));
const Workspace = std.meta.Child(@FieldType(Request, "workspace"));
const Modules = std.meta.Child(@FieldType(Workspace, "modules"));
const AliasRows = std.meta.Child(@FieldType(Workspace, "aliases"));
const Compiled = std.meta.Child(@FieldType(Workspace, "library"));
const CompiledModules = std.meta.Child(@FieldType(Compiled, "modules"));
const AliasDeclarations = std.meta.Child(@FieldType(AliasRows, "source"));
const AliasView = std.meta.Child(@FieldType(AliasDeclarations, "interfaces"));
const ConfiguredAliases = std.meta.Child(@FieldType(AliasRows, "configured"));
const declaration_fields = .{ .names = "specifier", .identities = "identity" };

pub const NativeSettings = struct { name: []const u8, root: []const u8, include_paths: []const []const u8 };
pub const Result = struct { config: model.Manifest, interfaces: []const compiler.project.NativeInterface, settings: []const NativeSettings };

io: std.Io,
allocator: std.mem.Allocator,
inputs: ?*Inputs,
scopes: []compiler.project.PackageScope,
manifests: []const model.Manifest,
entry_root: []const u8,
modules: std.ArrayList(model.NativeModule) = .empty,
declarations: std.ArrayList(model.NativeInterface) = .empty,
interfaces: std.ArrayList(compiler.project.NativeInterface) = .empty,
externals: std.ArrayList(compiler.project.External) = .empty,
libraries: std.ArrayList([]const u8) = .empty,
library_paths: std.ArrayList([]const u8) = .empty,
settings: std.ArrayList(NativeSettings) = .empty,
current: usize = undefined,
compiled: ?compiler.library.Result = null,
published_compiled: ?compiler.library.Result = null,
compiled_modules: CompiledModules = undefined,
compiled_view: Compiled = undefined,

alias_declarations: AliasDeclarations = undefined,
alias_native: memory.ReadFields(declaration_fields) = undefined,
alias_external: memory.ReadFields(declaration_fields) = undefined,
alias_native_view: AliasView = undefined,
alias_external_view: AliasView = undefined,
alias_rows: AliasRows = undefined,
alias_names: memory.ListColumn = undefined,
alias_requests: memory.ListColumn = undefined,
configured_aliases: ConfiguredAliases = undefined,
native: []compiler.project.NativeInterface = undefined,
legacy: []compiler.project.External = undefined,
slots: [name_workspace_slots][]const u8 = undefined,
name_memory: std.heap.BufferFirstAllocator = undefined,
names: [][]const u8 = &.{},
externals_view: memory.TextColumn = undefined,
external_modules: memory.TextColumn = undefined,
interface_specifiers: memory.TextColumn = undefined,
interface_paths: memory.TextColumn = undefined,
interface_modules: memory.TextColumn = undefined,
names_view: memory.TextColumn = undefined,
path_view: memory.ReadColumn = undefined,
header_view: memory.ReadColumn = undefined,
module_includes: memory.ReadColumn = undefined,
module_dependencies: memory.ReadColumn = undefined,
module_sources: std.meta.Child(@FieldType(Workspace, "sources")) = undefined,
workspace: Workspace = undefined,
external_rows: std.meta.Child(@FieldType(Workspace, "externals")) = undefined,
interface_rows: std.meta.Child(@FieldType(Workspace, "interfaces")) = undefined,
module_rows: Modules = undefined,
owner: abi.ScopeOwner = undefined,
window: abi.ScopeWindow = undefined,
pub fn config(self: *const Self) *const model.Manifest {
    return &self.manifests[self.current];
}

pub fn scope(self: *const Self) *compiler.project.PackageScope {
    return &self.scopes[self.current];
}

pub fn close(self: *Self) void {
    self.releaseNames();

    if (self.compiled) |*binding| binding.deinit();
    if (self.published_compiled) |*binding| binding.deinit();
}

pub fn finishScope(self: *Self) void {
    self.releaseNames();

    // Published alias rows borrow the compiled artifact until the next commit.
    if (self.published_compiled) |*binding| binding.deinit();

    self.published_compiled = self.compiled;
    self.compiled = null;
}

fn releaseNames(self: *Self) void {
    if (self.names.len != 0) {
        self.name_memory.allocator().free(self.names);

        self.names = &.{};
    }
}

pub fn take(self: *Self, config_value: model.Manifest) !Result {
    const owner = self.allocator;
    var result = Result{ .config = config_value, .interfaces = &.{}, .settings = &.{} };

    result.config.native_modules = try self.modules.toOwnedSlice(owner);
    result.config.native_interfaces = try self.declarations.toOwnedSlice(owner);
    result.config.externals = try self.externals.toOwnedSlice(owner);
    result.config.libraries = try self.libraries.toOwnedSlice(owner);
    result.interfaces = try self.interfaces.toOwnedSlice(owner);
    result.config.library_paths = try self.library_paths.toOwnedSlice(owner);
    result.settings = try self.settings.toOwnedSlice(owner);

    return result;
}

pub fn publish(self: *Self, value: Publication) std.mem.Allocator.Error!void {
    const allocator = self.allocator;

    try self.modules.ensureUnusedCapacity(allocator, value.modules.len);

    for (value.modules) |row| {
        const index: usize = @intCast(row.index);
        var module = self.config().native_modules[index];
        const prepared = row.prepared;
        module.name = self.names[index];
        module.path = if (prepared.path) |path| try dupeText(allocator, path) else null;
        module.dependencies = try ownStrings(allocator, prepared.dependencies);
        module.include_paths = try ownStrings(allocator, prepared.includes);
        module.abi_aliases = try ownAliases(allocator, row.alias_names, row.alias_specifiers, self.compiled != null, module.abi_aliases == null);

        self.modules.appendAssumeCapacity(module);
    }

    try self.library_paths.ensureUnusedCapacity(allocator, value.paths.len);
    for (value.paths) |path| self.library_paths.appendAssumeCapacity(try allocator.dupe(u8, path));

    const settings = try self.settings.addManyAsSlice(allocator, value.settings.len);

    for (value.settings, self.names, settings) |item, name, *setting| {
        setting.* = .{ .name = name, .root = item.root, .include_paths = item.includes };
    }
}

fn ownStrings(allocator: std.mem.Allocator, strings: []const []const u8) std.mem.Allocator.Error![]const []const u8 {
    if (strings.len == 0) return &.{};

    const owned = try allocator.alloc([]const u8, strings.len);

    for (strings, owned) |text, *slot| slot.* = try dupeText(allocator, text);

    return owned;
}

fn ownAliases(allocator: std.mem.Allocator, names: []const []const u8, specifiers: []const []const u8, compiled: bool, implicit_names: bool) std.mem.Allocator.Error![]const model.AbiAlias {
    const copy_names = compiled and implicit_names;
    const rows = try allocator.alloc(model.AbiAlias, names.len);
    var initialized: usize = 0;

    errdefer {
        for (rows[0..initialized]) |row| {
            if (copy_names) allocator.free(row.name);
            if (compiled) allocator.free(row.specifier);
        }

        allocator.free(rows);
    }

    for (names, specifiers, rows) |name, specifier, *row| {
        const stable_name = if (copy_names) try dupeText(allocator, name) else name;

        errdefer if (copy_names) allocator.free(stable_name);

        row.* = .{
            .name = stable_name,
            .specifier = if (compiled) try dupeText(allocator, specifier) else specifier,
        };

        initialized += 1;
    }

    return rows;
}

fn dupeText(allocator: std.mem.Allocator, value: []const u8) std.mem.Allocator.Error![]const u8 {
    return if (value.len == 0) "" else allocator.dupe(u8, value);
}

pub fn openNativeScope(self: *Self, index: u64) *const abi.ScopeWindow {
    self.current = @intCast(index);

    const manifest = self.config();
    const root = self.scope().root;

    self.externals_view = memory.borrowTextColumn("specifier", manifest.externals);
    self.external_modules = memory.borrowNestedColumn([]const u8, &.{ "implementation", "module" }, manifest.externals);
    self.external_rows = .{ .items = @ptrCast(&self.externals_view), .length = manifest.externals.len };
    self.interface_specifiers = memory.borrowTextColumn("specifier", manifest.native_interfaces);
    self.interface_paths = memory.borrowTextColumn("path", manifest.native_interfaces);
    self.interface_modules = memory.borrowTextColumn("module", manifest.native_interfaces);

    self.interface_rows = .{
        .specifiers = @ptrCast(&self.interface_specifiers),
        .paths = @ptrCast(&self.interface_paths),
        .modules = @ptrCast(&self.interface_modules),
    };

    borrowModules(self, manifest.native_modules, manifest.include_paths);

    self.alias_names = memory.borrowOptionalListColumn("abi_aliases", "name", manifest.native_modules);
    self.alias_requests = memory.borrowOptionalListColumn("abi_aliases", "specifier", manifest.native_modules);

    self.configured_aliases = .{
        .names = zx.columns.pointer(@FieldType(ConfiguredAliases, "names"), @as(*const memory.ListColumn, &self.alias_names)),
        .requests = zx.columns.pointer(@FieldType(ConfiguredAliases, "requests"), @as(*const memory.ListColumn, &self.alias_requests)),
    };

    self.alias_rows = .{ .source = &self.alias_declarations, .configured = &self.configured_aliases };
    self.owner = .{ .owner = root, .entry_root = self.entry_root, .compiled = false };

    self.window = .{
        .scope = &self.owner,
        .declarations = manifest.native_interfaces.len,
        .externals = manifest.externals.len,
        .modules = manifest.native_modules.len,
        .artifact = manifest.library,
        .library_paths = manifest.library_paths,
    };

    return &self.window;
}

pub fn openNativeScopeArtifact(self: *Self, path: []const u8) !void {
    const root = self.scope().root;

    self.compiled = try @import("../../library/inputs.zig").openArtifact(std.heap.page_allocator, .{
        .io = self.io,
        .path = path,
        .scopes = self.scopes,
        .inputs = self.inputs,
    });

    self.compiled_modules = zx.columns.columns(CompiledModules, self.compiled.?.program.native_modules);
    self.compiled_view = .{ .modules = &self.compiled_modules, .instance = root };
    self.owner.compiled = true;
}

pub fn readNativeScopeInterface(self: *Self, allocator: std.mem.Allocator, row: u64, absolute: []const u8) !*const abi.LoadedInterface {
    const declaration = &self.config().native_interfaces[@intCast(row)];
    const path = try self.allocator.dupe(u8, absolute);

    if (self.inputs) |observed| try observed.add(self.io, path);

    const source = try @import("../../sources/text.zig").read(self.io, self.allocator, path, null);

    if (self.inputs) |observed| try observed.record(self.io, path, source.bytes);

    const loaded = try allocator.create(abi.LoadedInterface);

    loaded.* = .{
        .specifier = declaration.specifier,
        .path = path,
        .source = source.bytes,
        .namespace = declaration.namespace,
    };

    return loaded;
}

fn borrowModules(self: *Self, modules: []const @import("../../../package/manifest/model.zig").NativeModule, default_includes: []const []const u8) void {
    self.names_view = memory.borrowTextColumn("name", modules);
    self.path_view = memory.borrowReadColumn(?[]const u8, "path", modules);
    self.header_view = memory.borrowReadColumn(?[]const u8, "header", modules);
    self.module_includes = memory.borrowReadColumn(?[]const []const u8, "include_paths", modules);
    self.module_dependencies = memory.borrowReadColumn([]const []const u8, "dependencies", modules);

    self.module_sources = .{
        .paths = @ptrCast(&self.path_view),
        .includes = @ptrCast(&self.module_includes),
        .dependencies = @ptrCast(&self.module_dependencies),
        .default_includes = default_includes,
    };

    self.module_rows = .{
        .names = @ptrCast(&self.names_view),
        .count = modules.len,
        .paths = @ptrCast(&self.path_view),
        .headers = @ptrCast(&self.header_view),
    };
}

pub fn finishNativeScopeDeclarations(self: *Self, declarations: []const *const abi.PublishedDeclaration, externals: []const []const u8, bindings: []const *const abi.Resolved, names: []const []const u8) !void {
    const owner = self.allocator;
    const active = self.scope();

    self.name_memory = std.heap.BufferFirstAllocator.init(std.mem.sliceAsBytes(&self.slots), owner);
    self.names = if (names.len == 0) &.{} else try self.name_memory.allocator().alloc([]const u8, names.len);

    for (names, self.names) |name, *owned| owned.* = try dupeText(owner, name);

    self.native = try owner.alloc(compiler.project.NativeInterface, declarations.len);

    for (self.native, declarations, bindings[0..declarations.len]) |*declaration, published, binding| {
        const source = published.source;

        declaration.* = .{
            .specifier = source.specifier,
            .identity = try dupeText(owner, published.identity),
            .path = source.path,
            .source = source.source,
            .module = try ownedModule(self, binding),
            .namespace = source.namespace,
        };
    }

    self.legacy = try owner.dupe(compiler.project.External, self.config().externals);

    for (self.legacy, externals, bindings[declarations.len..]) |*declaration, specifier, binding| {
        declaration.identity = try dupeText(owner, specifier);
        declaration.implementation.module = try ownedModule(self, binding);
    }

    if (self.compiled == null and self.config().native_modules.len != 0) {
        self.alias_native = memory.borrowReadFields(declaration_fields, self.native);
        self.alias_external = memory.borrowReadFields(declaration_fields, self.legacy);
        self.alias_native_view = self.alias_native.bind(AliasView);
        self.alias_external_view = self.alias_external.bind(AliasView);
        self.alias_declarations = .{ .interfaces = &self.alias_native_view, .externals = &self.alias_external_view };
    }

    active.native_interfaces = self.native;
    active.externals = self.legacy;

    const exported = try self.declarations.addManyAsSlice(owner, declarations.len);

    for (self.native, exported) |native, *published| {
        published.* = .{
            .specifier = native.identity.?,
            .path = native.path,
            .module = native.module,
            .namespace = native.namespace,
        };
    }

    const published_externals = try self.externals.addManyAsSlice(owner, externals.len);

    for (self.legacy, published_externals) |item, *published| {
        var copy = item;
        copy.specifier = item.identity.?;
        copy.identity = null;
        published.* = copy;
    }

    try self.interfaces.appendSlice(owner, self.native);
    try self.libraries.appendSlice(owner, self.config().libraries);
}

fn ownedModule(self: *const Self, binding: *const abi.Resolved) std.mem.Allocator.Error![]const u8 {
    return if (binding.local_module) |row| self.names[@intCast(row)] else dupeText(self.allocator, binding.module);
}
