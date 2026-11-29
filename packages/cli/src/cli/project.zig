const std = @import("std");
const Inputs = @import("watch_inputs").Inputs;
const compiler = @import("compiler");
const model = @import("../package/manifest/model.zig");
pub const NativeModule = model.NativeModule;
pub const NativeInterface = model.NativeInterface;
pub const Config = model.Manifest;
pub const NativeSettings = @import("project/scopes.zig").NativeSettings;
pub const Loaded = struct { project: compiler.project.Options, config: Config = .{ .name = "", .version = "" }, native_settings: []const NativeSettings = &.{}, diagnostic: ?[]const u8 = null };

pub fn load(io: std.Io, allocator: std.mem.Allocator, entry: []const u8, config_path: ?[]const u8) !Loaded {
    return loadWithInputs(io, allocator, entry, config_path, null);
}

pub fn loadWithInputs(io: std.Io, allocator: std.mem.Allocator, entry: []const u8, config_path: ?[]const u8, inputs: ?*Inputs) !Loaded {
    var scratch = std.heap.ArenaAllocator.init(std.heap.smp_allocator);

    defer scratch.deinit();

    const cwd = try std.Io.Dir.cwd().realPathFileAlloc(io, ".", allocator);
    const source_path = try std.fs.path.resolve(allocator, &.{ cwd, entry });
    const packages = try @import("../package/project.zig").loadWithInputs(io, allocator, scratch.allocator(), source_path, config_path, inputs);
    const loaded = Loaded{ .project = .{ .entry = packages.entry orelse source_path, .root_dir = cwd, .package_scopes = packages.scopes }, .diagnostic = packages.diagnostic };

    if (loaded.diagnostic != null) return loaded;

    const owner = packages.owner orelse return loaded;
    const root_dir = packages.scopes[owner].root;
    const resolved = try @import("project/scopes.zig").load(io, allocator, packages.scopes, packages.manifests, owner, inputs);

    return .{
        .project = .{
            .entry = loaded.project.entry,
            .root_dir = root_dir,
            .package_scopes = packages.scopes,
            .externals = resolved.config.externals,
            .native_interfaces = resolved.interfaces,
        },
        .config = resolved.config,
        .native_settings = resolved.settings,
    };
}

pub fn includeStandard(allocator: std.mem.Allocator, loaded: Loaded, required: []const []const u8, standard_root: []const u8, generated: []const compiler.zig.ModuleFile) !Loaded {
    const linkage = @import("cli_source").standard_linkage;
    const standard = compiler.project.standard;
    const configured = loaded.config.native_modules;
    const catalog_names = memory.borrowTextColumn("module", standard);
    const catalog_paths = memory.borrowTextColumn("implementation_path", standard);
    const configured_names = memory.borrowTextColumn("name", configured);
    const generated_names = memory.borrowTextColumn("name", generated);

    const input: std.meta.Child(linkage.Input) = .{
        .catalog = &.{
            .names = @ptrCast(&catalog_names),
            .paths = @ptrCast(&catalog_paths),
            .count = standard.len,
        },
        .configured = &.{ .names = @ptrCast(&configured_names), .count = configured.len },
        .generated = &.{ .names = @ptrCast(&generated_names), .count = generated.len },
        .required = required,
        .standard_root = standard_root,
    };

    const plan = try linkage.executeIn(allocator, &input);

    switch (plan.status) {
        .Selected => {},
        .ReservedNativeModule => return error.ReservedNativeModule,
        .ConflictingModuleName => return error.ConflictingModuleName,
    }

    if (plan.additions.len == 0) return loaded;

    const modules = try allocator.alloc(NativeModule, configured.len + plan.additions.len);

    @memcpy(modules[0..configured.len], configured);

    for (modules[configured.len..], plan.additions) |*module, addition| {
        module.* = .{
            .name = addition.name,
            .path = addition.path,
            .dependencies = addition.dependencies,
        };
    }

    var result = loaded;

    result.config.native_modules = modules;

    return result;
}

const memory = @import("zx").memory;
const Backend = std.meta.Child(@import("cli_source").build_native_application.Input);
const Native = std.meta.Child(@FieldType(Backend, "native"));
const Setup = std.meta.Child(@FieldType(Native, "setup"));
const Modules = std.meta.Child(@FieldType(Native, "modules"));
const settings_fields = .{ .names = "name", .roots = "root", .includes = "include_paths" };

const module_fields = .{
    .names = "name",
    .includes = "include_paths",
    .paths = "path",
    .headers = "header",
    .bundles = "bundle_files",
};

pub const NativeInput = struct {
    settings_columns: memory.ReadFields(settings_fields),
    module_columns: memory.ReadFields(module_fields),
    settings: std.meta.Child(@FieldType(Setup, "settings")),
    setup: Setup,
    modules: Modules,
    pub fn init(self: *NativeInput, loaded: *const Loaded) void {
        self.settings_columns = memory.borrowReadFields(settings_fields, loaded.native_settings);
        self.module_columns = memory.borrowReadFields(module_fields, loaded.config.native_modules);
        self.settings = self.settings_columns.bind(@TypeOf(self.settings));
        self.modules = self.module_columns.bind(Modules);

        self.setup = .{
            .root = loaded.project.root_dir,
            .includes = loaded.config.include_paths,
            .libraries = loaded.config.library_paths,
            .settings = &self.settings,
        };
    }
};
