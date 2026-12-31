const std = @import("std");
const zx = @import("zx");
const backend = @import("backend_protocol");
const compiler = @import("compiler");
const builtin = @import("builtin");
const source = @import("cli_source");
const Compile = @import("../compilation/state.zig");
const project_model = @import("../project.zig");
const Loaded = project_model.Loaded;
const Paths = @import("toolchain_cache").Paths;
const memory = zx.memory;
const layouts = @import("cli_abi").layouts.@"zig:native_build_host";
const Inputs = @import("watch_inputs").Inputs;
const Invocation = application_entry.Input;
const Workspace = std.meta.Child(@FieldType(Invocation, "workspace"));
const NodeSources = std.meta.Child(@FieldType(Invocation, "node_sources"));
const Signature = std.meta.Child(@FieldType(Invocation, "signature"));
const TypeEdges = @FieldType(Signature, "types");
const BundleSignature = std.meta.Child(@FieldType(compiler.zig.ModuleBundle, "signature"));
const DiagnosticParts = std.meta.Child(@FieldType(application_entry.Output, "diagnostic"));
const ArtifactTarget = std.meta.Child(@FieldType(Invocation, "artifact_target"));
const PublicationInput = std.meta.Child(@FieldType(Invocation, "publication_input"));

comptime {
    const Prefix = std.zig.Server.Message.PathPrefix;
    const constants = source.cli_constants.@"zx.constants";

    if (@typeInfo(Prefix).@"enum".tag_type != u8) @compileError("Unexpected Zig dependency prefix type");

    for (.{ .{ Prefix.zig_lib, constants.cache_prefix_zig_lib }, .{ Prefix.local_cache, constants.cache_prefix_local_cache }, .{ Prefix.global_cache, constants.cache_prefix_global_cache } }) |pair| {
        if (@backingInt(pair[0]) != pair[1]) @compileError("Unexpected Zig dependency prefix value");
    }
}

const application_entry = source.build_native_application;
const diff = @import("diff/verify.zig");

fn hostLinkerAvailable(io: std.Io) bool {
    if (builtin.os.tag != .macos or builtin.cpu.arch != .x86_64) return true;

    std.Io.Dir.cwd().access(io, "/usr/bin/xcrun", .{}) catch return false;

    return true;
}

fn emptyHistory(comptime State: type) State {
    return .{ .responses = &.{}, .pending = null };
}

pub fn run(context: *const Compile.Context, bundle: *const compiler.zig.ModuleBundle, project: *const Loaded, toolchain: Paths) !Compile.Status {
    const primary = try runSingle(context, bundle, project, toolchain);

    if (!diff.isEnabled(context.environment, "ZXC_BACKEND_DIFF")) return primary;

    return diff.verify(context, bundle, project, toolchain, primary, runSingle);
}

