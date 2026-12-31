const std = @import("std");
const rx_exports = @import("cli_source").rx_exports;
const compiler = @import("compiler");
const Compile = @import("../compilation/state.zig");
const project = @import("../project.zig");
const std_bundle = @import("../std_bundle/root.zig");
const analyze = @import("preparation/project.zig");
const generation = @import("../compilation/emit.zig");
const toolchain = @import("toolchain_cache");
const native = @import("../build/native.zig");
const collection = @import("collection.zig");
const library = @import("../library/analyze.zig");
const layouts = @import("cli_abi").layouts.@"zig:rx_execution_host";
const Text = layouts.ApplicationText;
const ApplicationLoad = layouts.ApplicationLoad;
const profile = @import("../profile_cmd.zig");

pub fn emitForProfile(allocator: std.mem.Allocator, options: compiler.CompileOptions) !?compiler.Result {
    var prepared = try analyze.run(allocator, .{ .io = options.io, .project = options.project, .writer = options.writer, .parse_cache = options.parse_cache.? }) orelse return null;

    defer prepared.analysis.deinit();

    var config = options;

    config.sources = prepared.sources;

    return try compiler.emitProgramVerified(allocator, config, &prepared.analysis);
}

pub const State = struct {
    context: *const Compile.Context,
    timing: ?Compile.Timing = null,
    loaded: project.Loaded = undefined,
    parsing: ?compiler.project.ParseCache = null,
    prepared: ?analyze.Result = null,
    cache: ?compiler.zig.GenerationCache = null,
    type_output: std.Io.Writer.Allocating,
    text: ?[]u8 = null,
    bundle: ?compiler.zig.ModuleBundle = null,
    paths: toolchain.Paths = undefined,
    native_project: project.Loaded = undefined,
    gateway: ?GatewayBuild = null,
    fn deinit(self: *State) void {
        if (self.bundle) |*bundle| {
            if (self.gateway != null) {
                if (bundle.runner) |runner| self.context.allocator.free(runner);
            }

            bundle.deinit();
        }

        if (self.gateway) |*build| build.deinit();
        if (self.text) |text| self.context.allocator.free(text);

        self.type_output.deinit();

        if (self.cache) |*active| active.deinit();
        if (self.prepared) |*prepared| prepared.analysis.deinit();
        if (self.parsing) |*parsing| parsing.deinit();
    }
    fn writeDiagnostic(self: *State, code: ?[]const u8, message: []const u8) !void {
        try self.context.stderr.writeAll(try rx_exports.cli_diagnostic(self.context.allocator, &.{
            .path = self.context.options.input, .code = code, .message = message, .position = null, .source = null,
        }));
    }
    fn reportFailure(self: *State, err: anyerror) !bool {
        if (err == error.OutOfMemory or err == error.InternalOverflow or err == error.Canceled) return err;
        try self.context.writeOperationFailure(self.context.options.input, null, err);

        return false;
    }
    fn inputs(self: *const State) ?*@import("watch_inputs").Inputs {
        return if (self.context.watch) |attempt| attempt.inputs else null;
    }

    fn generationCache(self: *State) ?*compiler.zig.GenerationCache {
        const options = &self.context.options;

        return if (options.native and options.cache) &self.cache.? else null;
    }

    fn configuration(self: *State) compiler.CompileOptions {
        const context = self.context;
        const options = &context.options;

        return .{
            .io = context.io,
            .concurrent_analysis = context.concurrent_analysis,
            .sources = self.prepared.?.sources,
            .project = self.loaded.project,
            .generation_cache = self.generationCache(),
            .compact = options.zig_format == .compact,
            .solver = options.solver,
            .verification_allocator = std.heap.smp_allocator,
            .writer = context.stderr,
            .type_output = if (options.output != null) &self.type_output.writer else null,
        };
    }
    fn reportDiagnostic(self: *State, issue: compiler.Diagnostic) !bool {
        defer issue.deinit();

        try self.writeDiagnostic(@tagName(issue.code), issue.message);

        return false;
    }
};

