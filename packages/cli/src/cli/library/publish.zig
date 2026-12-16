const std = @import("std");
const compilation_exports = @import("cli_source").compilation_exports;
const compiler = @import("compiler");
const rule = @import("cli_source").advance_library_stage;
const project = @import("../project.zig");
const native_sources = @import("native_resource_host");
const zx = @import("zx");
const memory = zx.memory;
const Turn = rule.Input;
const Input = @FieldType(Turn, "stage");
const LayoutInput = @FieldType(Input, "layout");
const Modules = @FieldType(LayoutInput, "generated");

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
    fn init(comptime name: []const []const u8, comptime basename: []const []const u8, comptime dependencies: []const []const u8, rows: anytype) ModuleColumns {
        return .{
            .names = memory.borrowNestedColumn([]const u8, name, rows),
            .basenames = memory.borrowNestedColumn([]const u8, basename, rows),
            .dependencies = memory.borrowNestedColumn([]const []const u8, dependencies, rows),
        };
    }
    fn input(self: *const ModuleColumns) Modules {
        return .{
            .names = zx.columns.columns(@FieldType(Modules, "names"), self.names),
            .basenames = zx.columns.columns(@FieldType(Modules, "basenames"), self.basenames),
            .dependencies = zx.columns.columns(@FieldType(Modules, "dependencies"), self.dependencies),
            .count = self.names.count,
        };
    }
};

pub fn write(request: Request) ![]const []const u8 {
    const directory = try std.Io.Dir.cwd().openDir(request.io, request.directory, .{});

    defer directory.close(request.io);

    var initialization = std.heap.ArenaAllocator.init(request.backing);
    var inventory: @import("cli_source").@"advance_library_stage.State" = .{ .arena = &initialization };

    defer initialization.deinit();
    defer inventory.deinit();

    try inventory.initialize();

    const bundle = request.bundle;
    const exported = memory.borrowTextColumn("name", request.library.exports);
    const generated = ModuleColumns.init(&.{"name"}, &.{"name"}, &.{"imports"}, bundle.modules);
    const public = ModuleColumns.init(&.{"name"}, &.{ "file", "name" }, &.{ "file", "imports" }, bundle.public_modules);
    const generated_sources = memory.borrowTextColumn("source", bundle.modules);
    const public_sources = memory.borrowNestedColumn([]const u8, &.{ "file", "source" }, bundle.public_modules);
    const StageInput = zx.facade.DerefOne(@typeInfo(@TypeOf(compilation_exports.initial_library_stage)).@"fn".param_types[1].?);

    const initial = try compilation_exports.initial_library_stage(request.allocator, &.{
        .config = request.loaded.config,
        .root = request.loaded.project.root_dir,
        .settings = request.loaded.native_settings,
        .scope = request.loaded.abi_scope,
        .directory = request.directory,
        .exports = zx.columns.columns(@FieldType(StageInput, "exports"), exported),
        .generated = generated.input(),
        .public = public.input(),
        .abi_names = bundle.type_names,
        .abi_source = bundle.types,
        .bindings = .{ .specifiers = bundle.native_modules.specifiers, .identities = bundle.native_modules.identities },
        .files = .{
            .generated = zx.columns.columns(@FieldType(@FieldType(StageInput, "files"), "generated"), generated_sources),
            .public = zx.columns.columns(@FieldType(@FieldType(StageInput, "files"), "public"), public_sources),
        },
        .ir_version = zx.ir_version,
        .initializers = try zx.columns.bridge(@FieldType(StageInput, "initializers"), request.allocator, bundle.store_initializers),
    });

    var turn: Turn = .{ .stage = initial, .bundle = null };

    while (true) {
        const input = try rule.executeIn(request.allocator, turn, &inventory, request.io);

        turn = .{ .stage = input, .bundle = null };

        switch (input.phase) {
            .Bundle => {
                const bundle_request = input.cursor.pending.?;

                turn.bundle = try native_sources.write(request.io, request.allocator, request.directory, bundle_request.root, bundle_request.options, request.inputs);
            },
            .Artifact => try writeStageArtifact(directory, request, input.files.library_path),
            .Done => return switch (input.failure orelse return input.managed_paths.?) {
                inline else => |failure| @field(anyerror, @tagName(failure)),
            },
            .Start, .Resources => unreachable,
        }
    }
}

fn writeStageArtifact(directory: std.Io.Dir, request: Request, path: []const u8) !void {
    var file = try directory.createFileAtomic(request.io, path, .{ .make_path = true, .replace = true });

    defer file.deinit(request.io);

    try compiler.library.codec.writeFile(request.io, file.file, request.backing, request.library);
    try file.replace(request.io);
}
