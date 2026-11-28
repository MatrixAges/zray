const std = @import("std");
const compiler = @import("compiler");
const project = @import("../project.zig");
const native_sources = @import("native_resource_host");
const Inputs = @import("watch_inputs").Inputs;
const effects = @import("publication_host").effects;
const Error = effects.Error;
const Stage = @import("stage/storage.zig").State;

pub const Dependency = struct {
    name: []const u8,
    header: ?[]const u8,
    c_imports: bool = false,
    dynamic_resources: bool = false,
    include_relocations: []const native_sources.Include = &.{},
};

pub const State = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    directory: []const u8,
    inputs: ?*Inputs,
    failure: *effects.Failure,
    native_modules: []project.NativeModule = &.{},
    bundled_files: std.ArrayList(native_sources.File) = .empty,
    dependencies: []Dependency = &.{},
};

pub fn bundleNativeModule(handle: *const anyopaque, index: u64, root: []const u8, includes: []const []const u8, record_bundle: bool) Error![]const []const u8 {
    const self = &Stage.get(handle).resources;
    const row: usize = @intCast(index);
    const native = &self.native_modules[row];

    const bundled = native_sources.write(self.io, self.allocator, self.directory, root, .{
        .name = native.name,
        .path = native.path,
        .header = native.header,
        .bundle_files = native.bundle_files,
        .include_paths = includes,
    }, self.inputs) catch |err| return self.failure.save(err);

    native.path = bundled.entry;
    native.include_paths = bundled.include_paths;

    self.dependencies[row] = .{
        .name = native.name,
        .header = native.header,
        .c_imports = bundled.c_imports,
        .dynamic_resources = bundled.dynamic_resources,
        .include_relocations = bundled.include_relocations,
    };

    self.bundled_files.appendSlice(self.allocator, bundled.files) catch |err| return self.failure.save(err);

    if (record_bundle) {
        const paths = self.allocator.alloc([]const u8, bundled.files.len) catch |err| return self.failure.save(err);

        for (bundled.files, paths) |file, *path| {
            path.* = file.path;
        }

        native.bundle_files = paths;
    }

    return bundled.include_paths;
}

pub const renderLibraryNativeAdapter = compiler.zig.host.cAdapter;
