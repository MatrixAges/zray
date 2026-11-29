const std = @import("std");
const compiler = @import("compiler");
const Loaded = @import("../project.zig").Loaded;
const Inputs = @import("watch_inputs").Inputs;
const Disk = @import("../cache.zig");
const Libraries = @import("../library/inputs.zig");
const sources = @import("../sources.zig");
const toolchain = @import("toolchain_cache");
const Export = @import("../../package/manifest/model.zig").Export;
const layouts = @import("cli_abi").layouts.@"zig:compilation_host";
const StageFailure = layouts.StageFailure;
const Dependencies = layouts.CompilationDependencies;
const rules = @import("cli_source");
const Entry = rules.compile_command;
pub const Options = std.meta.Child(std.meta.Child(rules.arguments.Output));
const SemanticWalk = rules.walk_semantic_cache;
const Store0 = std.meta.Child(@FieldType(SemanticWalk.zx_pending, "store_0"));
const Store1 = std.meta.Child(@FieldType(SemanticWalk.zx_pending, "store_1"));
const WalkInput = std.meta.Child(SemanticWalk.Input);
const Event = std.meta.Child(std.meta.Child(@FieldType(WalkInput, "event")));

const StoreHost = struct {
    store_0: *Store0,
    store_1: *Store1,
    pub fn commit(self: *StoreHost, pending: SemanticWalk.zx_pending) error{}!void {
        if (pending.store_0) |value| self.store_0.* = value;
        if (pending.store_1) |value| self.store_1.* = value;
    }
};

fn initialCacheStore(comptime Pointer: type) Pointer {
    if (@hasField(std.meta.Child(Pointer), "keys")) return &.{ .keys = &.{}, .values = &.{}, .buckets = &.{} };

    return &.{ .loaded = 0, .discarded = 0, .written = 0, .native_loaded = 0, .native_written = 0 };
}

pub const Status = enum { success, failed, retry, backend_failed };

pub const Context = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    backing: std.mem.Allocator,
    /// The caller guarantees `allocator` and its parents are threadsafe.
    concurrent_analysis: bool = false,
    options: Options,
    environment: *const std.process.Environ.Map,
    stdout: *std.Io.Writer,
    stderr: *std.Io.Writer,
    watch: ?*@import("../watch/driver/storage.zig").Attempt = null,
};

pub const State = struct {
    context: Context,
    library_inputs: ?Inputs = null,
    loaded: Loaded = undefined,
    semantic: ?compiler.project.SemanticCache = null,
    storage: ?Disk = null,
    libraries: ?Libraries = null,
    swapped: bool = false,
    sources: []const compiler.project.Source = &.{},
    analyzed: ?compiler.AnalysisResult = null,
    generation: ?compiler.zig.GenerationCache = null,
    text: ?[]u8 = null,
    bundle: ?compiler.zig.ModuleBundle = null,
    paths: toolchain.Paths = undefined,
    library_build: ?LibraryBuild = null,
    pub fn options(self: *const State) *const Options {
        return &self.context.options;
    }
    pub fn inputs(self: *State) ?*Inputs {
        if (self.context.watch) |attempt| return attempt.inputs;
        if (self.library_inputs) |*observed| return observed;

        return null;
    }

    pub fn watchingParses(self: *const State) ?*compiler.project.ParseCache {
        return if (self.context.watch) |attempt| attempt.parse_cache else null;
    }
    fn deinit(self: *State) void {
        const allocator = self.context.allocator;

        if (self.text) |text| allocator.free(text);
        if (self.generation) |*cache| cache.deinit();
        if (self.bundle) |*bundle| bundle.deinit();
        if (self.analyzed) |*analyzed| analyzed.deinit();
        if (self.swapped) std.mem.swap(compiler.project.ParseCache, self.watchingParses().?, &self.semantic.?.parse_cache);
        if (self.libraries) |*libraries| libraries.deinit();
        if (self.storage) |*storage| storage.deinit();
        if (self.semantic) |*semantic| semantic.deinit();
        if (self.library_inputs) |*observed| observed.deinit();
    }
};