pub fn run(context: Compile.Context) !Compile.Status {
    var state: State = .{ .context = &context, .type_output = .init(context.allocator) };
    var arena = std.heap.ArenaAllocator.init(context.allocator);

    defer arena.deinit();
    defer state.deinit();

    if (context.options.self_profile or context.options.self_profile_json) state.timing = .{ .start = profile.nowNs(context.io) };

    const outcome = execute(&state, arena.allocator()) catch |err| {
        if (state.gateway == null) return err;

        _ = try state.reportFailure(err);

        return .failed;
    };

    if (outcome.diagnostic) |message| try context.stderr.print("{s}\n", .{message});
    if (outcome.stdout) |source| try context.stdout.writeAll(source);

    if (state.timing) |timing| {
        const hits = if (state.cache) |*cache| cache.reused else 0;
        const misses = if (state.cache) |*cache| cache.generated else 0;

        try timing.report(context, "rx_infer", hits, misses);
    }

    return outcome.status;
}

const entry = @import("cli_source").run_rx_application;
const Outcome = std.meta.Child(@FieldType(entry.Output, "outcome"));

fn execute(self: *State, allocator: std.mem.Allocator) !Outcome {
    const context = self.context;
    const cache_digest = @import("cache_identity").digest();

    var input = try rx_exports.initial_rx_application(allocator, &.{
        .input_path = context.options.input,
        .cache_digest = &cache_digest,
        .options = context.options,
    });

    while (true) {
        const step = try entry.executeIn(allocator, input, context.io);

        input.phase = step.phase;

        const start = if (self.timing != null) profile.nowNs(context.io) else 0;

        defer if (self.timing) |*timing| {
            const phase: Compile.Timing.Phase = switch (step.phase) {
                .Load, .GatewayLoad, .Cache, .GatewayCache => .load,
                .Analyze, .Verify, .GatewayAnalyzeServices, .GatewayLink => .analyze,
                .Backend => .zig_build,
                else => .emit,
            };

            timing.add(phase, start, profile.nowNs(context.io));
        };

        switch (step.phase) {
            .Load => input.loaded = try loadRxApplication(self),
            .Analyze => input.stores = try analyzeRxApplication(self),
            .Verify => input.valid = try verifyRxApplication(self),
            .Fpga => input.valid = try generateRxFpga(self),
            .Text => input.text = try emitRxApplicationText(self),
            .Cache, .GatewayCache => self.cache = try compiler.zig.GenerationCache.initPersistent(context.allocator, context.io, step.generation_path.?, cache_digest),
            .Modules => input.valid = try emitRxApplicationModules(self),
            .StoreModules => try emitStoreModules(self),
            .GatewayLoad => {
                self.gateway = .{};

                const analysis = step.gateway_analysis.?;

                if (analysis.failure) |failure| return switch (failure) {
                    inline else => |tag| @field(anyerror, @tagName(tag)),
                };

                input.gateway_routes = try collectGateway(self, analysis.paths.?);
            },
            .GatewayAnalyzeServices => {
                var configured = self.loaded;

                configured.config.exports = step.gateway_analysis.?.services.?;

                self.gateway.?.analyzed = try library.run(context.allocator, .{
                    .io = context.io, .backing = context.allocator, .loaded = configured, .writer = context.stderr,
                    .inputs = self.inputs(), .parse_cache = if (context.watch) |attempt| attempt.parse_cache else null,
                });

                input.valid = self.gateway.?.analyzed != null;
            },
            .GatewayLink => input.linked = try linkGatewayBuild(self),
            .GatewayServices => input.valid = try emitGatewayBuildServices(self),
            .GatewayAssemble => try assembleGatewayBuild(self, step.empty_gateway orelse false),
            .ReportCache => try generation.reportGeneration(&self.cache.?, context),
            .Toolchain => {
                self.paths = toolchain.resolve(context.io, context.allocator, context.environment) catch |err| {
                    if (err == error.OutOfMemory or err == error.InternalOverflow or err == error.Canceled) return err;

                    input.toolchain_failure = @errorName(err);

                    continue;
                };
            },
            .ResolveNative => try resolveRxNativeProject(self),
            .Backend => input.backend_status = try native.run(context, &self.bundle.?, &self.native_project, self.paths),
            .Done => return step.outcome.?,
            .Start, .GatewayStart => {},
        }
    }
}

