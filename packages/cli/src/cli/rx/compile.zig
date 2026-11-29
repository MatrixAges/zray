const std = @import("std");
const compiler = @import("compiler");
const Compile = @import("../compilation/state.zig");
const project = @import("../project.zig");
const analyze = @import("preparation/project.zig");
const generation = @import("../compilation/emit.zig");
const toolchain = @import("toolchain_cache");
const native = @import("../build/native.zig");
const gateway_analysis = @import("gateway/analyze.zig");
const layouts = @import("cli_abi").layouts.@"zig:rx_execution_host";
const Text = layouts.ApplicationText;
const ApplicationLoad = layouts.ApplicationLoad;

pub const State = struct {
    context: *const Compile.Context,
    loaded: project.Loaded = undefined,
    parsing: ?compiler.project.ParseCache = null,
    prepared: ?analyze.Result = null,
    cache: ?compiler.zig.GenerationCache = null,
    type_output: std.Io.Writer.Allocating,
    text: ?[]u8 = null,
    text_view: Text = undefined,
    bundle: ?compiler.zig.ModuleBundle = null,
    store_memory: ?std.heap.ArenaAllocator = null,
    initializers: []const compiler.zig.store_initializers.Initializer.Borrowed = &.{},
    paths: toolchain.Paths = undefined,
    native_project: project.Loaded = undefined,
    gateway: ?GatewayBuild = null,
    fn closeStore(self: *State) void {
        if (self.store_memory) |*scratch| scratch.deinit();

        self.store_memory = null;
        self.initializers = &.{};
    }
    fn deinit(self: *State) void {
        self.closeStore();

        if (self.bundle) |*bundle| {
            if (self.gateway != null) {
                if (bundle.runner) |runner| self.context.allocator.free(runner);
            }

            bundle.deinit();
        }

        if (self.gateway) |*build| build.deinit(self.context.allocator);
        if (self.text) |text| self.context.allocator.free(text);

        self.type_output.deinit();

        if (self.cache) |*active| active.deinit();
        if (self.prepared) |*prepared| prepared.analysis.deinit();
        if (self.parsing) |*parsing| parsing.deinit();
    }
    fn reportFailure(self: *State, err: anyerror) !bool {
        if (err == error.OutOfMemory or err == error.Canceled) return err;
        try self.context.stderr.print("{s}: {s}\n", .{ self.context.options.input, @errorName(err) });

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
            .solver = options.solver,
            .verification_allocator = std.heap.page_allocator,
            .writer = context.stderr,
            .type_output = if (options.output != null) &self.type_output.writer else null,
        };
    }
    fn reportDiagnostic(self: *State, issue: compiler.Diagnostic) !bool {
        defer issue.deinit();

        try self.context.stderr.print("{s}: {t}: {s}\n", .{ self.context.options.input, issue.code, issue.message });

        return false;
    }
};

pub fn run(context: Compile.Context) !Compile.Status {
    var state: State = .{ .context = &context, .type_output = .init(context.allocator) };
    var arena = std.heap.ArenaAllocator.init(context.allocator);

    defer arena.deinit();
    defer state.deinit();

    const outcome = execute(&state, arena.allocator()) catch |err| {
        if (state.gateway == null) return err;

        _ = try state.reportFailure(err);

        return .failed;
    };

    if (outcome.diagnostic) |message| try context.stderr.print("{s}\n", .{message});
    if (outcome.stdout) |source| try context.stdout.writeAll(source);

    return native.status(outcome.status);
}

const entry = @import("cli_source").run_rx_application;
const Input = std.meta.Child(entry.Input);
const Outcome = std.meta.Child(@FieldType(std.meta.Child(entry.Output), "outcome"));