pub fn run(context: Context) !Status {
    var state: State = .{ .context = context };
    const settings = try rules.compile_settings.executeIn(context.allocator, &context.options);
    const emit = @import("emit.zig");
    var arena = std.heap.ArenaAllocator.init(context.allocator);

    defer arena.deinit();
    defer state.deinit();

    const allocator = arena.allocator();
    const Request = std.meta.Child(Entry.Input);
    var formatted: std.meta.Child(std.meta.Child(@FieldType(Request, "formatted"))) = undefined;

    var request: Request = .{
        .formatted = null,
        .settings = settings,
        .watching = context.watch != null,
        .input = context.options.input,
        .explicit_config = context.options.config_kind != null,
        .formatting_notice = @import("lint").source.formatting_required,
        .stage = .Initial,
        .source = null,
        .project_failure = null,
        .dependencies = null,
        .cache_error = null,
        .cache_stats = null,
        .generation_stats = null,
        .analysis_diagnostic = null,
        .accepted = false,
        .toolchain_error = null,
        .zig_version = @import("bundle").zig_version,
        .text = null,
        .module_issue = null,
    };

    var store_0 = initialCacheStore(Store0);
    var store_1 = initialCacheStore(Store1);
    var cache_host: StoreHost = .{ .store_0 = &store_0, .store_1 = &store_1 };

    const result = while (true) {
        const step = try Entry.executeIn(allocator, &request, context.io);

        if (step.notice) |notice| try context.stderr.writeAll(notice);
        if (step.statistics) |statistics| try context.stderr.writeAll(statistics);

        request.stage = step.status;

        switch (step.status) {
            .ResolveEntry => request.input = try resolveEntry(&state, step.track_library orelse false),
            .LoadProject => request.project_failure = try loadProject(allocator, &state),
            .ReadDependencies => {
                request.source = step.source;
                request.dependencies = try readDependencies(allocator, &state, step.source.?, settings.cache, settings.cache and settings.native);
            },
            .LoadCache => request.cache_error = (try walkCache(&arena, &state, &cache_host, step.source_count.?)).error_name,
            .Analyze => request.analysis_diagnostic = try emit.analyzeCompilation(&state, settings.cache),
            .Verify => request.accepted = try emit.verifyCompilationProgram(&state),
            .Fpga => request.accepted = try emit.generateCompilationFpga(&state),
            .FormatSource => {
                request.source = step.source;
                formatted = try @import("../lint/source.zig").formatSource(allocator, step.source.?, request.input);
                request.formatted = &formatted;
            },
            .EmitText => request.text = try emit.emitCompilationText(allocator, &state, request.source.?),
            .EmitModules => {
                const emitted = try emit.emitCompilationModules(allocator, &state, request.source.?, step.generation_path);

                request.module_issue = emitted.issue;
            },
            .SaveCache => {
                const cache = try walkCache(&arena, &state, &cache_host, null);

                request.cache_error = cache.error_name;
                request.cache_stats = cache.stats;
            },
            .GenerationReport => request.generation_stats = try emit.finishCompilationGeneration(allocator, &state, settings.cache_stats),
            .ResolveToolchain => request.toolchain_error = try emit.resolveCompilationToolchain(&state),
            .BuildModules => return emit.buildCompilationModules(&state),
            .PublishText => continue,
            else => break step,
        }
    };

    if (result.diagnostic) |message| {
        try context.stderr.writeAll(message);
        if (!(result.defer_diagnostic_flush orelse false)) try context.stderr.flush();
    }

    if (result.flush_diagnostics orelse false) try context.stderr.flush();
    if (result.stdout) |source| try context.stdout.writeAll(source);

    return switch (result.status) {
        .Success => .success,
        .Failed => .failed,
        .BackendFailed => .backend_failed,
        .Retry => .retry,
        .Linting => runLint(state.context),
        .Configuration => @import("../configuration/root.zig").run(state.context),
        .RunRx => @import("../rx/compile.zig").run(state.context),
        .LibraryProof => runLibraryProof(&state),
        .LibraryBuild => runLibraryBuild(&state, result.library_manifest orelse false),
        else => unreachable,
    };
}