fn loadRxApplication(self: *State) !ApplicationLoad {
    const context = self.context;

    self.loaded = project.loadWithInputs(context.io, context.allocator, context.options.input, context.options.project, self.inputs()) catch |err| {
        if (err == error.OutOfMemory or err == error.InternalOverflow or err == error.Canceled) return err;

        return .{ .entry = null, .root = "", .diagnostic = null, .error_name = @errorName(err), .has_library = null };
    };

    if (self.loaded.diagnostic) |message| {
        return .{ .entry = null, .root = "", .diagnostic = message, .error_name = null, .has_library = null };
    }

    _ = try std_bundle.apply(context.io, context.allocator, &self.loaded.project, context.options.std_bundle, context.environment);

    return .{ .entry = self.loaded.project.entry, .root = self.loaded.project.root_dir, .diagnostic = null, .error_name = null, .has_library = self.loaded.config.library != null };
}

fn analyzeRxApplication(self: *State) !?u64 {
    const context = self.context;
    const watched = if (context.watch) |attempt| attempt.parse_cache else null;
    self.parsing = .{ .allocator = context.backing, .keeps_replaced = true };

    self.prepared = analyze.run(context.allocator, .{
        .io = context.io,
        .project = self.loaded.project,
        .writer = context.stderr,
        .parse_cache = watched orelse &self.parsing.?,
        .inputs = self.inputs(),
    }) catch |err| {
        _ = try self.reportFailure(err);

        return null;
    };

    return if (self.prepared) |*prepared| prepared.analysis.value.ir.stores.count() else null;
}

fn verifyRxApplication(self: *State) !bool {
    const context = self.context;
    const prepared = &self.prepared.?;

    return compiler.verification.check(context.io, std.heap.smp_allocator, prepared.analysis.value.ir, prepared.sources, self.loaded.project.entry, .{
        .solver = context.options.solver,
        .output = context.options.output,
    }, context.stderr) catch |err| return self.reportFailure(err);
}

fn generateRxFpga(self: *State) !bool {
    const prepared = &self.prepared.?;

    return @import("../compilation/emit.zig").runFpga(self.context.*, &prepared.analysis.value.ir, prepared.sources, self.loaded.project.entry) catch |err| return self.reportFailure(err);
}

fn emitRxApplicationText(self: *State) !?Text {
    const result = try compiler.emitProgramVerified(self.context.allocator, self.configuration(), &self.prepared.?.analysis);

    if (result == .diagnostic) {
        _ = try self.reportDiagnostic(result.diagnostic);

        return null;
    }

    self.text = result.source;

    return .{ .source = result.source, .abi = self.type_output.written() };
}

fn emitRxApplicationModules(self: *State) !bool {
    const result = try compiler.emitModulesVerified(self.context.allocator, self.configuration(), &self.prepared.?.analysis);

    if (result == .diagnostic) return self.reportDiagnostic(result.diagnostic);

    self.bundle = result.bundle;

    return true;
}

fn emitStoreModules(self: *State) !void {
    const prepared = &self.prepared.?;
    const bundle = &self.bundle.?;
    const cache = self.generationCache();
    var scratch = std.heap.ArenaAllocator.init(bundle.arena.child_allocator);

    defer scratch.deinit();

    const initializers = try @import("rx_analysis").store.collectInitializers(scratch.allocator(), prepared.store_definitions, &prepared.analysis.value.ir, &.{});

    try compiler.zig.store_initializers.append(bundle, .{ .analysis = &prepared.analysis, .borrowed_initializers = initializers, .cache = cache });
    try compiler.zig.state.append(bundle, .{ .analysis = &prepared.analysis, .cache = cache });
}