fn execute(self: *State, allocator: std.mem.Allocator) !Outcome {
    const context = self.context;
    const settings = try @import("cli_source").compile_settings.executeIn(context.allocator, &context.options);
    var loaded: ApplicationLoad = undefined;

    var input: Input = .{
        .phase = .Start,
        .input_path = context.options.input,
        .settings = settings,
        .loaded = null,
        .stores = null,
        .valid = false,
        .linked = false,
        .text = null,
        .backend_status = .Failed,
    };

    while (true) {
        const step = try entry.executeIn(allocator, &input, context.io);

        input.phase = step.phase;

        switch (step.phase) {
            .Load => {
                loaded = try loadRxApplication(self);
                input.loaded = &loaded;
            },
            .Analyze => input.stores = try analyzeRxApplication(self),
            .Verify => input.valid = try verifyRxApplication(self),
            .Fpga => input.valid = try generateRxFpga(self),
            .Text => input.text = try emitRxApplicationText(self),
            .Cache, .GatewayCache => try openRxApplicationCache(self),
            .Modules => input.valid = try emitRxApplicationModules(self),
            .CollectInitializers => try collectRxInitializers(self),
            .EmitInitializers => try emitRxInitializers(self),
            .EmitState => try emitRxState(self),
            .GatewayLoad => input.valid = try loadGatewayBuild(self),
            .GatewayLink => input.linked = try linkGatewayBuild(self),
            .GatewayBind => try bindGatewayBuildRoutes(self),
            .GatewaySources => try collectGatewayBuildSources(self),
            .GatewayServices => input.valid = try emitGatewayBuildServices(self),
            .GatewayAssemble => try assembleGatewayBuild(self),
            .GatewayEmpty => try assembleEmptyGatewayBuild(self),
            .GatewayRunner => try attachGatewayRunner(self),
            .ReportCache => try reportRxApplicationCache(self),
            .Toolchain => input.valid = try resolveRxToolchain(self),
            .ResolveNative => try resolveRxNativeProject(self),
            .Backend => input.backend_status = try runRxBackend(self),
            .Done => return step.outcome.?,
            .Start, .GatewayStart => {},
        }
    }
}

fn loadRxApplication(self: *State) !ApplicationLoad {
    const context = self.context;

    self.loaded = project.loadWithInputs(context.io, context.allocator, context.options.input, context.options.project, self.inputs()) catch |err| {
        if (err == error.OutOfMemory or err == error.Canceled) return err;

        return .{ .entry = null, .diagnostic = null, .error_name = @errorName(err) };
    };

    if (self.loaded.diagnostic) |message| {
        return .{ .entry = null, .diagnostic = message, .error_name = null };
    }

    return .{ .entry = self.loaded.project.entry, .diagnostic = null, .error_name = null };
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

    return compiler.verification.check(context.io, std.heap.page_allocator, prepared.analysis.value.ir, prepared.sources, self.loaded.project.entry, .{
        .solver = context.options.solver,
        .output = context.options.output,
    }, context.stderr) catch |err| return self.reportFailure(err);
}

fn generateRxFpga(self: *State) !bool {
    const prepared = &self.prepared.?;

    return @import("../compilation/emit.zig").runFpga(self.context.*, &prepared.analysis.value.ir, prepared.sources, self.loaded.project.entry) catch |err| return self.reportFailure(err);
}

fn openRxApplicationCache(self: *State) !void {
    const context = self.context;

    self.cache = try generation.openGeneration(context.io, context.allocator, self.loaded.project.root_dir);
}

fn emitRxApplicationText(self: *State) !?*const Text {
    const result = try compiler.emitProgramVerified(self.context.allocator, self.configuration(), &self.prepared.?.analysis);

    if (result == .diagnostic) {
        _ = try self.reportDiagnostic(result.diagnostic);

        return null;
    }

    self.text = result.source;
    self.text_view = .{ .source = result.source, .abi = self.type_output.written() };

    return &self.text_view;
}

fn emitRxApplicationModules(self: *State) !bool {
    const result = try compiler.emitModulesVerified(self.context.allocator, self.configuration(), &self.prepared.?.analysis);

    if (result == .diagnostic) return self.reportDiagnostic(result.diagnostic);

    self.bundle = result.bundle;

    return true;
}

fn collectRxInitializers(self: *State) !void {
    const prepared = &self.prepared.?;

    self.store_memory = .init(self.bundle.?.arena.child_allocator);
    self.initializers = try @import("rx_analysis").store.collectInitializers(self.store_memory.?.allocator(), prepared.store_definitions, &prepared.analysis.value.ir, &.{});
}

fn emitRxInitializers(self: *State) !void {
    try compiler.zig.store_initializers.append(&self.bundle.?, .{
        .analysis = &self.prepared.?.analysis,
        .borrowed_initializers = self.initializers,
        .cache = self.generationCache(),
    });
}

fn emitRxState(self: *State) !void {
    try compiler.zig.state.append(&self.bundle.?, .{
        .analysis = &self.prepared.?.analysis,
        .cache = self.generationCache(),
    });

    self.closeStore();
}