fn runLint(context: Context) !Status {
    const action = try @import("cli_source").lint_command.executeIn(context.allocator, &.{
        .input_path = context.options.input,
        .explicit_kind = @import("../configuration/root.zig").toLayout(context.options.config_kind),
        .workspace = context.options.workspace_lint,
        .semantic = context.options.semantic_lint,
    });

    const configuration = @import("../configuration/root.zig");
    const semantic = @import("../lint/semantic.zig");

    return switch (action) {
        .Workspace => semantic.runWorkspace(context),
        .Semantic => semantic.run(context),
        .Configuration => configuration.run(context),
        .InvalidInput => invalid: {
            try context.stderr.writeAll("lint requires ZX, RX, pkg.yaml, pkg.lock.json or an explicit --kind selection\n");

            break :invalid .failed;
        },
        .Source => @import("../lint/source.zig").run(context),
    };
}

fn resolveEntry(self: *State, track_library: bool) ![]const u8 {
    const context = &self.context;

    if (track_library) {
        self.library_inputs = try Inputs.init(context.io, context.allocator);
    }

    const observed = self.inputs();
    const path = try sources.modulePath(context.io, context.allocator, context.options.input, true, null, observed);

    context.options.input = path;

    if (observed) |inputs| try inputs.add(context.io, path);

    return path;
}

fn stageFailure(allocator: std.mem.Allocator, path: ?[]const u8, message: []const u8) std.mem.Allocator.Error!*const StageFailure {
    const issue = try allocator.create(StageFailure);

    issue.* = .{ .path = path, .message = message };

    return issue;
}

fn loadProject(allocator: std.mem.Allocator, self: *State) !?*const StageFailure {
    const context = &self.context;
    const options = &context.options;

    self.loaded = @import("../project.zig").loadWithInputs(context.io, context.allocator, options.input, options.project, self.inputs()) catch |err| {
        if (err == error.OutOfMemory or err == error.Canceled) return err;

        return try stageFailure(allocator, options.project orelse "pkg.yaml", @errorName(err));
    };

    const diagnostic = self.loaded.diagnostic orelse return null;

    return try stageFailure(allocator, null, diagnostic);
}

fn runLibraryProof(self: *State) !Status {
    const context = &self.context;

    const result = executeLibraryProof(self) catch |err| {
        if (err == error.OutOfMemory or err == error.Canceled) return err;
        try context.stderr.print("{s}: public module verification: {s}\n", .{ context.options.input, @errorName(err) });
        try context.stderr.flush();

        return .failed;
    };

    return result;
}

fn runLibraryBuild(self: *State, manifest: bool) !Status {
    const context = &self.context;

    const result = executeLibraryBuild(self, manifest) catch |err| {
        if (err == error.OutOfMemory or err == error.Canceled) return err;
        try context.stderr.print("{s}: library build: {s}\n", .{ context.options.input, @errorName(err) });
        try context.stderr.flush();

        return .failed;
    };

    return result;
}

const LibraryBuild = struct {
    configured: Loaded,
    fallback: [1]Export = undefined,
    analyzed: ?@import("../library/analyze.zig").Result = null,
    library: ?compiler.library.Result = null,
    sources: std.ArrayList(compiler.project.Source) = .empty,
    bundle: ?compiler.zig.LibraryBundle = null,
    native: Loaded = undefined,
    staging: ?[]const u8 = null,
    managed_paths: []const []const u8 = &.{},
    pub fn deinit(self: *LibraryBuild, context: *const Context) void {
        if (self.staging) |path| std.Io.Dir.cwd().deleteTree(context.io, path) catch {};
        if (self.bundle) |*bundle| bundle.deinit();

        self.sources.deinit(context.allocator);

        if (self.library) |*library| library.deinit();
        if (self.analyzed) |*result| result.deinit();
    }
};

