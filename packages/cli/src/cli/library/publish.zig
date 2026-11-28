const std = @import("std");
const host = @import("publication_host");
const rule = @import("cli_source").library_stage_write;
const constants = @import("cli_source").library_publication_constants.@"zx.constants";
const storage = @import("stage/storage.zig");
const Error = storage.Error;
pub const Request = storage.Request;
pub const resources = @import("resources.zig");
pub const output = @import("stage/output.zig");
const InventoryState = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

const InventoryHost = struct {
    store_0: *InventoryState,
    pub fn commit(self: *InventoryHost, pending: anytype) error{}!void {
        if (pending.store_0) |next| self.store_0.* = next;
    }
};

pub fn write(request: Request) ![]const []const u8 {
    const directory = try std.Io.Dir.cwd().openDir(request.io, request.directory, .{});

    defer directory.close(request.io);

    var failure: host.Failure = .{};
    const modules = request.loaded.config.native_modules;

    const native: resources.State = .{
        .io = request.io,
        .allocator = request.allocator,
        .directory = request.directory,
        .inputs = request.inputs,
        .failure = &failure,
        .native_modules = try request.allocator.dupe(@import("../project.zig").NativeModule, modules),
        .dependencies = try request.allocator.alloc(resources.Dependency, modules.len),
    };

    var state: storage.State = .{ .request = request, .resources = native, .failure = &failure, .disk = .{ .io = request.io, .directory = directory } };
    const stage_ref = &state;
    const columns = @import("../project/native_paths.zig");
    var paths: columns.Paths = undefined;
    var native_columns: columns.NativeModules = undefined;

    paths.init(request.loaded, &request.allocator);
    native_columns.init(request.loaded);

    var collected: InventoryState = &.{ .paths = &.{}, .digests = &.{} };
    var inventory_host: InventoryHost = .{ .store_0 = &collected };

    const outcome = rule.executeIn(request.allocator, &.{
        .stage = @ptrCast(&stage_ref),
        .files = &state.files,
        .resources = &.{
            .resources = @ptrCast(&stage_ref),
            .directory = request.directory,
            .setup = &paths.setup,
            .modules = &native_columns.view,
            .count = modules.len,
        },
    }, &inventory_host, request.io) catch |err| return failure.unwrap(err);

    return outcome orelse error.InvalidLibraryInventory;
}

pub fn prepareStageAbi(handle: *const anyopaque) Error!void {
    const self = storage.State.get(handle);
    const request = self.request;

    self.abi = @import("../abi.zig").create(request.allocator, request.bundle, request.loaded) catch |err| return self.failure.save(err);
}

pub fn prepareStageLayout(handle: *const anyopaque, library_paths: []const []const u8) Error!void {
    const self = storage.State.get(handle);
    const request = self.request;
    const config = request.loaded.config;
    const plan = @import("publication/layout.zig").create(request.allocator, config, request.library, request.bundle) catch |err| return self.failure.save(err);

    self.layout = plan;

    self.config = .{
        .name = plan.name,
        .version = plan.version,
        .library = constants.library_file,
        .exports = plan.exports,
        .private = config.private,
        .native_modules = self.resources.native_modules,
        .libraries = config.libraries,
        .library_paths = library_paths,
    };

    self.borrowFiles();
}