fn resolveRxNativeProject(self: *State) !void {
    const bundle = &self.bundle.?;

    self.native_project = try @import("../project.zig").includeStandard(self.context.allocator, self.loaded, bundle.native_modules.import_names, self.paths.standard, bundle.modules);
}

const GatewayBuild = struct {
    documents: ?collection.Result = null,
    analyzed: ?library.Result = null,
    linked: ?compiler.library.Result = null,
    configuration: compiler.zig.gateway.Options = undefined,
    services: ?compiler.zig.LibraryBundle = null,
    fn deinit(self: *GatewayBuild) void {
        if (self.services) |*services| services.deinit();
        if (self.linked) |*linked| linked.deinit();
        if (self.analyzed) |*analyzed| analyzed.deinit();
        if (self.documents) |*documents| documents.deinit();
    }
};

fn collectGateway(self: *State, paths: anytype) !?@import("cli_abi").layouts.@"zig:rx_collection_host".GatewayRoutes {
    const context = self.context;
    const build = &self.gateway.?;

    build.documents = try collection.load(context.allocator, .{
        .io = context.io, .root = paths.root, .entry = paths.owner, .writer = context.stderr,
        .project = self.loaded.project, .inputs = self.inputs(),
        .parse_cache = if (context.watch) |attempt| attempt.parse_cache else null, .gateway_execution = true,
    });

    return if (build.documents) |*documents| documents.gateway_routes orelse error.ExpectedGateway else null;
}

fn linkGatewayBuild(self: *State) !bool {
    const build = &self.gateway.?;

    if (build.analyzed) |*analyzed| build.linked = try analyzed.link(self.context.allocator);

    const definition = &build.documents.?.gateway_analysis.?.value.definition;
    const routes = try compiler.zig.gateway.bindRoutes(self.context.allocator, definition, if (build.linked) |*linked| linked.exports else &.{});

    build.configuration = .{
        .routes = routes,
        .listen = definition.listen orelse @import("cli_source").cli_constants.@"zx.constants".gateway_default_listen,
        .protocol = if (definition.protocol) |p| @tagName(p) else "http",
        .security = if (definition.security) |s| @tagName(s) else "none",
        .max_header_bytes = definition.max_header_bytes,
        .max_body_bytes = definition.max_body_bytes,
    };

    return build.linked != null;
}

fn emitGatewayBuildServices(self: *State) !bool {
    const context = self.context;
    const options = &context.options;
    const build = &self.gateway.?;
    var sources = try build.analyzed.?.collectSources(context.allocator);

    defer sources.deinit(context.allocator);

    const emitted = try compiler.emitLibraryVerified(context.allocator, .{
        .io = context.io,
        .sources = sources.items,
        .project = self.loaded.project,
        .generation_cache = if (options.cache) &self.cache.? else null,
        .compact = options.zig_format == .compact,
        .solver = options.solver,
        .verification_allocator = std.heap.smp_allocator,
        .writer = context.stderr,
    }, &build.linked.?);

    if (emitted == .diagnostic) {
        defer emitted.diagnostic.deinit();

        try self.writeDiagnostic(@tagName(emitted.diagnostic.code), emitted.diagnostic.message);

        return false;
    }

    build.services = emitted.bundle;

    return true;
}

fn assembleGatewayBuild(self: *State, empty: bool) !void {
    const build = &self.gateway.?;

    self.bundle = if (empty)
        try compiler.zig.gateway.empty(self.context.allocator, build.configuration)

    else
        try compiler.zig.gateway.create(&build.linked.?, &build.services.?, build.configuration);

    build.services = null;
    self.bundle.?.runner = try compiler.zig.host.gateway(self.context.allocator);
}
