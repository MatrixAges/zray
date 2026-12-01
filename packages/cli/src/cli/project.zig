const std = @import("std");
const Inputs = @import("watch_inputs").Inputs;
const compiler = @import("compiler");
const scope_result = std.meta.Child(@import("cli_source").native_scope_finish.Output);
pub const Config = std.meta.Child(@FieldType(scope_result, "config"));
const StageTurn = std.meta.Child(@import("cli_source").advance_library_stage.Input);
const StageInput = std.meta.Child(@FieldType(StageTurn, "stage"));
pub const AbiInput = std.meta.Child(@FieldType(StageInput, "abi"));
pub const NativeSettings = @import("project/scopes.zig").NativeSettings;

pub const Loaded = struct {
    project: compiler.project.Options,
    config: Config = .{
        .name = "",
        .version = "",
        .entry = null,
        .library = null,
        .exports = &.{},
        .private = false,
        .dependencies = &.{},
        .dev_dependencies = &.{},
        .workspace = null,
        .native_interfaces = &.{},
        .externals = &.{},
        .native_modules = &.{},
        .libraries = &.{},
        .include_paths = &.{},
        .library_paths = &.{},
    },
    native_settings: NativeSettings = &.{},
    abi_scope: @FieldType(AbiInput, "scope") = null,
    diagnostic: ?[]const u8 = null,
};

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
    const owner = packages.owner orelse return loaded;
    const root_dir = packages.scopes[owner].root;
    const resolved = try @import("project/scopes.zig").load(io, allocator, packages.scopes, packages.manifests, owner, inputs);

    return .{
        .project = .{
            .entry = loaded.project.entry,
            .root_dir = root_dir,
            .package_scopes = packages.scopes,
            .externals = resolved.externals,
            .native_interfaces = resolved.interfaces,
        },
        .config = resolved.config,
        .native_settings = resolved.settings,
        .abi_scope = resolved.abi_scope,
    };
}

pub fn includeStandard(allocator: std.mem.Allocator, loaded: Loaded, required: []const []const u8, standard_root: []const u8, generated: []const compiler.zig.ModuleFile) !Loaded {
    const linkage = @import("cli_source").project_standard_linkage;
    const standard = compiler.project.standard;
    const configured = loaded.config.native_modules;
    const catalog_names = memory.borrowTextColumn("module", standard);
    const catalog_paths = memory.borrowTextColumn("implementation_path", standard);
    const generated_names = memory.borrowTextColumn("name", generated);

    const input: std.meta.Child(linkage.Input) = .{
        .catalog = &.{
            .names = @ptrCast(&catalog_names),
            .paths = @ptrCast(&catalog_paths),
            .count = standard.len,
        },
        .configured = configured,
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

    var result = loaded;

    result.config.native_modules = plan.modules;

    return result;
}

const memory = @import("zx").memory;
