const std = @import("std");
const compiler = @import("compiler");
const rule = @import("cli_source").library_stage_write;
const constants = @import("cli_source").library_publication_constants.@"zx.constants";
const bundle_abi = @import("../abi.zig");
const project = @import("../project.zig");
const native_sources = @import("native_resource_host");
const memory = @import("zx").memory;
const Input = std.meta.Child(rule.Input);
const LayoutInput = std.meta.Child(@FieldType(Input, "layout"));
const Modules = std.meta.Child(@FieldType(LayoutInput, "generated"));
const stage_abi = @import("cli_abi").layouts.@"zig:library_stage_host";
const Layout = stage_abi.PublicationLayout;
const Export = @import("../../package/manifest/model.zig").Export;
const StageModule = compiler.zig.host.library.Module;
const InventoryState = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

pub const Request = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    backing: std.mem.Allocator,
    directory: []const u8,
    library: *const compiler.library.Result,
    bundle: *const compiler.zig.LibraryBundle,
    loaded: *const project.Loaded,
    inputs: ?*@import("watch_inputs").Inputs,
};

pub const Stage = struct {
    request: Request,
    native_modules: []project.NativeModule,
    bundles: []native_sources.Result,
    dependencies: []Dependency,
    bundled_files: std.ArrayList(native_sources.File) = .empty,
    directory: std.Io.Dir,
    generated_modules: []const compiler.zig.host.library.Module = &.{},
    public_modules: []const compiler.zig.host.library.Module = &.{},
    config: project.Config = undefined,
};

const ModuleColumns = struct {
    names: memory.TextColumn,
    basenames: memory.TextColumn,
    dependencies: memory.ReadColumn,
    fn init(comptime name: []const []const u8, comptime dependencies: []const []const u8, rows: anytype) ModuleColumns {
        return .{
            .names = memory.borrowNestedColumn([]const u8, name, rows),
            .basenames = memory.borrowNestedColumn([]const u8, name, rows),
            .dependencies = memory.borrowNestedColumn([]const []const u8, dependencies, rows),
        };
    }
    fn input(self: *const ModuleColumns) Modules {
        return .{
            .names = @ptrCast(&self.names),
            .basenames = @ptrCast(&self.basenames),
            .dependencies = @ptrCast(&self.dependencies),
            .count = self.names.count,
        };
    }
};

const InventoryHost = struct {
    store_0: *InventoryState,
    pub fn commit(self: *InventoryHost, pending: anytype) error{}!void {
        if (pending.store_0) |next| self.store_0.* = next;
    }
};

