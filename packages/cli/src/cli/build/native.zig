const std = @import("std");
const backend = @import("backend_protocol");
const compiler = @import("compiler");
const builtin = @import("builtin");
const source = @import("cli_source");
const Compile = @import("../compilation/state.zig");
const Loaded = @import("../project.zig").Loaded;
const Paths = @import("toolchain_cache").Paths;
const Build = @import("../build.zig");
const State = Build.State;
const effects = @import("../sources/effects.zig");
const memory = @import("zx").memory;
const Error = effects.Error;
const layouts = @import("cli_abi").layouts.@"zig:native_build_host";
const NodeBindings = layouts.NodeBindings;
const CommandDestination = layouts.CommandDestination;
const ObservedResult = layouts.ObservedResult;
const BackendCache = layouts.BackendCache;
const NativeTranslation = layouts.NativeTranslation;
pub const preparation = @import("prepare.zig");
pub const Status = @import("cli_abi").native.@"zig:native_build_host".Status;
pub const CompilationStatus = @import("cli_abi").native.@"zig:compilation_host".Status;
pub const RxStatus = @import("cli_abi").native.@"zig:rx_execution_host".Status;

pub fn run(context: *const Compile.Context, bundle: *const compiler.zig.ModuleBundle, project: *const Loaded, toolchain: Paths) !Compile.Status {
    var state: State = .{
        .context = context,
        .bundle = bundle,
        .project = project,
        .toolchain = toolchain,
    };

    const entry = @import("cli_source").build_native_application;
    const reference = &state;
    var arena = std.heap.ArenaAllocator.init(context.allocator);

    defer arena.deinit();

    const scratch = arena.allocator();
    const native_modules = project.config.native_modules;
    const generated_names = memory.borrowTextColumn("name", bundle.modules);
    const generated_imports = memory.borrowReadColumn([]const []const u8, "imports", bundle.modules);
    const native_imports = memory.borrowReadColumn([]const []const u8, "dependencies", native_modules);
    var previous_backend: []const []const u8 = &.{};
    var observed_paths: []const []const u8 = &.{};

    if (context.watch) |watch| {
        previous_backend = watch.previous_backend;

        const observed_list = try scratch.alloc([]const u8, watch.inputs.entries.count());
        var entries = watch.inputs.entries.iterator();
        var index: usize = 0;

        while (entries.next()) |item| : (index += 1) {
            observed_list[index] = item.key_ptr.*;
        }

        observed_paths = observed_list;
    }

    const native_paths = @import("../project/native_paths.zig");
    var paths: native_paths.Paths = undefined;
    var module_columns: native_paths.NativeModules = undefined;

    paths.init(project, &context.allocator);
    module_columns.init(project);

    const options = context.options;

    const target_query = if (options.target) |triple|
        std.Target.Query.parse(.{ .arch_os_abi = triple })

    else
        std.Target.Query{};

    const backend_target: layouts.BackendTarget = if (target_query) |query| .{
        .arch = if (query.cpu_arch) |arch| @tagName(arch) else null,
        .os = if (query.os_tag) |os| @tagName(os) else null,
        .host_arch = @tagName(builtin.cpu.arch),
        .host_os = @tagName(builtin.os.tag),
        .node_library = options.node_library,
    } else |_| undefined;

    const host = @tagName(builtin.cpu.arch) ++ "-" ++ @tagName(builtin.os.tag);

    const configured_target: ?[]const u8 = if (options.target) |explicit| explicit else target: {
        const use_host_target = try @import("cli_source").native_build_host_target.executeValue(scratch, &.{
            .host = host,
            .bundled = @import("bundle").zig_host,
        });

        break :target if (use_host_target) try builtin.target.zigTriple(scratch) else null;
    };

    const Settings = std.meta.Child(@FieldType(std.meta.Child(entry.Input), "command"));

    const settings: Settings = .{
        .tool = toolchain.executable,
        .library = toolchain.library,
        .optimize = @tagName(options.optimize),
        .target = configured_target,
        .cpu = options.cpu,
        .libraries = project.config.libraries,
        .state = bundle.state_module,
        .imports = bundle.entry.imports,
    };

    const invocation: std.meta.Child(entry.Input) = .{
        .build = @ptrCast(&reference),
        .node = options.host == .node,
        .target = if (target_query) |_| &backend_target else |_| null,
        .assembly = options.assembly,
        .command = &settings,
        .observed = context.watch != null,
        .previous_backend = previous_backend,
        .observed_paths = observed_paths,
        .generated = &.{
            .count = bundle.modules.len,
            .names = @ptrCast(&generated_names),
            .imports = @ptrCast(&generated_imports),
        },
        .native = &.{
            .build = @ptrCast(&reference),
            .observed = context.watch != null,
            .count = native_modules.len,
            .imports = @ptrCast(&native_imports),
            .modules = &module_columns.view,
            .setup = &paths.setup,
            .abi_views = &state.abi_views.view,
        },
    };

    defer state.deinit();

    const result = entry.executeIn(scratch, &invocation, context.io) catch |err| return state.failure.unwrap(err);

    return switch (result) {
        .Success => .success,
        .Failed => .failed,
        .BackendFailed => .backend_failed,
        .Retry => .retry,
        .InvalidTarget => if (target_query) |_| unreachable else |err| err,
        .IncompleteInputs => error.IncompleteBackendInputs,
        .ConflictingOutputPaths => error.ConflictingOutputPaths,
        .NodeBindingWouldOverwriteFile => error.NodeBindingWouldOverwriteFile,
    };
}