fn executeLibraryBuild(self: *State, manifest: bool) !Status {
    const context = &self.context;
    const rule = rules.library_build;
    self.library_build = .{ .configured = self.loaded };

    defer {
        self.library_build.?.deinit(context);

        self.library_build = null;
    }

    var input: std.meta.Child(rule.Input) = .{
        .stage = .Start,
        .has_exports = self.loaded.config.exports.len != 0,
        .fallback_entry = if (manifest) self.loaded.config.entry else self.loaded.project.entry,
        .watching = context.watch != null,
        .accepted = false,
        .cwd = self.inputs().?.cwd,
        .random = null,
        .windows = @import("builtin").os.tag == .windows,
    };

    const emit = @import("emit.zig");
    var random: [16]u8 = undefined;
    const build = &self.library_build.?;

    while (true) {
        const step = try rule.executeIn(context.allocator, &input);

        input.stage = step.stage;

        switch (step.stage) {
            .Start => unreachable,
            .Analyze => {
                if (step.fallback) |fallback| {
                    build.fallback = .{.{ .path = fallback.path, .source = fallback.source }};
                    build.configured.config.exports = &build.fallback;
                }

                build.analyzed = try @import("../library/analyze.zig").run(context.allocator, .{
                    .io = context.io,
                    .backing = context.backing,
                    .loaded = build.configured,
                    .writer = context.stderr,
                    .inputs = self.inputs().?,
                    .parse_cache = if (context.watch) |attempt| attempt.parse_cache else null,
                    .preserve_zig_entry = true,
                });

                input.accepted = build.analyzed != null;
            },
            .Link => build.library = try build.analyzed.?.link(context.allocator),
            .CollectSources => build.sources = try build.analyzed.?.collectSources(context.allocator),
            .OpenGeneration => self.generation = try emit.openGeneration(context.io, context.allocator, self.loaded.project.root_dir),
            .Emit => input.accepted = try emit.generateLibraryBundle(self),
            .ReportGeneration => try emit.reportGeneration(if (self.generation) |*cache| cache else null, context),
            .ResolveToolchain => self.paths = try toolchain.resolve(context.io, context.allocator, context.environment),
            .ResolveProject => {
                var publication = self.loaded;

                if (build.analyzed.?.legacy_single) publication.config.exports = &.{};

                build.native = try @import("../project.zig").includeStandard(context.allocator, publication, build.bundle.?.native_modules.import_names, self.paths.standard, &.{});
            },
            .OpenStaging => {
                context.io.random(&random);

                input.random = &random;
            },
            .StageFiles => {
                const staging = step.staging.?;

                try std.Io.Dir.cwd().createDirPath(context.io, staging);

                build.staging = staging;

                build.managed_paths = try @import("../library/publish.zig").write(.{
                    .io = context.io,
                    .allocator = context.allocator,
                    .backing = context.backing,
                    .directory = build.staging.?,
                    .library = &build.library.?,
                    .bundle = &build.bundle.?,
                    .loaded = &build.native,
                    .inputs = self.inputs().?,
                });
            },
            .Publish => input.accepted = try emit.publishLibrary(self),
            .Done => return switch (step.status.?) {
                .Success => .success,
                .Failed => .failed,
                .Retry => .retry,
                .Changed => error.LibraryInputsChanged,
                .MissingEntry => error.MissingLibraryEntry,
            },
        }
    }
}

const LibraryProof = struct {
    const rule = rules.library_public_proof;
    const Store = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

    context: *const Context,
    library: *const compiler.library.Result,
    sources: []const compiler.project.Source,
    store_0: *Store,
    reply: std.meta.Child(Store) = undefined,
    pub fn commit(self: *LibraryProof, pending: rule.zx_pending) !void {
        const work = (pending.store_0 orelse return).work.?;
        const context = self.context;
        const index: usize = @intCast(work.index);

        try context.stderr.writeAll(work.notice);

        self.reply = .{ .work = null, .accepted = !work.executable or try compiler.verification.check(
            context.io,
            std.heap.page_allocator,
            try self.library.module(index),
            self.sources,
            self.library.exports[index].path,
            .{ .solver = context.options.solver, .output = work.output },
            context.stderr,
        ) };

        self.store_0.* = &self.reply;
    }
};

fn executeLibraryProof(self: *State) !Status {
    const context = &self.context;
    const allocator = context.allocator;

    var analyzed = (try @import("../library/analyze.zig").run(allocator, .{
        .io = context.io,
        .backing = context.backing,
        .loaded = self.loaded,
        .writer = context.stderr,
        .inputs = self.inputs(),
    })) orelse return .failed;

    defer analyzed.deinit();

    var library = try analyzed.link(allocator);

    defer library.deinit();

    var source_files = try analyzed.collectSources(allocator);

    defer source_files.deinit(allocator);

    var arena = std.heap.ArenaAllocator.init(context.backing);

    defer arena.deinit();

    const memory = @import("zx").memory;
    const names = memory.borrowTextColumn("name", library.exports);
    const functions = memory.borrowOptionalU32Column("function", library.exports);
    var effect: LibraryProof.Store = &.{ .work = null, .accepted = true };

    var host: LibraryProof = .{
        .context = context,
        .library = &library,
        .sources = source_files.items,
        .store_0 = &effect,
    };

    const valid = try LibraryProof.rule.executeIn(arena.allocator(), &.{
        .exports = &.{ .names = @ptrCast(&names), .functions = @ptrCast(&functions), .count = library.exports.len },
        .output_base = context.options.output,
    }, &host);

    return if (valid) .success else .failed;
}

