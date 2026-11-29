const std = @import("std");
const backend = @import("backend_protocol");
const compiler = @import("compiler");
const builtin = @import("builtin");
const source = @import("cli_source");
const Compile = @import("../compilation/state.zig");
const project_model = @import("../project.zig");
const Loaded = project_model.Loaded;
const Paths = @import("toolchain_cache").Paths;
const memory = @import("zx").memory;
const layouts = @import("cli_abi").layouts.@"zig:native_build_host";
const abi_input = @import("../abi/input.zig");
const native = @import("cli_abi").native.@"zig:native_build_host";
const observed = @import("observed.zig");
const Inputs = @import("watch_inputs").Inputs;
const Invocation = std.meta.Child(application_entry.Input);
const Workspace = std.meta.Child(std.meta.Child(@FieldType(Invocation, "workspace")));
const NodeSources = std.meta.Child(std.meta.Child(@FieldType(Invocation, "node_sources")));
const ObservedBuild = std.meta.Child(std.meta.Child(@FieldType(Invocation, "observed_result")));
pub const Status = @import("cli_abi").native.@"zig:native_build_host".Status;
pub const CompilationStatus = @import("cli_abi").native.@"zig:compilation_host".Status;
pub const RxStatus = @import("cli_abi").native.@"zig:rx_execution_host".Status;
const application_entry = source.build_native_application;

fn emptyHistory(comptime State: type) std.meta.Child(State) {
    return .{ .responses = &.{}, .pending = null };
}

