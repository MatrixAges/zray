const std = @import("std");
const compiler = @import("compiler");
const constants = @import("cli_source").library_publication_constants.@"zx.constants";
const storage = @import("storage.zig");
const State = storage.State;
const Error = storage.Error;

pub fn writeStageArtifact(handle: *const anyopaque) Error!void {
    const self = State.get(handle);

    writeArtifact(self) catch |err| return self.failure.save(err);
}

fn writeArtifact(self: *State) !void {
    const request = self.request;
    var file = try self.directory.createFileAtomic(request.io, constants.library_file, .{ .make_path = true, .replace = true });

    defer file.deinit(request.io);

    try compiler.library.codec.writeFile(request.io, file.file, request.backing, request.library);
    try file.replace(request.io);
}

pub fn writeStageManifest(handle: *const anyopaque) Error!void {
    const self = State.get(handle);

    writeManifest(self) catch |err| return self.failure.save(err);
}

fn writeManifest(self: *State) !void {
    const request = self.request;
    var file = try self.directory.createFileAtomic(request.io, constants.package_file, .{ .make_path = true, .replace = true });

    defer file.deinit(request.io);

    var buffer: [4096]u8 = undefined;
    var writer = file.file.writerStreaming(request.io, &buffer);

    @import("../../../package/manifest/write.zig").write(request.backing, &writer.interface, self.config) catch |err| return switch (err) {
        error.WriteFailed => writer.err.?,
        else => err,
    };

    writer.interface.flush() catch return writer.err.?;

    try file.replace(request.io);
}

pub fn renderStageBuild(allocator: std.mem.Allocator, handle: *const anyopaque, views: []const ?[]const u8) Error![]const u8 {
    const self = State.get(handle);
    const library = compiler.zig.host.library;
    const native = allocator.alloc(library.Native, views.len) catch |err| return self.failure.save(err);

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
    }) catch |err| self.failure.save(err);
}

pub fn writeStageInventory(
    handle: *const anyopaque,
    external_includes: []const []const u8,
    paths: []const []const u8,
    digests: []const []const u8,
) Error!void {
    const self = State.get(handle);

    writeInventory(self, external_includes, .{ .paths = paths, .digests = digests }) catch |err| return self.failure.save(err);
}

fn writeInventory(self: *State, external_includes: []const []const u8, managed: InventoryFiles) !void {
    const request = self.request;
    var file = try self.directory.createFileAtomic(request.io, constants.inventory_name, .{ .make_path = true, .replace = true });

    defer file.deinit(request.io);

    var buffer: [4096]u8 = undefined;
    var writer = file.file.writerStreaming(request.io, &buffer);
    const resources = &self.resources;

    std.json.Stringify.value(.{
        .format_version = constants.managed_inventory,
        .library = self.config.library,
        .ir_version = @import("zx").ir_version,
        .public_modules = InventoryModules{ .rows = self.public_modules },
        .store_initializers = request.bundle.store_initializers,
        .native_sources_bundled = resources.bundled_files.items.len != 0,
        .bundled_files = resources.bundled_files.items,
        .managed_files = managed,
        .native_dependencies = resources.dependencies,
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
