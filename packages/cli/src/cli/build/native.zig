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
const native = @import("cli_abi").native.@"zig:native_build_host";
const Inputs = @import("watch_inputs").Inputs;
const Invocation = std.meta.Child(application_entry.Input);
const Workspace = std.meta.Child(std.meta.Child(@FieldType(Invocation, "workspace")));
const NodeSources = std.meta.Child(std.meta.Child(@FieldType(Invocation, "node_sources")));
const ArtifactTarget = std.meta.Child(std.meta.Child(@FieldType(Invocation, "artifact_target")));
const PublicationInput = std.meta.Child(std.meta.Child(@FieldType(Invocation, "publication_input")));

comptime {
    const Prefix = std.zig.Server.Message.PathPrefix;
    const constants = source.backend_cache_constants.@"zx.constants";

    if (@typeInfo(Prefix).@"enum".tag_type != u8) @compileError("Unexpected Zig dependency prefix type");

    for (.{ .{ Prefix.zig_lib, constants.prefix_zig_lib }, .{ Prefix.local_cache, constants.prefix_local_cache }, .{ Prefix.global_cache, constants.prefix_global_cache } }) |pair| {
        if (@backingInt(pair[0]) != pair[1]) @compileError("Unexpected Zig dependency prefix value");
    }
}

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
    const tracking = if (context.watch) |watch| watch.inputs else null;
    const previous_backend = if (context.watch) |watch| watch.previous_backend else &.{};
    const observed_paths = if (tracking) |inputs| try inputs.paths(scratch) else &.{};
    const options = context.options;

    const target_query = if (options.target) |triple|
        std.Target.Query.parse(.{ .arch_os_abi = triple })

    else
        std.Target.Query{};

    const configured_target = if (options.target == null and try source.native_build_host_target.executeValue(scratch, &.{ .host = @tagName(builtin.cpu.arch) ++ "-" ++ @tagName(builtin.os.tag), .bundled = @import("bundle").zig_host })) try builtin.target.zigTriple(scratch) else null;
    const configured_global = context.environment.get("ZIG_GLOBAL_CACHE_DIR");
    const toolchain_root = if (configured_global == null) try @import("toolchain_cache").root(scratch, context.environment) else null;
    const observation_context = if (tracking) |inputs| inputs.context() else undefined;
    var random: [16]u8 = undefined;

    std.Io.random(context.io, &random);

    const module_sources = memory.borrowTextColumn("source", bundle.modules);
    var workspace: Workspace = undefined;
    var node_sources: NodeSources = undefined;
    var artifact: ArtifactTarget = undefined;
    var publication: PublicationInput = undefined;
    var publication_paths: std.meta.Child(@FieldType(PublicationInput, "paths")) = undefined;
    var publication_snapshot: std.meta.Child(@FieldType(PublicationInput, "snapshot")) = undefined;
    var snapshot: ?Inputs.Snapshot = null;

    defer if (snapshot) |*captured| captured.deinit();

    var invocation = (try source.initial_native_application.executeIn(scratch, &.{
        .abi = null,
        .registration = if (tracking != null) &observation_context else null,
        .output = options.output.?,
        .random = &random,
        .cli_options = &options,
        .entry_source = bundle.entry.source,
        .abi_input = &.{
            .names = bundle.type_names,
            .source = bundle.types,
            .modules = &.{ .specifiers = bundle.native_modules.specifiers, .identities = bundle.native_modules.identities },
            .scope = project.abi_scope,
            .natives = native_modules,
            .settings = project.native_settings,
            .files = @ptrCast(&generated_names),
            .root = project.project.root_dir,
        },
        .environment = &.{
            .names = context.environment.keys(),
            .values = context.environment.values(),
        },
        .version = builtin.zig_version_string,
        .configured_global = configured_global,
        .toolchain_root = toolchain_root,
        .bundled_runner = bundle.runner,
        .has_signature = bundle.signature != null,
        .native_ports = try hasNativePorts(scratch, bundle),
        .target = if (target_query) |query| &.{ .arch = if (query.cpu_arch) |arch| @tagName(arch) else null, .os = if (query.os_tag) |os| @tagName(os) else null, .host_arch = @tagName(builtin.cpu.arch), .host_os = @tagName(builtin.os.tag) } else |_| null,
        .command = &.{
            .tool = toolchain.executable,
            .library = toolchain.library,
            .target = configured_target,
            .libraries = project.config.libraries,
            .state = bundle.state_module,
            .imports = bundle.entry.imports,
        },
        .previous_backend = previous_backend,
        .observed_paths = observed_paths,
        .generated = &.{
            .count = bundle.modules.len,
            .names = @ptrCast(&generated_names),
            .sources = @ptrCast(&module_sources),
            .imports = @ptrCast(&generated_imports),
        },
        .native = &.{
            .modules = native_modules,
            .setup = &.{
                .root = project.project.root_dir,
                .includes = project.config.include_paths,
                .libraries = project.config.library_paths,
                .settings = project.native_settings,
            },
        },
    })).*;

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

        invocation = step.next.*;

        switch (step.phase) {
            .Done => break step,
            .Prepare => {},
            .RenderBindings => {
                const signature = bundle.signature.?;

                invocation.declaration = try @import("napi_declarations").render(scratch, signature.types, signature.input, signature.output);
            },
            .RenderResources => {
                node_sources = try renderNodeSources(scratch, bundle);
                invocation.node_sources = &node_sources;
            },
            .RenderWorkspace => {
                const resources = step.resources;

                const configuration = try std.json.Stringify.valueAlloc(scratch, .{
                    .options = step.cache_options.?.*,
                    .project = .{
                        .project = project.project,
                        .config = project.config,
                        .native_settings = project.native_settings,
                        .diagnostic = project.diagnostic,
                    },
                    .node_host_sources = if (resources) |files| files.node else &.{},
                    .node_sources = if (resources) |files| files.napi else &.{},
                }, .{});

                const result_source = try compiler.zig.host.result(scratch, options.result == .json);
                const runner = try runnerSource(scratch, bundle, step.runner);

                workspace = .{
                    .runner = runner,
                    .result = result_source,
                    .configuration = configuration,
                    .graph = try std.json.Stringify.valueAlloc(scratch, .{
                        .entry = bundle.entry.imports,
                        .modules = bundle.modules,
                        .abi_views = step.abi.?.views,
                        .state_module = bundle.state_module,
                    }, .{}),
                };

                invocation.workspace = &workspace;
            },
            .ResolveArtifact => {
                const target = if (options.target == null) builtin.target else
                    try std.zig.system.resolveTargetQuery(context.io, try target_query);

                artifact = .{
                    .format = switch (target.ofmt) {
                        inline else => |format| @field(@FieldType(ArtifactTarget, "format"), @tagName(format)),
                    },
                    .executable_suffix = target.os.tag.exeFileExt(target.cpu.arch),
                    .library_prefix = target.os.tag.libPrefix(target.abi),
                };

                invocation.artifact_target = &artifact;
            },
            .ReportTranslation => {
                if (step.response) |response| try reportTranslationFailure(context.io, response);

                return .failed;
            },
            .ReportObserved => {
                const observation = step.observation.?;
                const watch = context.watch.?;

                watch.backend_paths = try retainBackendPaths(watch.backend_owner.allocator(), observation.dependencies.paths);

                try backend.report(observation.response, context.stderr);
            },
            .PublishObserved => {
                const inputs = tracking.?;

                snapshot = try inputs.observed(if (inputs.retain_versions) inputs.arena.child_allocator else scratch);
                publication_paths = try Inputs.collectPaths(scratch, inputs);
                publication_snapshot = .{ .rows = snapshot.?.entries, .consistent = snapshot.?.consistent };

                publication = .{
                    .snapshot = &publication_snapshot,
                    .paths = &publication_paths,
                    .versioned = inputs.retain_versions,
                };

                invocation.publication_input = &publication;
            },
            .CompletePublication => {
                const completed = step.publication.?;

                if (completed.failure) |failure| return Inputs.observation.read.failure(failure);

                if (completed.publication_error) |failure| return switch (failure) {
                    inline else => |value| @field(anyerror, @tagName(value)),
                };

                if (completed.retain_updates) |updates| {
                    tracking.?.retainPublished(&snapshot.?, updates);

                    snapshot = null;
                }
            },
            .Start, .WorkspaceReady, .ObservedReady, .AuthorizePublication, .PublicationReady, .ObservedPublished => unreachable,
        }
    };

    if (result.completed) |status| return status;

    return switch (result.status.?) {
        .Success, .Failed, .BackendFailed, .Retry => unreachable,
        .InvalidTarget => if (target_query) |_| unreachable else |err| err,
        .IncompleteInputs => error.IncompleteBackendInputs,
        inline else => |failure| @field(anyerror, @tagName(failure)),
    };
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