pub fn write(request: Request) ![]const []const u8 {
    const directory = try std.Io.Dir.cwd().openDir(request.io, request.directory, .{});

    defer directory.close(request.io);

    const modules = request.loaded.config.native_modules;

    var state: Stage = .{
        .request = request,
        .directory = directory,
        .native_modules = try request.allocator.dupe(project.NativeModule, modules),
        .bundles = try request.allocator.alloc(native_sources.Result, modules.len),
        .dependencies = try request.allocator.alloc(Dependency, modules.len),
    };

    const columns = @import("../project/native_paths.zig");
    var paths: columns.Paths = undefined;
    var native_columns: columns.NativeModules = undefined;

    paths.init(request.loaded, &request.allocator);
    native_columns.init(request.loaded);

    var collected: InventoryState = &.{ .paths = &.{}, .digests = &.{} };
    var inventory_host: InventoryHost = .{ .store_0 = &collected };
    const config = &request.loaded.config;
    const bundle = request.bundle;
    const exported = memory.borrowTextColumn("name", request.library.exports);
    const generated = ModuleColumns.init(&.{"name"}, &.{"imports"}, bundle.modules);
    const public = ModuleColumns.init(&.{ "file", "name" }, &.{ "file", "imports" }, bundle.public_modules);

    const layout_input: LayoutInput = .{
        .package = &.{ .name = config.name, .version = config.version },
        .legacy = config.exports.len == 0,
        .exports = &.{ .names = @ptrCast(&exported), .count = exported.count },
        .generated = &generated.input(),
        .public = &public.input(),
    };

    var abi_columns: bundle_abi.Borrowed = undefined;
    const abi_plan = abi_columns.init(bundle.native_modules, bundle.modules, request.loaded);

    const abi: bundle_abi.Input = .{
        .names = bundle.type_names,
        .source = bundle.types,
        .identities = bundle.native_modules.identities,
        .plan = &abi_plan,
    };

    const generated_sources = memory.borrowTextColumn("source", bundle.modules);
    const public_sources = memory.borrowNestedColumn([]const u8, &.{ "file", "source" }, bundle.public_modules);

    var cursor: std.meta.Child(@FieldType(Input, "cursor")) = .{
        .external_includes = &.{},
        .unbundled = &.{},
        .bundled = &.{},
        .index = 0,
        .pending = null,
        .response = null,
    };

    var input: Input = .{
        .phase = .Start,
        .abi = &abi,
        .layout = &layout_input,
        .files = &.{
            .abi_path = constants.abi_file,
            .build_path = constants.build_file,
            .generated = @ptrCast(&generated_sources),
            .public = @ptrCast(&public_sources),
        },
        .resources = &.{
            .directory = request.directory,
            .setup = &paths.setup,
            .modules = &native_columns.view,
            .count = modules.len,
        },
        .rendered = null,
        .cursor = &cursor,
        .plan = null,
        .library_paths = &.{},
        .views = &.{},
        .build_source = null,
        .inventory = null,
        .invalid_layout = false,
    };

    var paths_column: memory.TextColumn = undefined;
    var response: std.meta.Child(std.meta.Child(@FieldType(@TypeOf(cursor), "response"))) = undefined;

    while (true) {
        const step = try rule.executeIn(request.allocator, &input, &inventory_host, request.io);

        input = step.*;

        switch (input.phase) {
            .Resources => {},
            .Bundle => {
                const bundle_request = input.cursor.pending.?;
                const row: usize = @intCast(bundle_request.index);
                const native = state.native_modules[row];

                const result = try native_sources.write(request.io, request.allocator, request.directory, bundle_request.root, .{
                    .name = native.name,
                    .path = native.path,
                    .header = native.header,
                    .bundle_files = native.bundle_files,
                    .include_paths = bundle_request.includes,
                }, request.inputs);

                state.bundles[row] = result;
                paths_column = memory.borrowTextColumn("path", result.files);
                response = .{ .includes = result.include_paths, .paths = @ptrCast(&paths_column), .count = result.files.len };
                cursor = input.cursor.*;
                cursor.pending = null;
                cursor.response = &response;
                input.cursor = &cursor;
                input.phase = .Resources;
            },
            .Artifact => try writeStageArtifact(&state),
            .Manifest => try writeStageManifest(&state, input.plan.?, input.library_paths, input.cursor.unbundled, input.cursor.bundled),
            .Render => input.build_source = try renderStageBuild(request.allocator, &state, input.views),
            .Inventory => {
                const inventory = input.inventory.?;

                try writeStageInventory(&state, input.cursor.external_includes, inventory.paths, inventory.digests);
            },
            .Done => {
                try bundle_abi.requireValid(input.rendered.?.status);

                if (input.invalid_layout) return error.ConflictingModuleName;

                return if (input.inventory) |inventory| inventory.paths else error.InvalidLibraryInventory;
            },
            .Start => unreachable,
        }
    }
}

const Dependency = struct {
    name: []const u8,
    header: ?[]const u8,
    c_imports: bool = false,
    dynamic_resources: bool = false,
    include_relocations: []const native_sources.Include = &.{},
};

fn writeStageArtifact(self: *Stage) !void {
    const request = self.request;
    var file = try self.directory.createFileAtomic(request.io, constants.library_file, .{ .make_path = true, .replace = true });

    defer file.deinit(request.io);

    try compiler.library.codec.writeFile(request.io, file.file, request.backing, request.library);
    try file.replace(request.io);
}

fn writeStageManifest(self: *Stage, plan: *const Layout, library_paths: []const []const u8, unbundled: []const *const stage_abi.UnbundledModule, bundled: []const *const stage_abi.PreparedBundle) !void {
    try bindManifest(self, plan, library_paths, unbundled, bundled);

    const request = self.request;
    var file = try self.directory.createFileAtomic(request.io, constants.package_file, .{ .make_path = true, .replace = true });

    defer file.deinit(request.io);

    var buffer: [4096]u8 = undefined;
    var writer = file.file.writerStreaming(request.io, &buffer);

    @import("../../package/manifest/write.zig").write(request.backing, &writer.interface, self.config) catch |err| return switch (err) {
        error.WriteFailed => writer.err.?,
        else => err,
    };

    writer.interface.flush() catch return writer.err.?;

    try file.replace(request.io);
}