pub fn run(context: *const Compile.Context, bundle: *const compiler.zig.ModuleBundle, project: *const Loaded, toolchain: Paths) !Compile.Status {
    var arena = std.heap.ArenaAllocator.init(context.allocator);

    defer arena.deinit();

    const scratch = arena.allocator();
    const native_modules = project.config.native_modules;
    const generated_names = memory.borrowTextColumn("name", bundle.modules);
    const generated_imports = memory.borrowReadColumn([]const []const u8, "imports", bundle.modules);
    const native_imports = memory.borrowReadColumn([]const []const u8, "dependencies", native_modules);
    const tracking = if (context.watch) |watch| watch.inputs else null;
    const previous_backend = if (context.watch) |watch| watch.previous_backend else &.{};
    const observed_paths = if (tracking) |inputs| try inputs.paths(scratch) else &.{};
    var native_input: project_model.NativeInput = undefined;

    native_input.init(project);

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

    const Settings = std.meta.Child(@FieldType(std.meta.Child(application_entry.Input), "command"));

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

    const environment = try processEnvironment(scratch, context.environment);
    const configured_global = context.environment.get("ZIG_GLOBAL_CACHE_DIR");
    const toolchain_root = if (configured_global == null) try @import("toolchain_cache").root(scratch, context.environment) else null;

    const protocol: layouts.ProtocolConfig = .{
        .version = backend.protocol.version,
        .config_size = backend.protocol.config_size,
        .digest_size = backend.protocol.digest_size,
    };

    const observation_context = if (tracking) |inputs| inputs.context() else undefined;
    var random: [16]u8 = undefined;

    std.Io.random(context.io, &random);

    var borrowed_abi: abi_input.Borrowed = undefined;
    const abi = borrowed_abi.init(bundle.native_modules, bundle.modules, project);
    const module_sources = memory.borrowTextColumn("source", bundle.modules);

    const workspace_modules: std.meta.Child(@FieldType(Workspace, "modules")) = .{
        .count = bundle.modules.len,
        .paths = @ptrCast(&generated_names),
        .sources = @ptrCast(&module_sources),
    };

    var identity: std.meta.Child(@FieldType(Workspace, "identity")) = undefined;
    var workspace: Workspace = undefined;
    var node_sources: NodeSources = undefined;
    var observed_build: ObservedBuild = undefined;

    var invocation: Invocation = .{
        .phase = .Start,
        .registration = if (tracking != null) &observation_context else null,
        .output = options.output.?,
        .random = &random,
        .files = null,
        .declaration = null,
        .bindings = null,
        .resources = null,
        .node_sources = null,
        .cli_options = &options,
        .abi_input = &.{
            .names = bundle.type_names,
            .source = bundle.types,
            .identities = bundle.native_modules.identities,
            .plan = &abi,
        },
        .workspace = null,
        .observed_result = null,
        .observation = null,
        .observed_published = false,
        .environment = environment,
        .protocol = &protocol,
        .configured_global = configured_global,
        .toolchain_root = toolchain_root,
        .node = options.host == .node,
        .separator = &.{std.fs.path.sep},
        .bundled_runner = bundle.runner,
        .has_signature = bundle.signature != null,
        .native_ports = try hasNativePorts(scratch, bundle),
        .target = if (target_query) |_| &backend_target else |_| null,
        .assembly = options.assembly,
        .command = &settings,
        .previous_backend = previous_backend,
        .observed_paths = observed_paths,
        .generated = &.{
            .count = bundle.modules.len,
            .names = @ptrCast(&generated_names),
            .imports = @ptrCast(&generated_imports),
        },
        .native = &.{
            .environment = environment,
            .protocol = &protocol,
            .observed = context.watch != null,
            .count = native_modules.len,
            .imports = @ptrCast(&native_imports),
            .modules = &native_input.modules,
            .setup = &native_input.setup,
        },
    };

    defer if (invocation.files) |files| {
        std.Io.Dir.cwd().deleteTree(context.io, files.directory) catch {};
    };

    const execution = Inputs.executionAllocator(tracking, scratch);
    var store_host = try Inputs.StoreHost(application_entry, emptyHistory).init(execution, tracking);

    const result = while (true) {
        const step = application_entry.executeIn(execution, &invocation, &store_host, context.io) catch |err| {
            if (invocation.phase == .Prepare) switch (@as(anyerror, err)) {
                error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
                else => {},
            };

            return err;
        };

        switch (step.phase) {
            .Done => break step.status.?,
            .Prepare => {
                invocation.phase = .Prepare;
                invocation.files = step.files;
                invocation.bindings = step.bindings;
            },
            .RenderBindings => {
                const signature = bundle.signature.?;

                invocation.declaration = try @import("napi_declarations").render(scratch, signature.types, signature.input, signature.output);
            },
            .RenderResources => {
                node_sources = try renderNodeSources(scratch, bundle);
                invocation.node_sources = &node_sources;
            },
            .RenderWorkspace => {
                const rendered = step.abi.?;

                try abi_input.requireValid(rendered.status);

                const resources = step.resources;

                const configuration = try std.json.Stringify.valueAlloc(scratch, .{
                    .options = step.cache_options.?.*,
                    .project = project,
                    .node_host_sources = if (resources) |files| files.node else &.{},
                    .node_sources = if (resources) |files| files.napi else &.{},
                }, .{});

                const result_source = try compiler.zig.host.result(scratch, options.result == .json);
                const runner = try runnerSource(scratch, bundle, step.runner);

                identity = .{
                    .entry = bundle.entry.source,
                    .abi = rendered.source,
                    .runner = runner,
                    .result = result_source,
                    .configuration = configuration,
                    .graph = try std.json.Stringify.valueAlloc(scratch, .{
                        .entry = bundle.entry.imports,
                        .modules = bundle.modules,
                        .abi_views = rendered.views,
                        .state_module = bundle.state_module,
                    }, .{}),
                };

                workspace = .{
                    .separator = invocation.separator,
                    .identity = &identity,
                    .views = rendered.views,
                    .modules = &workspace_modules,
                };
                invocation.resources = resources;
                invocation.workspace = &workspace;
                invocation.phase = .WorkspaceReady;
            },
            .ResolveArtifact => {
                observed_build = step.observed_result.?.*;

                if (observed_build.response.response.status != .BackendFailed) {
                    observed_build.executable = try observed.artifactName(context.io, scratch, options);
                }

                invocation.observed_result = &observed_build;
                invocation.phase = .ObservedReady;
            },
            .ReportTranslation => {
                if (step.response) |response| try reportTranslationFailure(context.io, response);

                break .Failed;
            },
            .ReportObserved => {
                const observation = step.observation.?;
                const watch = context.watch.?;

                watch.backend_paths = try retainBackendPaths(watch.backend_owner.allocator(), observation.dependencies.paths);

                try backend.report(observation.response, context.stderr);

                invocation.observation = observation;
                invocation.bindings = step.bindings;
                invocation.phase = .AuthorizePublication;
            },
            .PublishObserved => {
                invocation.observed_published = try observed.publish(context.io, scratch, context.watch.?.inputs, options, invocation.observation.?, invocation.bindings);
                invocation.phase = .ObservedPublished;
            },
            .PublishStaged => {
                const files = invocation.files.?;

                try publishStaged(context.io, scratch, files.binary, invocation.output);

                invocation.phase = .StagedPublished;
            },
            .Start, .WorkspaceReady, .ObservedReady, .AuthorizePublication, .ObservedPublished, .StagedPublished => unreachable,
        }
    };

    return switch (result) {
        .Success => .success,
        .Failed => .failed,
        .BackendFailed => .backend_failed,
        .Retry => .retry,
        .InvalidTarget => if (target_query) |_| unreachable else |err| err,
        .UnsupportedNodeTarget => error.UnsupportedNodeTarget,
        .UnsupportedHostReference => error.UnsupportedHostReference,
        .UnsupportedNodeRunner => error.UnsupportedNodeRunner,
        .UnsupportedWasmRunner => error.UnsupportedWasmRunner,
        .MissingApplicationSignature => error.MissingApplicationSignature,
        .NodeImportLibraryRequired => error.NodeImportLibraryRequired,
        .IncompleteInputs => error.IncompleteBackendInputs,
        .UnsupportedBuildArtifact => error.UnsupportedBuildArtifact,
        .NodeAddonExtensionRequired => error.NodeAddonExtensionRequired,
        .MissingNodeSignature => error.MissingNodeSignature,
        .InvalidBackendProtocol => error.InvalidBackendProtocol,
        .BackendVersionMismatch => error.BackendVersionMismatch,
        .BackendDiagnosticsTooComplex => error.BackendDiagnosticsTooComplex,
        .IncompleteBackendResponse => error.IncompleteBackendResponse,
        .ConflictingOutputPaths => error.ConflictingOutputPaths,
        .NodeBindingWouldOverwriteFile => error.NodeBindingWouldOverwriteFile,
    };
}