pub fn status(result: anytype) Compile.Status {
    return switch (result) {
        .Success => .success,
        .Failed => .failed,
        .BackendFailed => .backend_failed,
        .Retry => .retry,
    };
}

pub fn sourceStatusAs(comptime Target: type, result: Compile.Status) Target {
    return switch (result) {
        .success => .Success,
        .failed => .Failed,
        .backend_failed => .BackendFailed,
        .retry => .Retry,
    };
}

pub fn sourceStatus(result: Compile.Status) Status {
    return sourceStatusAs(Status, result);
}

pub fn createBuildBindings(allocator: std.mem.Allocator, handle: *const anyopaque) (Error || std.mem.Allocator.Error)!*const NodeBindings {
    const self = State.get(handle);
    const bundle = self.bundle;

    const plan = @import("cli_source").node_binding_paths.executeIn(allocator, &.{
        .output = self.context.options.output.?,
        .runner = bundle.runner != null,
        .signature = bundle.signature != null,
    }) catch |err| return self.failure.save(err);

    switch (plan.status) {
        .Ready => {},
        .UnsupportedNodeRunner => return self.failure.save(error.UnsupportedNodeRunner),
        .NodeAddonExtensionRequired => return self.failure.save(error.NodeAddonExtensionRequired),
        .MissingNodeSignature => return self.failure.save(error.MissingNodeSignature),
    }

    const paths = plan.paths.?;
    const signature = bundle.signature.?;
    const declarations = @import("napi_declarations").render(allocator, signature.types, signature.input, signature.output) catch |err| return self.failure.save(err);
    const bindings = try allocator.create(NodeBindings);

    bindings.* = .{
        .module = paths.module,
        .declaration = paths.declaration,
        .module_source = paths.source,
        .declaration_source = declarations,
    };

    return bindings;
}

pub const Staged = struct {
    directory: []const u8,
    binary: []const u8,
    assembly: ?[]const u8,
    pub fn init(io: std.Io, allocator: std.mem.Allocator, options: @import("../options.zig").Options) !Staged {
        var random: [16]u8 = undefined;

        std.Io.random(io, &random);

        const files = (try source.open_staged_output.executeIn(allocator, &.{
            .binary = options.output.?,
            .assembly = options.assembly,
            .separator = &.{std.fs.path.sep},
            .random = &random,
        }, io)) orelse return error.ConflictingOutputPaths;

        return .{ .directory = files.directory, .binary = files.binary, .assembly = files.assembly };
    }
    pub fn deinit(self: Staged, io: std.Io) void {
        std.Io.Dir.cwd().deleteTree(io, self.directory) catch {};
    }
    pub fn publish(self: Staged, io: std.Io, allocator: std.mem.Allocator, options: @import("../options.zig").Options) !void {
        const host = @import("publication_host");
        var failure: host.Failure = .{};

        var directory: host.directory = .{
            .io = io,
            .allocator = allocator,
            .failure = &failure,
            .source = std.fs.path.dirname(self.binary).?,
        };

        defer directory.deinit();

        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        const cursor = &directory;
        const binary_target = options.output.?;

        const published = source.publish_staged.executeIn(arena.allocator(), &.{
            .binary_source = self.binary,
            .binary_target = binary_target,
            .assembly_source = self.assembly,
            .assembly_target = options.assembly,
            .directory = @ptrCast(&cursor),
        }, io) catch |err| return failure.unwrap(err);

        if (!published) return error.UnsupportedBuildArtifact;
    }
};

pub fn openStagedOutput(allocator: std.mem.Allocator, handle: *const anyopaque) (Error || std.mem.Allocator.Error)!*const CommandDestination {
    const self = State.get(handle);
    const context = self.context;
    const staged = Staged.init(context.io, context.allocator, context.options) catch |err| return self.failure.save(err);

    self.staged = staged;

    const files = try allocator.create(CommandDestination);

    files.* = .{ .binary = staged.binary, .assembly = staged.assembly };

    return files;
}

pub fn openBackendEnvironment(handle: *const anyopaque) Error!void {
    const self = State.get(handle);
    const context = self.context;
    const allocator = context.allocator;
    var entries = context.environment.array_hash_map.clone(allocator) catch |err| return self.failure.save(err);

    errdefer entries.deinit(allocator);
    entries.put(allocator, backend.constants.library_environment_key, self.toolchain.library) catch |err| return self.failure.save(err);

    self.environment = .{ .allocator = allocator, .array_hash_map = entries };
}