fn bindManifest(self: *Stage, plan: *const Layout, library_paths: []const []const u8, unbundled: []const *const stage_abi.UnbundledModule, bundled: []const *const stage_abi.PreparedBundle) !void {
    const request = self.request;
    const config = request.loaded.config;
    self.generated_modules = try moduleRows(request.allocator, plan.generated);
    self.public_modules = try moduleRows(request.allocator, plan.public);
    const exports = try request.allocator.alloc(Export, plan.exports.len);

    for (plan.exports, exports) |item, *slot| {
        slot.* = .{ .path = item.path, .module = item.module, .source = item.source };
    }

    for (bundled) |item| {
        const row: usize = @intCast(item.index);
        const module = &self.native_modules[row];
        const result = self.bundles[row];
        module.path = result.entry;
        module.include_paths = result.include_paths;

        if (item.files) |files| module.bundle_files = files;

        self.dependencies[row] = .{
            .name = module.name,
            .header = module.header,
            .c_imports = result.c_imports,
            .dynamic_resources = result.dynamic_resources,
            .include_relocations = result.include_relocations,
        };

        try self.bundled_files.appendSlice(request.allocator, result.files);
    }

    for (unbundled) |item| {
        const row: usize = @intCast(item.index);
        const module = &self.native_modules[row];

        module.include_paths = item.includes;
        self.dependencies[row] = .{ .name = module.name, .header = module.header, .c_imports = item.c_imports };
    }

    self.config = .{
        .name = plan.package.name,
        .version = plan.package.version,
        .library = constants.library_file,
        .exports = exports,
        .private = config.private,
        .native_modules = self.native_modules,
        .libraries = config.libraries,
        .library_paths = library_paths,
    };
}

fn moduleRows(allocator: std.mem.Allocator, rows: @FieldType(Layout, "generated")) std.mem.Allocator.Error![]const StageModule {
    const modules = try allocator.alloc(StageModule, rows.len);

    for (rows, modules) |item, *slot| {
        slot.* = .{ .name = item.name, .path = item.path, .dependencies = item.dependencies };
    }

    return modules;
}

fn renderStageBuild(allocator: std.mem.Allocator, self: *Stage, views: []const ?[]const u8) ![]const u8 {
    const library = compiler.zig.host.library;
    const native = try allocator.alloc(library.Native, views.len);

    defer allocator.free(native);

    for (self.config.native_modules, views, native) |module, view, *row| {
        row.* = .{
            .name = module.name,
            .path = module.path,
            .header = module.header,
            .dependencies = module.dependencies,
            .include_paths = module.include_paths orelse self.config.include_paths,
            .abi_view = view,
        };
    }

    return library.render(allocator, .{
        .native = native,
        .generated = self.generated_modules,
        .public = self.public_modules,
        .libraries = self.config.libraries,
        .library_paths = self.config.library_paths,
    });
}

fn writeStageInventory(
    self: *Stage,
    external_includes: []const []const u8,
    paths: []const []const u8,
    digests: []const []const u8,
) !void {
    try writeInventory(self, external_includes, .{ .paths = paths, .digests = digests });
}

fn writeInventory(self: *Stage, external_includes: []const []const u8, managed: InventoryFiles) !void {
    const request = self.request;
    var file = try self.directory.createFileAtomic(request.io, constants.inventory_name, .{ .make_path = true, .replace = true });

    defer file.deinit(request.io);

    var buffer: [4096]u8 = undefined;
    var writer = file.file.writerStreaming(request.io, &buffer);

    std.json.Stringify.value(.{
        .format_version = constants.managed_inventory,
        .library = self.config.library,
        .ir_version = @import("zx").ir_version,
        .public_modules = InventoryModules{ .rows = self.public_modules },
        .store_initializers = request.bundle.store_initializers,
        .native_sources_bundled = self.bundled_files.items.len != 0,
        .bundled_files = self.bundled_files.items,
        .managed_files = managed,
        .native_dependencies = self.dependencies,
        .generated_modules = InventoryModules{ .rows = self.generated_modules },
        .external_build_requirements = .{
            .libraries = self.config.libraries,
            .include_paths = external_includes,
            .library_paths = self.config.library_paths,
        },
    }, .{ .whitespace = .indent_2 }, &writer.interface) catch return writer.err.?;

    if (writer.logicalPos() >= constants.inventory_limit) return error.StreamTooLong;

    writer.interface.flush() catch return writer.err.?;

    try file.replace(request.io);
}

const InventoryModules = struct {
    rows: []const compiler.zig.host.library.Module,
    pub fn jsonStringify(self: InventoryModules, writer: anytype) !void {
        try writer.beginArray();

        for (self.rows) |row| {
            try writer.write(.{ .name = row.name, .path = row.path, .dependencies = row.dependencies });
        }

        try writer.endArray();
    }
};

const InventoryFiles = struct {
    paths: []const []const u8,
    digests: []const []const u8,
    pub fn jsonStringify(self: InventoryFiles, writer: anytype) !void {
        try writer.beginArray();

        for (self.paths, self.digests) |path, digest| {
            try writer.write(.{ .path = path, .sha256 = digest });
        }

        try writer.endArray();
    }
};