fn readDependencies(allocator: std.mem.Allocator, self: *State, source: []const u8, cache: bool, generate: bool) !*const Dependencies {
    const context = &self.context;

    self.semantic = compiler.project.SemanticCache.init(context.backing);
    self.libraries = .{ .allocator = context.allocator };

    if (cache) self.storage = try Disk.init(context.io, context.allocator, context.backing, self.loaded.project.root_dir);

    const result = try allocator.create(Dependencies);

    const detected = sources.readDetectingRx(context.io, context.allocator, source, self.loaded.project, self.watchingParses() orelse &self.semantic.?.parse_cache, self.inputs(), &self.libraries.?) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        const path = self.libraries.?.failure_path orelse context.options.input;
        result.* = .{ .has_rx = false, .has_compiled_libraries = false, .source_count = 0, .generation = null, .failure = try stageFailure(allocator, path, @errorName(err)) };

        return result;
    };

    self.sources = detected.sources;

    if (!detected.has_rx) {
        if (self.watchingParses()) |parsed| {
            std.mem.swap(compiler.project.ParseCache, parsed, &self.semantic.?.parse_cache);

            self.swapped = true;
        }

        self.loaded.project.compiled_libraries = self.libraries.?.libraries.items;
    }

    const generation: ?*const layouts.GenerationLocation = if (generate and !detected.has_rx) prepared: {
        const location = try allocator.create(layouts.GenerationLocation);
        const key = @import("cache_identity").digest();
        location.* = .{ .root = self.loaded.project.root_dir, .digest = try allocator.dupe(u8, &key) };

        break :prepared location;
    } else null;

    result.* = .{
        .has_rx = detected.has_rx,
        .has_compiled_libraries = !detected.has_rx and self.loaded.project.compiled_libraries.len != 0,
        .source_count = self.sources.len,
        .generation = generation,
        .failure = null,
    };

    return result;
}

const CacheResult = struct {
    error_name: ?[]const u8,
    stats: ?*const layouts.SemanticCacheStats,
};

fn walkCache(arena: *std.heap.ArenaAllocator, state: *State, host: *StoreHost, read_count: ?u64) !CacheResult {
    const allocator = arena.allocator();
    const show_stats = state.context.options.cache_stats;
    const dirty = if (read_count == null) try Disk.dirtyDiskSemanticEntries(allocator, state) else null;

    var input: WalkInput = .{
        .read_count = read_count,
        .source_dirty = if (dirty) |flags| flags.source else &.{},
        .native_dirty = if (dirty) |flags| flags.native else &.{},
        .read = null,
        .write = null,
        .keys = null,
        .error_name = null,
        .event = null,
    };

    var event: Event = undefined;

    while (true) {
        const step = try SemanticWalk.execute(arena, &input, host);

        input.read = step.read;
        input.write = step.write;
        input.keys = null;

        const effect = step.effect;

        const access: Disk.AccessResult = switch (effect.operation) {
            .Source => read: {
                const row = try Disk.loadDiskSemanticSource(allocator, state, effect.index.?);

                input.keys = row.native_keys;

                break :read .{ .access = row.access, .error_name = row.error_name };
            },
            .Native => try Disk.loadDiskSemanticNative(state, effect.key.?),
            .Save => try Disk.saveDiskSemanticEntry(state, effect.is_native.?, effect.index.?),
            .Done => return .{
                .error_name = input.error_name,
                .stats = if (show_stats and read_count == null) try Disk.semanticDiskCacheStats(allocator, state, step.counts.?) else null,
            },
        };

        input.error_name = access.error_name;
        event = .{ .access = access.access, .native = effect.operation == .Native or (effect.is_native orelse false) };
        input.event = if (show_stats and event.access != null) &event else null;
    }
}