fn reportRxApplicationCache(self: *State) !void {
    try generation.reportGeneration(&self.cache.?, self.context);
}

fn resolveRxToolchain(self: *State) !bool {
    const context = self.context;
    self.paths = toolchain.resolve(context.io, context.allocator, context.environment) catch |err| return self.reportFailure(err);

    return true;
}

fn resolveRxNativeProject(self: *State) !void {
    const bundle = &self.bundle.?;

    self.native_project = try @import("../project.zig").includeStandard(self.context.allocator, self.loaded, bundle.native_modules.import_names, self.paths.standard, bundle.modules);
}

fn runRxBackend(self: *State) !native.RxStatus {
    const result = try native.run(self.context, &self.bundle.?, &self.native_project, self.paths);

    return native.sourceStatusAs(native.RxStatus, result);
}

const GatewayBuild = struct {
    analyzed: ?gateway_analysis.Result = null,
    linked: ?compiler.library.Result = null,
    configuration: compiler.zig.gateway.Options = undefined,
    sources: std.ArrayList(compiler.project.Source) = .empty,
    services: ?compiler.zig.LibraryBundle = null,
    fn deinit(self: *GatewayBuild, allocator: std.mem.Allocator) void {
        if (self.services) |*services| services.deinit();

        self.sources.deinit(allocator);

        if (self.linked) |*linked| linked.deinit();
        if (self.analyzed) |*analyzed| analyzed.deinit();
    }
};

fn loadGatewayBuild(self: *State) !bool {
    const context = self.context;

    self.gateway = .{};
    const build = &self.gateway.?;

    build.analyzed = try gateway_analysis.run(context.allocator, .{
        .io = context.io,
        .loaded = self.loaded,
        .writer = context.stderr,
        .inputs = if (context.watch) |attempt| attempt.inputs else null,
        .parse_cache = if (context.watch) |attempt| attempt.parse_cache else null,
    });

    return build.analyzed != null;
}

fn linkGatewayBuild(self: *State) !bool {
    const build = &self.gateway.?;

    build.linked = try build.analyzed.?.link(self.context.allocator);

    return build.linked != null;
}

fn bindGatewayBuildRoutes(self: *State) !void {
    const build = &self.gateway.?;
    const definition = &build.analyzed.?.gateway.value.definition;
    const routes = try compiler.zig.gateway.bindRoutes(self.context.allocator, definition, if (build.linked) |*library| library.exports else &.{});

    build.configuration = .{
        .routes = routes,
        .listen = definition.listen orelse @import("cli_source").gateway_default_listen.@"zx.constants".default_listen,
        .max_header_bytes = definition.max_header_bytes,
        .max_body_bytes = definition.max_body_bytes,
    };
}

fn collectGatewayBuildSources(self: *State) !void {
    const build = &self.gateway.?;

    build.sources = try build.analyzed.?.services.?.collectSources(self.context.allocator);
}

fn emitGatewayBuildServices(self: *State) !bool {
    const context = self.context;
    const options = &context.options;
    const build = &self.gateway.?;

    const emitted = try compiler.emitLibraryVerified(context.allocator, .{
        .io = context.io,
        .sources = build.sources.items,
        .project = self.loaded.project,
        .generation_cache = if (options.cache) &self.cache.? else null,
        .solver = options.solver,
        .verification_allocator = std.heap.page_allocator,
        .writer = context.stderr,
    }, &build.linked.?);

    if (emitted == .diagnostic) {
        defer emitted.diagnostic.deinit();

        try context.stderr.print("{s}: {t}: {s}\n", .{ options.input, emitted.diagnostic.code, emitted.diagnostic.message });

        return false;
    }

    build.services = emitted.bundle;

    return true;
}

fn assembleGatewayBuild(self: *State) !void {
    const build = &self.gateway.?;

    self.bundle = try compiler.zig.gateway.create(&build.linked.?, &build.services.?, build.configuration);
    build.services = null;

    build.sources.deinit(self.context.allocator);

    build.sources = .empty;
}

fn assembleEmptyGatewayBuild(self: *State) !void {
    self.bundle = try compiler.zig.gateway.empty(self.context.allocator, self.gateway.?.configuration);
}

fn attachGatewayRunner(self: *State) !void {
    self.bundle.?.runner = try compiler.zig.host.gateway(self.context.allocator);
}
