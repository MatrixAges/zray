const std = @import("std");
const host = @import("publication_host");
const rule = @import("cli_source").library_stage_write;
const constants = @import("cli_source").library_publication_constants.@"zx.constants";
const bundle_abi = @import("../abi.zig");
const storage = @import("stage/storage.zig");
const Error = storage.Error;
const stage_abi = @import("cli_abi").layouts.@"zig:library_stage_host";
const Layout = stage_abi.PublicationLayout;
const Export = @import("../../package/manifest/model.zig").Export;
const Module = @import("compiler").zig.host.library.Module;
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

    var state: storage.State = .{ .request = request, .resources = native, .failure = &failure, .directory = directory };
    const stage_ref = &state;
    const columns = @import("../project/native_paths.zig");
    var paths: columns.Paths = undefined;
    var native_columns: columns.NativeModules = undefined;

    paths.init(request.loaded, &request.allocator);
    native_columns.init(request.loaded);

    var collected: InventoryState = &.{ .paths = &.{}, .digests = &.{} };
    var inventory_host: InventoryHost = .{ .store_0 = &collected };
    const layout = storage.LayoutRows.init(request);
    const config = &request.loaded.config;

    const layout_input: storage.LayoutInput = .{
        .package = &.{ .name = config.name, .version = config.version },
        .legacy = config.exports.len == 0,
        .exports = &.{ .names = @ptrCast(&layout.exported), .count = layout.exported.count },
        .generated = &layout.generated.input(),
        .public = &layout.public.input(),
    };

    var abi_columns: bundle_abi.Borrowed = undefined;
    const bundle = request.bundle;
    const abi_plan = abi_columns.init(bundle.native_modules, bundle.modules, request.loaded);

    const abi: bundle_abi.Input = .{
        .names = bundle.type_names,
        .source = bundle.types,
        .identities = bundle.native_modules.identities,
        .plan = &abi_plan,
    };

    const outcome = rule.executeIn(request.allocator, &.{
        .abi = &abi,
        .stage = @ptrCast(&stage_ref),
        .layout = &layout_input,
        .files = &state.files,
        .resources = &.{
            .resources = @ptrCast(&stage_ref),
            .directory = request.directory,
            .setup = &paths.setup,
            .modules = &native_columns.view,
            .count = modules.len,
        },
    }, &inventory_host, request.io) catch |err| return failure.unwrap(err);

    try bundle_abi.requireValid(outcome.abi_status);

    return outcome.paths orelse error.InvalidLibraryInventory;
}

pub fn prepareStageLayout(handle: *const anyopaque, abi: *const stage_abi.StageAbi, plan: *const Layout, library_paths: []const []const u8, unbundled: []const *const stage_abi.UnbundledModule) Error!void {
    const self = storage.State.get(handle);
    const request = self.request;
    const config = request.loaded.config;

    if (!plan.valid) return self.failure.save(error.ConflictingModuleName);

    self.abi = bundle_abi.files(request.allocator, abi) catch |err| return self.failure.save(err);
    self.generated_modules = moduleRows(request.allocator, plan.generated) catch |err| return self.failure.save(err);
    self.public_modules = moduleRows(request.allocator, plan.public) catch |err| return self.failure.save(err);
    const exports = request.allocator.alloc(Export, plan.exports.len) catch |err| return self.failure.save(err);

    for (plan.exports, exports) |item, *slot| {
        slot.* = .{ .path = item.path, .module = item.module, .source = item.source };
    }

    for (unbundled) |item| {
        const row: usize = @intCast(item.index);
        const module = &self.resources.native_modules[row];

        module.include_paths = item.includes;
        self.resources.dependencies[row] = .{ .name = module.name, .header = module.header, .c_imports = item.c_imports };
    }

    self.config = .{
        .name = plan.package.name,
        .version = plan.package.version,
        .library = constants.library_file,
        .exports = exports,
        .private = config.private,
        .native_modules = self.resources.native_modules,
        .libraries = config.libraries,
        .library_paths = library_paths,
    };

    self.borrowFiles();
}

fn moduleRows(allocator: std.mem.Allocator, rows: @FieldType(Layout, "generated")) std.mem.Allocator.Error![]const Module {
    const modules = try allocator.alloc(Module, rows.len);

    for (rows, modules) |item, *slot| {
        slot.* = .{ .name = item.name, .path = item.path, .dependencies = item.dependencies };
    }

    return modules;
}