fn runSingle(context: *const Compile.Context, bundle: *const compiler.zig.ModuleBundle, project: *const Loaded, toolchain: Paths) !Compile.Status {
    var arena = std.heap.ArenaAllocator.init(context.allocator);

    defer arena.deinit();

    const scratch = arena.allocator();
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

    const configured_target = if (options.target == null and try source.cli_exports.native_build_host_target(scratch, .{ .host = @tagName(builtin.cpu.arch) ++ "-" ++ @tagName(builtin.os.tag), .bundled = @import("bundle").zig_host })) try builtin.target.zigTriple(scratch) else null;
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
    var publication_paths: @FieldType(PublicationInput, "paths") = undefined;
    var publication_snapshot: @FieldType(PublicationInput, "snapshot") = undefined;
    var snapshot: ?Inputs.Snapshot = null;

    defer if (snapshot) |*captured| captured.deinit();

    var signature_edges: Signature = undefined;
    var type_edges: TypeEdges = undefined;

    if (bundle.signature) |value| {
        type_edges = try zx.columns.bridge(TypeEdges, scratch, value.types);

        signature_edges = .{
            .input = @backingInt(value.input),
            .output = @backingInt(value.output),
            .types = type_edges,
        };
    }

    const AbiInputField = @FieldType(Invocation, "abi_input");
    const AbiInput = if (@typeInfo(AbiInputField) == .optional) @typeInfo(AbiInputField).optional.child else AbiInputField;
    const GeneratedField = @FieldType(Invocation, "generated");
    const Generated = if (@typeInfo(GeneratedField) == .optional) @typeInfo(GeneratedField).optional.child else GeneratedField;
    const zx_columns = zx.columns;

    var invocation = try source.rx_exports.initial_native_application(scratch, &.{
        .abi = null,
        .registration = if (tracking != null) observation_context else null,
        .output = options.output.?,
        .random = &random,
        .cli_options = options,
        .entry_source = bundle.entry.source,
        .abi_input = .{
            .names = bundle.type_names,
            .source = bundle.types,
            .modules = .{ .specifiers = bundle.native_modules.specifiers, .identities = bundle.native_modules.identities },
            .scope = project.abi_scope,
            .natives = project.config.native_modules,
            .settings = project.native_settings,
            .files = zx_columns.columns(@FieldType(AbiInput, "files"), generated_names),
            .root = project.project.root_dir,
        },
        .environment = .{
            .names = context.environment.keys(),
            .values = context.environment.values(),
        },
        .version = builtin.zig_version_string,
        .configured_global = configured_global,
        .toolchain_root = toolchain_root,
        .bundled_runner = bundle.runner,
        .signature = if (bundle.signature != null) signature_edges else null,
        .target = if (target_query) |query| .{
            .arch = if (query.cpu_arch) |arch| @tagName(arch) else null,
            .os = if (query.os_tag) |os| @tagName(os) else null,
            .host_arch = @tagName(builtin.cpu.arch),
            .host_linker = hostLinkerAvailable(context.io),
            .host_os = @tagName(builtin.os.tag),
        } else |_| null,
        .command = .{
            .tool = toolchain.executable,
            .library = toolchain.library,
            .target = configured_target,
            .libraries = project.config.libraries,
            .state = bundle.state_module,
            .imports = bundle.entry.imports,
        },
        .previous_backend = previous_backend,
        .observed_paths = observed_paths,
        .generated = .{
            .count = bundle.modules.len,
            .names = zx_columns.columns(@FieldType(Generated, "names"), generated_names),
            .sources = zx_columns.columns(@FieldType(Generated, "sources"), module_sources),
            .imports = zx_columns.columns(@FieldType(Generated, "imports"), generated_imports),
        },
        .native = .{
            .includes = project.config.include_paths,
            .libraries = project.config.library_paths,
        },
    });

    defer if (invocation.files) |files| {
        std.Io.Dir.cwd().deleteTree(context.io, files.directory) catch {};
    };

    const execution = Inputs.executionAllocator(tracking, scratch);
    var store_host = try Inputs.StoreHost(application_entry, emptyHistory).init(execution, tracking);

    const result = while (true) {
        const step = application_entry.executeIn(execution, invocation, &store_host, context.io) catch |err| {
            if (invocation.phase == .Prepare) switch (@as(anyerror, err)) {
                error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
                else => {},
            };

            return err;
        };

        invocation = step.next;

        switch (step.phase) {
            .Done => break step,
            .Prepare => {},
            .RenderBindings => {
                const signature = bundle.signature.?;

                invocation.declaration = compiler.zig.host.node.napi.declarations(scratch, signature.types, signature.input, signature.output) catch |err|
                    return reportNodeRenderFailure(context, err);
            },
            .RenderResources => {
                node_sources = renderNodeSources(scratch, bundle.signature.?, step.stateful.?) catch |err|
                    return reportNodeRenderFailure(context, err);

                invocation.node_sources = node_sources;
            },
            .RenderWorkspace => {
                const resources = step.resources;

                workspace = .{
                    .options = try fingerprintJson(scratch, step.cache_options.?),
                    .project = try fingerprintJson(scratch, project.project),
                    .config = try fingerprintJson(scratch, project.config),
                    .native_settings = try fingerprintJson(scratch, project.native_settings),
                    .diagnostic = try fingerprintJson(scratch, project.diagnostic),
                    .node = try fingerprintJson(scratch, if (resources) |files| files.node else &.{}),
                    .napi = try fingerprintJson(scratch, if (resources) |files| files.napi else &.{}),
                    .entry = try fingerprintJson(scratch, bundle.entry.imports),
                    .modules = try fingerprintModules(scratch, bundle.modules),
                    .abi_views = try fingerprintJson(scratch, step.abi.?.views),
                    .state_module = try fingerprintJson(scratch, bundle.state_module),
                    .runner = if (step.runner) |kind| try runnerSource(scratch, bundle.signature.?, step.stateful.?, kind) else bundle.runner.?,
                    .result = try compiler.zig.host.result(scratch, step.result_json.?),
                };

                invocation.workspace = workspace;
            },
            .ResolveArtifact => {
                const target = if (options.target == null) builtin.target else
                    try std.zig.system.resolveTargetQuery(context.io, try target_query);

                artifact = .{
                    .format = switch (target.ofmt) {
                        inline else => |format| @field(@FieldType(ArtifactTarget, "format"), @tagName(format)),
                    },
                    .executable_suffix = target.os.tag.exeFileExt(target.cpu.arch),
                    .os = @tagName(target.os.tag),
                    .abi = @tagName(target.abi),
                };

                invocation.artifact_target = artifact;
            },
            .ReportTranslation => {
                try reportTranslationFailure(context.io, step.diagnostic.?);

                return .failed;
            },
            .ReportObserved => {
                const observation = step.observation.?;
                const watch = context.watch.?;

                watch.backend_paths = try retainBackendPaths(watch.backend_owner.allocator(), observation.dependencies.paths);

                try backend.report(step.diagnostic.?, context.stderr);
            },
            .PublishObserved => {
                const inputs = tracking.?;

                snapshot = try inputs.observed(if (inputs.retain_versions) inputs.arena.child_allocator else scratch);
                publication_paths = try Inputs.collectPaths(scratch, inputs);
                publication_snapshot = .{ .rows = snapshot.?.entries, .consistent = snapshot.?.consistent };

                publication = .{
                    .snapshot = publication_snapshot,
                    .paths = publication_paths,
                    .versioned = inputs.retain_versions,
                };

                invocation.publication_input = publication;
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

pub fn spawnBackend(allocator: std.mem.Allocator, io: std.Io, request: layouts.ProcessRequest) !layouts.ProcessResult {
    var environment: std.process.Environ.Map = .init(allocator);

    defer environment.array_hash_map.deinit(allocator);

    for (request.environment) |entry_value| {
        try environment.array_hash_map.put(allocator, entry_value.name, entry_value.value);
    }

    const captured = try backend.spawn(io, allocator, request.argv, &environment, request.request);
    var lru_arena = std.heap.ArenaAllocator.init(allocator);

    defer lru_arena.deinit();

    _ = source.build_lru_record_and_prune.executeIn(lru_arena.allocator(), .{ .argv = request.argv, .build_root = ".zxc/build", .max_entries = 16 }, io) catch {};

    return .{ .stdout = captured.stdout, .stderr = captured.stderr, .exited = captured.exited };
}

fn reportTranslationFailure(io: std.Io, diagnostic: DiagnosticParts) !void {
    var buffer: [4096]u8 = undefined;
    var stderr = std.Io.File.stderr().writer(io, &buffer);

    try backend.report(diagnostic, &stderr.interface);
    try stderr.interface.flush();
}

fn reportNodeRenderFailure(context: *const Compile.Context, err: error{ OutOfMemory, InternalOverflow, UnsupportedNodeType }) !Compile.Status {
    if (err != error.UnsupportedNodeType) return err;
    try context.stderr.print("{s}: {t}: Node.js bindings do not support a type in the application input or output\n", .{ context.options.input, err });

    return .failed;
}

fn fingerprintModules(allocator: std.mem.Allocator, modules: []const compiler.zig.ModuleFile) ![]const u8 {
    const Spec = std.meta.Elem(@typeInfo(@TypeOf(source.watch_exports.build_modules_fingerprint)).@"fn".param_types[1].?);
    const items = try allocator.alloc(Spec, modules.len);

    for (modules, items) |module, *slot| slot.* = .{ .name = module.name, .source = module.source, .imports = module.imports };

    return source.watch_exports.build_modules_fingerprint(allocator, items);
}

fn fingerprintJson(allocator: std.mem.Allocator, value: anytype) ![]const u8 {
    var buffer: [1024]u8 = undefined;
    var hashing = std.Io.Writer.Hashing(zx.simd.SimdBlake3).init(&buffer);

    std.json.Stringify.value(value, .{}, &hashing.writer) catch return error.OutOfMemory;
    hashing.writer.flush() catch return error.OutOfMemory;

    var digest: [32]u8 = undefined;

    hashing.hasher.final(&digest);

    const hex = std.fmt.bytesToHex(digest, .lower);

    return allocator.dupe(u8, &hex);
}

fn runnerSource(allocator: std.mem.Allocator, signature: BundleSignature, stateful: bool, runner: @import("cli_abi").native.@"zig:native_build_host".RunnerKind) ![]const u8 {
    return switch (runner) {
        .Node => compiler.zig.host.node.runner(allocator, stateful),
        .Wasm => compiler.zig.host.wasm(allocator, stateful, .{ .types = signature.types, .input = signature.input, .id = signature.output }),
        .Cli => compiler.zig.host.cli(allocator, stateful, .{ .types = signature.types, .input = signature.input, .id = signature.output }),
    };
}

fn renderNodeSources(allocator: std.mem.Allocator, signature: BundleSignature, stateful: bool) !NodeSources {
    const node = compiler.zig.host.node;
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