pub fn openBackendTranslation(allocator: std.mem.Allocator, handle: *const anyopaque) (Error || std.mem.Allocator.Error)!*const BackendCache {
    const self = State.get(handle);
    const context = self.context;
    const cache = Build.Observed.Cache.init(context.io, context.allocator, context.environment) catch |err| return self.failure.save(err);
    self.translation = .{ .arena = .init(context.allocator), .cache = cache };

    const paths = try allocator.create(BackendCache);

    paths.* = .{ .cwd = cache.cwd, .local = cache.local, .global = cache.global };

    return paths;
}

pub fn reportStagedTranslationFailure(handle: *const anyopaque) Error!void {
    const self = State.get(handle);
    const failure = &self.translation.?.pending.?;
    var buffer: [4096]u8 = undefined;
    var stderr = std.Io.File.stderr().writer(self.context.io, &buffer);

    failure.report(&stderr.interface) catch |err| return self.failure.save(err);
    stderr.interface.flush() catch |err| return self.failure.save(err);
}

pub fn spawnStagedBackend(handle: *const anyopaque, arguments: []const []const u8) Error!bool {
    const self = State.get(handle);
    const io = self.context.io;

    var child = std.process.spawn(io, .{
        .argv = arguments,
        .environ_map = &self.environment.?,
    }) catch |err| return self.failure.save(err);

    const termination = child.wait(io) catch |err| return self.failure.save(err);

    return termination == .exited and termination.exited == 0;
}

pub fn publishStagedBackend(handle: *const anyopaque) Error!void {
    const self = State.get(handle);
    const context = self.context;

    self.staged.?.publish(context.io, context.allocator, context.options) catch |err| return self.failure.save(err);
}

pub fn spawnObservedBackend(handle: *const anyopaque, arguments: []const []const u8) Error!void {
    const self = State.get(handle);
    const context = self.context;

    self.response = backend.process.run(context.io, context.allocator, arguments, &self.environment.?, .application) catch |err| return self.failure.save(err);
}

pub fn resolveObservedNativeInputs(handle: *const anyopaque, translation_failed: bool) Error!void {
    const self = State.get(handle);
    const context = self.context;
    const translation = &self.translation.?;
    const watch = context.watch.?;
    const response = if (translation_failed) &translation.pending else &self.response;
    self.observed = Build.Observed.resolveBatches(context.io, &response.*.?, translation.responses.items, translation.cache, self.toolchain.library, context.options, watch.inputs, watch.backend_owner.allocator()) catch |err| return self.failure.save(err);
    response.* = null;

    translation.deinit();

    self.translation = null;

    self.releaseEnvironment();
}

pub fn reportObservedNativeBuild(allocator: std.mem.Allocator, handle: *const anyopaque) (Error || std.mem.Allocator.Error)!*const ObservedResult {
    const self = State.get(handle);
    const response = &self.observed.?.response;
    const writer = self.context.stderr;

    response.report(writer) catch |err| return self.failure.save(err);

    const result = try allocator.create(ObservedResult);

    result.* = .{ .succeeded = response.succeeded, .inputs_complete = response.inputs_complete };

    return result;
}

pub fn publishObservedNativeBuild(handle: *const anyopaque, bindings: ?*const NodeBindings) Error!bool {
    const self = State.get(handle);
    const context = self.context;

    return self.observed.?.publish(context.io, context.allocator, context.watch.?.inputs, context.options, bindings) catch |err| self.failure.save(err);
}

pub fn spawnNativeTranslation(
    allocator: std.mem.Allocator,
    handle: *const anyopaque,
    arguments: []const []const u8,
    observed: bool,
) (Error || std.mem.Allocator.Error)!?*const NativeTranslation {
    const self = State.get(handle);
    const translation = &self.translation.?;
    var result = backend.process.run(self.context.io, translation.arena.child_allocator, arguments, &self.environment.?, .translation) catch |err| return self.failure.save(err);
    var transferred = false;

    defer if (!transferred) result.deinit();

    if (!result.succeeded) {
        translation.pending = result;
        transferred = true;

        return null;
    }

    const digest = try allocator.dupe(u8, &result.digest.?);

    if (observed) {
        try translation.responses.append(translation.arena.allocator(), result);

        transferred = true;
    }

    const generated = try allocator.create(NativeTranslation);

    generated.* = .{ .digest = digest, .adapter = try compiler.zig.host.cAdapter(allocator) };

    return generated;
}

pub fn preloadBackendPath(handle: *const anyopaque, path: []const u8) Error!void {
    const self = State.get(handle);
    const registration = @import("watch_inputs").observation.registration;

    registration.preload(self.context.watch.?.inputs, self.context.io, path) catch |err| return self.failure.save(err);
}

pub fn expireBackendPath(handle: *const anyopaque, path: []const u8) void {
    const entries = &State.get(handle).context.watch.?.inputs.entries;
    const entry = entries.getPtr(path) orelse return;

    if (entry.backend_preloaded) _ = entries.remove(path);
}

pub fn publishBackendPaths(handle: *const anyopaque) void {
    const self = State.get(handle);

    self.context.watch.?.backend_paths = self.observed.?.input_paths;
}
