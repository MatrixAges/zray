const std = @import("std");
const compiler = @import("compiler");
const rule = @import("cli_source").library_stage_write;
const constants = @import("cli_source").library_publication_constants.@"zx.constants";
const bundle_abi = @import("../abi/input.zig");
const project = @import("../project.zig");
const native_sources = @import("native_resource_host");
const zx = @import("zx");
const memory = zx.memory;
const Input = std.meta.Child(rule.Input);
const LayoutInput = std.meta.Child(@FieldType(Input, "layout"));
const Modules = std.meta.Child(@FieldType(LayoutInput, "generated"));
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
    var native_input: @import("../project.zig").NativeInput = undefined;

    native_input.init(request.loaded);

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
        .modules = &.{},
        .dependencies = &.{},
        .bundled_files = &.{},
        .index = 0,
        .pending = null,
        .response = null,
    };

    const native_columns = memory.borrowReadFields(.{ .names = "name", .headers = "header", .dependencies = "dependencies" }, modules);
    const alias_names = memory.borrowOptionalListColumn("abi_aliases", "name", modules);
    const specifiers = memory.borrowOptionalListColumn("abi_aliases", "specifier", modules);
    const Build = std.meta.Child(@FieldType(Input, "build"));
    const build_native = native_columns.bind(std.meta.Child(@FieldType(Build, "native")));
    const AliasColumns = std.meta.Child(@FieldType(Input, "aliases"));

    var input: Input = .{
        .phase = .Start,
        .abi = &abi,
        .layout = &layout_input,
        .files = &.{
            .abi_path = constants.abi_file,
            .build_path = constants.build_file,
            .library_path = constants.library_file,
            .manifest_path = constants.package_file,
            .inventory_path = constants.inventory_name,
            .inventory_limit = constants.inventory_limit,
            .generated = @ptrCast(&generated_sources),
            .public = @ptrCast(&public_sources),
        },
        .resources = &.{
            .directory = request.directory,
            .setup = &native_input.setup,
            .modules = &native_input.modules,
            .count = modules.len,
        },
        .rendered = null,
        .cursor = &cursor,
        .plan = null,
        .library_paths = &.{},
        .build = &.{ .native = &build_native, .libraries = config.libraries },
        .private = config.private,
        .aliases = &.{
            .name = zx.columns.pointer(@FieldType(AliasColumns, "name"), &alias_names),
            .specifier = zx.columns.pointer(@FieldType(AliasColumns, "specifier"), &specifiers),
        },
        .ir_version = zx.ir_version,
        .initializers = try zx.columns.bridge(@FieldType(Input, "initializers"), request.allocator, bundle.store_initializers),
        .invalid_dependency = false,
        .managed_paths = null,
        .inventory_too_large = false,
        .invalid_layout = false,
    };

    while (true) {
        const step = try rule.executeIn(request.allocator, &input, &inventory_host, request.io);

        input = step.*;

        switch (input.phase) {
            .Resources => {},
            .Bundle => {
                const bundle_request = input.cursor.pending.?;
                const row: usize = @intCast(bundle_request.index);
                const native = modules[row];

                cursor = input.cursor.*;
                cursor.pending = null;

                cursor.response = try native_sources.write(request.io, request.allocator, request.directory, bundle_request.root, .{
                    .name = native.name,
                    .path = native.path,
                    .header = native.header,
                    .bundle_files = native.bundle_files,
                    .include_paths = bundle_request.includes,
                }, request.inputs);

                input.cursor = &cursor;
                input.phase = .Resources;
            },
            .Artifact => try writeStageArtifact(directory, request),
            .Done => {
                try bundle_abi.requireValid(input.rendered.?.status);

                if (input.invalid_layout) return error.ConflictingModuleName;
                if (input.invalid_dependency) return error.UnknownModuleDependency;
                if (input.inventory_too_large) return error.StreamTooLong;

                return input.managed_paths orelse error.InvalidLibraryInventory;
            },
            .Start => unreachable,
        }
    }
}

fn writeStageArtifact(directory: std.Io.Dir, request: Request) !void {
    var file = try directory.createFileAtomic(request.io, constants.library_file, .{ .make_path = true, .replace = true });

    defer file.deinit(request.io);

    try compiler.library.codec.writeFile(request.io, file.file, request.backing, request.library);
    try file.replace(request.io);
}
