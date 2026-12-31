const std = @import("std");
const Inputs = @import("watch_inputs").Inputs;
const compiler = @import("compiler");
const zx = @import("zx");
const rules = @import("cli_source");
const compilation_exports = rules.compilation_exports;
const scope_loader = rules.native_scope_load;
const Scope = scope_loader.Input;
const Compiled = std.meta.Child(@FieldType(Scope, "library"));
const scope_result = std.meta.Child(@FieldType(scope_loader.Output, "publication"));
pub const Config = @FieldType(scope_result, "config");
const StageTurn = @import("cli_source").advance_library_stage.Input;
const StageInput = @FieldType(StageTurn, "stage");
pub const AbiInput = @FieldType(StageInput, "abi");
pub const NativeSettings = @FieldType(scope_result, "settings");

pub const Loaded = struct {
    project: compiler.project.Options,
    config: Config = .{
        .name = "",
        .version = "",
        .entry = null,
        .library = null,
        .exports = &.{},
        .prefixes = &.{},
        .private = false,
        .lint = null,
        .dependencies = &.{},
        .dev_dependencies = &.{},
        .grants = &.{},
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
    const execution = Inputs.executionAllocator(inputs, allocator);
    const registration = if (inputs) |tracked| tracked.context() else undefined;
    var scopes = try Inputs.StoreHost(scope_loader, initialScopeRegistry).init(execution, inputs);
    const roots = zx.memory.borrowTextColumn("root", packages.scopes);
    const ScopeInput = zx.facade.DerefOne(@typeInfo(@TypeOf(compilation_exports.initial_native_scope)).@"fn".param_types[1].?);

    var request = try compilation_exports.initial_native_scope(allocator, &.{
        .roots = zx.columns.columns(@FieldType(ScopeInput, "roots"), roots),
        .manifests = packages.manifests,
        .owner = owner,
        .entry_root = root_dir,
        .registration = if (inputs != null) registration else null,
    });

    var artifact: ?compiler.library.Result = null;
    var modules: @FieldType(Compiled, "modules") = undefined;

    defer if (artifact) |*library| library.deinit();

    const resolution = while (true) {
        const step = scope_loader.executeIn(execution, request, &scopes, io) catch |err| switch (@as(anyerror, err)) {
            error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
            else => return err,
        };

        request = step.artifact orelse break step;

        if (artifact) |*library| library.deinit();

        artifact = null;
        artifact = try @import("library/inputs.zig").openArtifact(std.heap.smp_allocator, .{ .io = io, .path = request.path.?, .scopes = packages.scopes, .inputs = inputs });
        modules = zx.columns.columns(@TypeOf(modules), artifact.?.program.native_modules);
        request.library = .{ .modules = modules, .instance = request.window.?.scope.owner };
        request.waiting = false;
    };

    switch (resolution.status) {
        .Valid => {},
        inline else => |reason| return @field(anyerror, @tagName(reason)),
    }

    for (packages.scopes, resolution.scopes.?) |*scope, resolved| {
        scope.native_interfaces = try zx.columns.bridge(@TypeOf(scope.native_interfaces), allocator, resolved.declarations.native);
        scope.externals = try zx.columns.bridge(@TypeOf(scope.externals), allocator, resolved.declarations.externals);
    }

    const resolved = resolution.publication.?;

    return .{
        .project = .{
            .entry = loaded.project.entry,
            .root_dir = root_dir,
            .package_scopes = packages.scopes,
            .externals = try zx.columns.bridge([]const compiler.project.External, allocator, resolved.config.externals),
            .native_interfaces = try zx.columns.bridge([]const compiler.project.NativeInterface, allocator, resolved.interfaces),
        },
        .config = resolved.config,
        .native_settings = resolved.settings,
        .abi_scope = resolved.abi_scope,
    };
}

fn initialScopeRegistry(comptime T: type) T {
    return .{ .index = .{ .keys = &.{}, .values = &.{}, .buckets = &.{} } };
}

pub fn includeStandard(allocator: std.mem.Allocator, loaded: Loaded, required: []const []const u8, standard_root: []const u8, generated: []const compiler.zig.ModuleFile) !Loaded {
    const linkage = zx.facade.Operation(@import("cli_source").scopes_ops, "StandardLinkage", "standard_linkage");
    const standard = compiler.project.standard;
    const configured = loaded.config.native_modules;
    const catalog_names = zx.memory.borrowTextColumn("module", standard);
    const catalog_paths = zx.memory.borrowTextColumn("implementation_path", standard);
    const generated_names = zx.memory.borrowTextColumn("name", generated);
    const Catalog = @FieldType(linkage.Input, "catalog");
    const Generated = @FieldType(linkage.Input, "generated");

    const input: linkage.Input = .{
        .catalog = .{
            .names = zx.columns.columns(@FieldType(Catalog, "names"), catalog_names),
            .paths = zx.columns.columns(@FieldType(Catalog, "paths"), catalog_paths),
            .count = standard.len,
        },
        .configured = configured,
        .generated = .{ .names = zx.columns.columns(@FieldType(Generated, "names"), generated_names), .count = generated.len },
        .required = required,
        .standard_root = standard_root,
    };

    const plan = try linkage.executeIn(allocator, input);

    switch (plan.status) {
        .Selected => {},
        .ReservedNativeModule => return error.ReservedNativeModule,
        .ConflictingModuleName => return error.ConflictingModuleName,
    }

    var result = loaded;

    result.config.native_modules = plan.modules;

    return result;
}