const EnvironmentEntry = @import("cli_abi").native.@"zig:native_build_host".EnvironmentEntry;

fn processEnvironment(allocator: std.mem.Allocator, map: *const std.process.Environ.Map) ![]const EnvironmentEntry {
    const keys = map.keys();
    const values = map.values();
    const entries = try allocator.alloc(layouts.EnvironmentEntry, keys.len);
    const rows = try allocator.alloc(EnvironmentEntry, keys.len);

    for (keys, values, entries, rows) |name, value, *entry_value, *row| {
        entry_value.* = .{ .name = name, .value = value };
        row.* = entry_value;
    }

    return rows;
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

fn retainBackendPaths(allocator: std.mem.Allocator, paths: []const []const u8) ![]const []const u8 {
    const retained = try allocator.alloc([]const u8, paths.len);

    for (paths, retained) |path, *row| row.* = try allocator.dupe(u8, path);

    return retained;
}

pub fn spawnBackend(allocator: std.mem.Allocator, io: std.Io, request: *const layouts.ProcessRequest) !*const layouts.ProcessResult {
    var environment: std.process.Environ.Map = .init(allocator);

    defer environment.array_hash_map.deinit(allocator);

    for (request.environment) |entry_value| {
        try environment.array_hash_map.put(allocator, entry_value.name, entry_value.value);
    }

    const captured = try backend.spawn(io, allocator, request.argv, &environment, request.request);
    const result = try allocator.create(layouts.ProcessResult);

    result.* = .{ .stdout = captured.stdout, .stderr = captured.stderr, .exited = captured.exited };

    return result;
}

fn reportTranslationFailure(io: std.Io, result: *const layouts.ReceivedResponse) !void {
    try backend.checkStatus(result.response.status);

    var buffer: [4096]u8 = undefined;
    var stderr = std.Io.File.stderr().writer(io, &buffer);

    try backend.report(result, &stderr.interface);
    try stderr.interface.flush();
}

fn publishStaged(io: std.Io, allocator: std.mem.Allocator, binary: []const u8, output: []const u8) !void {
    const directory = try std.Io.Dir.cwd().openDir(io, std.fs.path.dirname(binary).?, .{ .iterate = true });

    defer directory.close(io);

    const published = try source.publish_staged.executeIn(allocator, &.{
        .binary_source = binary,
        .binary_target = output,
        .directory = @import("publication_host").handleValue(directory),
    }, io);

    if (!published) return error.UnsupportedBuildArtifact;
}

fn hasNativePorts(allocator: std.mem.Allocator, bundle: *const compiler.zig.ModuleBundle) !bool {
    const signature = bundle.signature orelse return false;

    return try compiler.ir.containsNativeReference(allocator, signature.types, signature.input) or
        try compiler.ir.containsNativeReference(allocator, signature.types, signature.output);
}

fn runnerSource(allocator: std.mem.Allocator, bundle: *const compiler.zig.ModuleBundle, kind: ?native.RunnerKind) ![]const u8 {
    const runner = kind orelse return bundle.runner.?;
    const stateful = bundle.state_module != null;
    const signature = bundle.signature.?;

    return switch (runner) {
        .Node => compiler.zig.host.node.runner(allocator, stateful),
        .Wasm => compiler.zig.host.wasm(allocator, stateful, .{ .types = signature.types, .id = signature.output }),
        .Cli => compiler.zig.host.cli(allocator, stateful, .{ .types = signature.types, .id = signature.output }),
    };
}

fn renderNodeSources(allocator: std.mem.Allocator, bundle: *const compiler.zig.ModuleBundle) !NodeSources {
    const node = compiler.zig.host.node;
    const signature = bundle.signature.?;
    const stateful = bundle.state_module != null;
    const api = @import("napi_resources").files[0];

    return .{
        .context = try node.context(allocator, stateful),
        .task = try node.task(allocator, stateful),
        .enqueue = try node.enqueue(allocator, stateful),
        .bridge = try node.napi.render(allocator, signature.types, signature.input, signature.output),
        .api_path = api.path,
        .api_source = api.source,
    };
}
