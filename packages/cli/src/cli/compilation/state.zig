const std = @import("std");
const compiler = @import("compiler");
const zx = @import("zx");
const Loaded = @import("../project.zig").Loaded;
const Inputs = @import("watch_inputs").Inputs;
const Libraries = @import("../library/inputs.zig");
const sources = @import("../sources.zig");
const std_bundle = @import("../std_bundle/root.zig");
const toolchain = @import("toolchain_cache");
const layouts = @import("cli_abi").layouts.@"zig:compilation_host";
const Dependencies = layouts.CompilationDependencies;
const rules = @import("cli_source");
const compilation_exports = rules.compilation_exports;
const Entry = rules.compile_command;
const ArgumentsResult = @typeInfo(@TypeOf(rules.cli_exports.arguments)).@"fn".return_type.?;
pub const Options = std.meta.Child(@FieldType(@typeInfo(ArgumentsResult).error_union.payload, "options"));
const SemanticWalk = rules.walk_semantic_cache;
pub const Status = std.meta.Child(@FieldType(Entry.Output, "completed"));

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
    pub fn writeOperationFailure(self: Context, path: []const u8, operation: ?[]const u8, err: anyerror) !void {
        const failure = try compilation_exports.compilation_operation_failure(self.allocator, &.{
            .path = path, .operation = operation, .reason = @errorName(err),
        });

        try self.stderr.writeAll(failure);
    }
    pub fn writeConfiguration(self: Context, report: anytype) !Status {
        if (report.diagnostic) |diagnostic| try self.stderr.writeAll(diagnostic);
        if (report.output) |output| try self.stdout.writeAll(output);

        return if (report.valid) .success else .failed;
    }
};

pub const State = struct {
    context: Context,
    library_inputs: ?Inputs = null,
    loaded: Loaded = undefined,
    semantic: ?compiler.project.SemanticCache = null,
    borrowed_semantic: ?*compiler.project.SemanticCache = null,
    libraries: ?Libraries = null,
    swapped: bool = false,
    sources: []const compiler.project.Source = &.{},
    analyzed: ?compiler.AnalysisResult = null,
    generation: ?compiler.zig.GenerationCache = null,
    borrowed_generation: ?*compiler.zig.GenerationCache = null,
    text: ?[]u8 = null,
    bundle: ?compiler.zig.ModuleBundle = null,
    paths: toolchain.Paths = undefined,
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

    pub fn semanticCache(self: *State) *compiler.project.SemanticCache {
        return self.borrowed_semantic orelse &self.semantic.?;
    }

    pub fn generationCache(self: *State) ?*compiler.zig.GenerationCache {
        if (self.borrowed_generation) |borrowed| return borrowed;
        if (self.generation) |*owned| return owned;

        return null;
    }

    pub fn acquireGenerationCache(self: *State, directory: []const u8, digest: [32]u8) !*compiler.zig.GenerationCache {
        if (self.context.watch) |attempt| {
            if (attempt.generation_cache) |slot| {
                if (slot.*) |*existing| {
                    const same_dir = if (existing.storage) |st| std.mem.eql(u8, st.directory, directory) else false;

                    if (same_dir) {
                        existing.keeps_memo = true;
                        self.borrowed_generation = existing;

                        return existing;
                    }

                    existing.deinit();

                    slot.* = null;
                }

                var created = try compiler.zig.GenerationCache.initPersistent(self.context.backing, self.context.io, directory, digest);

                created.keeps_memo = true;
                slot.* = created;
                self.borrowed_generation = &slot.*.?;

                return &slot.*.?;
            }
        }

        self.generation = try compiler.zig.GenerationCache.initPersistent(self.context.allocator, self.context.io, directory, digest);

        return &self.generation.?;
    }
    fn deinit(self: *State) void {
        const allocator = self.context.allocator;

        if (self.text) |text| allocator.free(text);
        if (self.borrowed_generation) |cache| cache.flush();
        if (self.generation) |*cache| cache.deinit();
        if (self.bundle) |*bundle| bundle.deinit();
        if (self.analyzed) |*analyzed| analyzed.deinit();
        if (self.swapped) std.mem.swap(compiler.project.ParseCache, self.watchingParses().?, &self.semantic.?.parse_cache);
        if (self.libraries) |*libraries| libraries.deinit();
        if (self.semantic) |*semantic| semantic.deinit();
        if (self.library_inputs) |*observed| observed.deinit();
    }
};

const profile = @import("../profile_cmd.zig");

pub const Timing = struct {
    pub const Phase = enum { load, analyze, emit, zig_build };
    start: i96,
    stats: ?layouts.SemanticCacheStats = null,
    rx: bool = false,
    ns: [4]i96 = @splat(0),
    pub fn add(self: *Timing, phase: Phase, start: i96, end: i96) void {
        self.ns[@intFromEnum(phase)] += end - start;
    }
    pub fn report(self: Timing, context: Context, analysis: []const u8, hits: u64, misses: u64) !void {
        const total = profile.elapsedMs(self.start, profile.nowNs(context.io));
        var phases: [4]profile.Phase = undefined;

        for (&phases, self.ns, [_][]const u8{ "load", analysis, "emit", "zig_build" }) |*phase, ns, name| {
            phase.* = .{ .name = name, .ms = profile.elapsedMs(0, ns) };
        }

        try profile.emitSelfProfile(context.allocator, context.stderr, "build", context.options.input, context.options.self_profile_json, total, hits, misses, &phases);
    }
};

pub fn run(context: Context) !Status {
    if (!context.options.self_profile and !context.options.self_profile_json) return runStages(context, null);

    var timing = Timing{ .start = profile.nowNs(context.io) };
    const status = try runStages(context, &timing);
    const hits = if (timing.stats) |stats| stats.reused + stats.native_reused else 0;
    const misses = if (timing.stats) |stats| stats.analyzed + stats.native_analyzed else 0;

    if (!timing.rx) try timing.report(context, "analyze", hits, misses);

    return status;
}

fn runStages(context: Context, timing: ?*Timing) !Status {
    var state: State = .{ .context = context };
    const emit = @import("emit.zig");
    const cache_digest = @import("cache_identity").digest();
    var arena = std.heap.ArenaAllocator.init(context.allocator);

    defer arena.deinit();
    defer state.deinit();

    const allocator = arena.allocator();

    var request = try compilation_exports.initial_compile_command(allocator, &.{
        .options = context.options,
        .cache_digest = &cache_digest,
        .watching = context.watch != null,
        .formatting_notice = @import("lint").source.formatting_required,
        .zig_version = @import("bundle").zig_version,
    });

    const settings = request.settings;
    var cache_state: rules.@"walk_semantic_cache.State" = .{ .arena = &arena };

    defer cache_state.deinit();

    try cache_state.initialize();

    const result = while (true) {
        const start = if (timing != null) profile.nowNs(context.io) else 0;

        const step = Entry.executeIn(allocator, request, context.io) catch |err| {
            if (request.stage != .Configuration) return err;

            return reportOperationFailure(context, "configuration", err, false);
        };

        if (step.notice) |notice| try context.stderr.writeAll(notice);
        if (step.statistics) |statistics| try context.stderr.writeAll(statistics);

        request.stage = step.status;

        defer if (timing) |timer| timer.add(switch (step.status) {
            .BuildModules => .zig_build,
            .Analyze, .Verify => .analyze,
            .EmitText, .EmitModules, .GenerationReport, .PublishText => .emit,
            else => .load,
        }, start, profile.nowNs(context.io));

        switch (step.status) {
            .ResolveEntry => request.input = try resolveEntry(&state, step.track_library orelse false),
            .LoadProject => if (loadProject(&state)) |loaded| {
                state.loaded = loaded;
                request.project_diagnostic = loaded.diagnostic;
            } else |err| {
                if (err == error.OutOfMemory or err == error.InternalOverflow or err == error.Canceled) return err;

                request.project_error = @errorName(err);
            },
            .ReadDependencies => {
                request.source = step.source;

                request.dependencies = readDependencies(allocator, &state, step.source.?, settings.cache) catch |err| dependency: {
                    if (err == error.OutOfMemory or err == error.InternalOverflow) return err;

                    request.dependency_path = state.libraries.?.failure_path;
                    request.dependency_error = @errorName(err);

                    break :dependency null;
                };
            },
            .LoadCache => request.cache_error = (try walkCache(&arena, &state, &cache_state, &cache_digest, step.source_count.?)).error_name,
            .Analyze => request.analysis_diagnostic = try emit.analyzeCompilation(&state, settings.cache),
            .Verify => request.accepted = try emit.verifyCompilationProgram(&state),
            .Fpga => request.accepted = try emit.generateCompilationFpga(&state),
            .FormatSource => {
                request.source = step.source;
                request.formatted = try @import("../lint/source.zig").formatSource(allocator, step.source.?, request.input);
            },
            .EmitText => request.text = try emit.emitCompilationText(allocator, &state, request.source.?),
            .EmitModules => request.module_issue = try emit.emitCompilationModules(allocator, &state, request.source.?, step.generation_path),
            .SaveCache => {
                const cache = try walkCache(&arena, &state, &cache_state, &cache_digest, null);

                request.cache_error = cache.error_name;
                request.cache_stats = cache.stats;

                if (timing) |timer| timer.stats = cache.stats;
            },
            .GenerationReport => request.generation_stats = try emit.finishCompilationGeneration(allocator, &state, settings.cache_stats),
            .ResolveToolchain => request.toolchain_error = try emit.resolveCompilationToolchain(&state),
            .BuildModules => return emit.buildCompilationModules(&state),
            .Configuration, .PublishText => continue,
            else => break step,
        }
    };

    if (result.diagnostic) |message| {
        try context.stderr.writeAll(message);
        if (!(result.defer_diagnostic_flush orelse false)) try context.stderr.flush();
    }

    if (result.flush_diagnostics orelse false) try context.stderr.flush();
    if (result.stdout) |source| try context.stdout.writeAll(source);

    if (result.configuration_output) |data| context.stdout.writeAll(data) catch |err| {
        return reportOperationFailure(context, "configuration", err, false);
    };

    if (timing) |timer| timer.rx = result.status == .RunRx;
    if (result.completed) |status| return status;

    return switch (result.status) {
        .LintWorkspace => @import("../lint/semantic.zig").runWorkspace(context),
        .LintSemantic => @import("../lint/semantic.zig").run(context),
        .LintSource => @import("../lint/source.zig").run(context),
        .RunRx => @import("../rx/compile.zig").run(state.context),
        .LibraryProof => executeLibraryProof(&state) catch |err| reportOperationFailure(state.context, "public module verification", err, true),
        .LibraryBuild => executeLibraryBuild(&state, result.library_manifest orelse false) catch |err| reportOperationFailure(state.context, "library build", err, true),
        else => unreachable,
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

fn loadProject(self: *State) !Loaded {
    const context = &self.context;
    const options = &context.options;
    var loaded = try @import("../project.zig").loadWithInputs(context.io, context.allocator, options.input, options.project, self.inputs());

    if (loaded.diagnostic == null) _ = try std_bundle.apply(context.io, context.allocator, &loaded.project, options.std_bundle, context.environment);

    return loaded;
}

fn reportOperationFailure(context: Context, operation: []const u8, err: anyerror, flush: bool) !Status {
    if (err == error.OutOfMemory or err == error.InternalOverflow or err == error.Canceled) return err;

    try context.writeOperationFailure(context.options.input, operation, err);
    if (flush) try context.stderr.flush();

    return .failed;
}

pub const LibraryResources = struct {
    analyzed: ?@import("../library/analyze.zig").Result = null,
    library: ?compiler.library.Result = null,
    sources: std.ArrayList(compiler.project.Source) = .empty,
    bundle: ?compiler.zig.LibraryBundle = null,
    native: Loaded = undefined,
    fn deinit(self: *LibraryResources, allocator: std.mem.Allocator) void {
        if (self.bundle) |*bundle| bundle.deinit();

        self.sources.deinit(allocator);

        if (self.library) |*library| library.deinit();
        if (self.analyzed) |*result| result.deinit();
    }
};

fn executeLibraryBuild(self: *State, manifest: bool) !Status {
    const context = &self.context;
    const rule = rules.library_build;
    var build: LibraryResources = .{};

    defer build.deinit(context.allocator);

    var arena = std.heap.ArenaAllocator.init(context.backing);

    defer arena.deinit();

    var stores: rules.@"library_build.State" = .{ .arena = &arena };

    defer stores.deinit();

    try stores.initialize();

    defer if (stores.store_0.*.path.len != 0) {
        std.Io.Dir.cwd().deleteTree(context.io, stores.store_0.*.path) catch {};
    };

    const cache_digest = @import("cache_identity").digest();

    var input = try compilation_exports.initial_library_build(arena.allocator(), &.{
        .has_exports = self.loaded.config.exports.len != 0,
        .fallback_entry = if (manifest) self.loaded.config.entry else self.loaded.project.entry,
        .watching = context.watch != null,
        .project_root = self.loaded.project.root_dir,
        .cache_digest = &cache_digest,
        .cwd = self.inputs().?.cwd,
        .output = context.options.output.?,
    });

    const emit = @import("emit.zig");
    var random: [16]u8 = undefined;

    while (true) {
        const step = try rule.executeIn(arena.allocator(), input, &stores, context.io);

        if (step.notice) |notice| try context.stderr.writeAll(notice);
        if (step.statistics) |statistics| try context.stderr.writeAll(statistics);

        input.stage = step.stage;

        switch (step.stage) {
            .Start => unreachable,
            .Analyze => {
                var configured = self.loaded;

                configured.config.exports = step.exports orelse configured.config.exports;

                build.analyzed = try @import("../library/analyze.zig").run(context.allocator, .{
                    .io = context.io,
                    .backing = context.backing,
                    .loaded = configured,
                    .writer = context.stderr,
                    .inputs = self.inputs().?,
                    .parse_cache = if (context.watch) |attempt| attempt.parse_cache else null,
                    .preserve_zig_entry = true,
                });

                input.accepted = build.analyzed != null;
            },
            .Link => {
                build.library = try build.analyzed.?.link(context.allocator);
                build.sources = try build.analyzed.?.collectSources(context.allocator);
            },
            .Emit => {
                _ = try self.acquireGenerationCache(step.generation_path.?, cache_digest);
                input.accepted = try emit.generateLibraryBundle(self, &build);
            },
            .ReadGeneration => input.generation_stats = try emit.finishCompilationGeneration(arena.allocator(), self, context.options.cache_stats),
            .ResolveProject => {
                self.paths = try toolchain.resolve(context.io, context.allocator, context.environment);

                var publication = self.loaded;

                if (build.analyzed.?.legacy_single) publication.config.exports = &.{};

                build.native = try @import("../project.zig").includeStandard(context.allocator, publication, build.bundle.?.native_modules.import_names, self.paths.standard, &.{});

                context.io.random(&random);

                input.random = &random;
            },
            .StageFiles => input.managed_paths = try @import("../library/publish.zig").write(.{
                .io = context.io,
                .allocator = context.allocator,
                .backing = context.backing,
                .directory = step.staging.?,
                .library = &build.library.?,
                .bundle = &build.bundle.?,
                .loaded = &build.native,
                .inputs = self.inputs().?,
            }),
            .Publish => {
                const plan = step.publication.?;

                input.accepted = try emit.publishLibrary(self, plan.destination, plan.staging, plan.managed_paths) orelse return .failed;
            },
            .Done => return step.completed orelse switch (step.failure.?) {
                inline else => |failure| @field(anyerror, @tagName(failure)),
            },
        }
    }
}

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

    const rule = rules.library_public_proof;
    const memory = @import("zx").memory;
    const names = memory.borrowTextColumn("name", library.exports);
    const functions = memory.borrowOptionalU32Column("function", library.exports);
    const Exports = @FieldType(rule.Input, "exports");

    var input: rule.Input = .{
        .exports = .{
            .names = @import("zx").columns.columns(@FieldType(Exports, "names"), names),
            .functions = @import("zx").columns.columns(@FieldType(Exports, "functions"), functions),
            .count = library.exports.len,
        },
        .output_base = context.options.output,
        .index = 0,
        .valid = true,
        .accepted = true,
    };

    while (true) {
        const step = try rule.executeIn(arena.allocator(), input);

        if (step.done) return if (step.valid) .success else .failed;

        const work = step.work.?;
        const index: usize = @intCast(work.index);

        try context.stderr.writeAll(work.notice);

        input.index = step.index;
        input.valid = step.valid;

        input.accepted = !work.executable or try compiler.verification.check(
            context.io,
            std.heap.smp_allocator,
            try library.module(index),
            source_files.items,
            library.exports[index].path,
            .{ .solver = context.options.solver, .output = work.output },
            context.stderr,
        );
    }
}

fn readDependencies(_: std.mem.Allocator, self: *State, source: []const u8, _: bool) !Dependencies {
    const context = &self.context;

    if (context.watch) |attempt| {
        if (attempt.semantic_cache) |watch_semantic| {
            self.borrowed_semantic = watch_semantic;
        }
    }

    if (self.borrowed_semantic == null) {
        self.semantic = compiler.project.SemanticCache.init(context.backing);
    }

    self.libraries = .{ .allocator = context.allocator };

    const active_parse_cache = if (self.borrowed_semantic) |sc| &sc.parse_cache else (self.watchingParses() orelse &self.semantic.?.parse_cache);
    const detected = try sources.readDetectingRx(context.io, context.allocator, source, self.loaded.project, active_parse_cache, self.inputs(), &self.libraries.?);

    self.sources = detected.sources;

    if (!detected.has_rx) {
        if (self.borrowed_semantic == null) {
            if (self.watchingParses()) |parsed| {
                std.mem.swap(compiler.project.ParseCache, parsed, &self.semantic.?.parse_cache);

                self.swapped = true;
            }
        }

        try std_bundle.ensureLoaded(context.io, &self.libraries.?, self.loaded.project, self.sources, &.{});

        self.loaded.project.compiled_libraries = self.libraries.?.libraries.items;
    }

    return .{
        .has_rx = detected.has_rx,
        .has_compiled_libraries = !detected.has_rx and std_bundle.hasUserCompiled(self.loaded.project.compiled_libraries),
        .source_count = self.sources.len,
        .project_root = self.loaded.project.root_dir,
    };
}

fn borrowDirtyFlags(entries: []const *compiler.project.SemanticCache.entry_store.Entry, saving: bool) zx.memory.IndirectTextColumn {
    var flags = zx.memory.borrowReferenceRows(if (saving) entries else @as(@TypeOf(entries), &.{}));
    flags.offset = @offsetOf(compiler.project.SemanticCache.entry_store.Entry, "dirty");
    flags.size = @sizeOf(bool);

    return flags;
}

fn cacheIoError(err: anyerror) (std.mem.Allocator.Error || error{InternalOverflow})![]const u8 {
    if (err == error.OutOfMemory) return error.OutOfMemory;
    if (err == error.InternalOverflow) return error.InternalOverflow;

    return @errorName(err);
}

fn loadSemanticSource(allocator: std.mem.Allocator, state: *State, identity: [32]u8, index: u64, key: []const u8, bytes: ?[]const u8) !layouts.SemanticCacheRead {
    const SemanticCache = compiler.project.SemanticCache;
    const cache = state.semanticCache();
    var result: layouts.SemanticCacheRead = .{ .native_keys = &.{}, .write_bytes = null, .access = null, .error_name = null };

    if (bytes) |raw| result.access = if (SemanticCache.entry_store.load(cache.allocator, &cache.entries, raw, identity, key)) .Loaded else |err| if (err == error.OutOfMemory or err == error.InternalOverflow) return err else .Discarded;

    const parsed = cache.parse_cache.getModule(state.sources[@intCast(index)].source, key) catch |err| {
        result.error_name = try cacheIoError(err);

        return result;
    };

    if (parsed.diagnostic() != null) return result;

    var keys: std.ArrayList([]const u8) = .empty;

    const Collector = struct {
        allocator: std.mem.Allocator,
        keys: *std.ArrayList([]const u8),
        pub fn loadNative(self: @This(), k: []const u8) !void { try self.keys.append(self.allocator, try self.allocator.dupe(u8, k)); }
    };

    const imports: Collector = .{ .allocator = allocator, .keys = &keys };

    const collected = switch (parsed.*) {
        .native => |value| SemanticCache.prefetch(zx.syntax.header.Native{ .program = value.value.parsed.ast }, key, &state.loaded.project, imports),
        .indexed => |*value| if (compiler.project.ParseCache.indexed_enabled) SemanticCache.prefetch(value.header(), key, &state.loaded.project, imports) else unreachable,
    };

    collected catch |err| { result.error_name = try cacheIoError(err); return result; };
    result.native_keys = keys.items;

    return result;
}

fn walkCache(arena: *std.heap.ArenaAllocator, state: *State, host: *rules.@"walk_semantic_cache.State", identity: *const [32]u8, read_count: ?u64) !SemanticWalk.Output {
    const SemanticCache = compiler.project.SemanticCache;
    const allocator = arena.allocator();
    const cache = state.semanticCache();
    const Initial = zx.facade.DerefOne(@typeInfo(@TypeOf(compilation_exports.initial_semantic_cache_walk)).@"fn".param_types[1].?);
    const Column = @FieldType(Initial, "source_dirty");
    const saving = read_count == null;
    const source_dirty = borrowDirtyFlags(cache.entries.values.items, saving);
    const native_dirty = borrowDirtyFlags(cache.native.items.values.items, saving);
    const paths = zx.memory.borrowTextColumn("path", state.sources);
    var buffer: std.Io.Writer.Allocating = .init(state.context.backing);

    defer buffer.deinit();

    var input = try compilation_exports.initial_semantic_cache_walk(allocator, &.{
        .root = state.loaded.project.root_dir, .identity = identity, .maximum_file_size = SemanticCache.maximum_file_size,
        .source_paths = zx.columns.columns(@FieldType(Initial, "source_paths"), paths),
        .source_keys = cache.entries.keys.items, .native_keys = cache.native.items.keys.items,
        .read_count = read_count, .source_dirty = zx.columns.pointer(Column, &source_dirty), .native_dirty = zx.columns.pointer(Column, &native_dirty),
        .show_stats = state.context.options.cache_stats,
        .analysis = .{ .analyzed = cache.analyzed, .reused = cache.reused, .uncacheable = cache.uncacheable, .native_analyzed = cache.native.analyzed, .native_reused = cache.native.reused },
    });

    var saved_entry: ?*SemanticCache.entry_store.Entry = null;

    while (true) {
        const step = try SemanticWalk.execute(arena, input, host, state.context.io);

        if (saved_entry) |entry| { if (step.error_name == null) entry.dirty = false; saved_entry = null; }

        const effect = step.effect;

        input = step.next;

        input.response = switch (effect.operation) {
            .Source => try loadSemanticSource(allocator, state, identity.*, effect.index.?, effect.key.?, effect.bytes),
            .Native => .{ .native_keys = null, .write_bytes = null, .error_name = null, .access = if (SemanticCache.entry_store.load(cache.allocator, &cache.native.items, effect.bytes.?, identity.*, effect.key.?)) .Loaded else |err| if (err == error.OutOfMemory or err == error.InternalOverflow) return err else .Discarded },
            .Save => encode: {
                const entry = (if (effect.is_native.?) &cache.native.items else &cache.entries).values.items[@intCast(effect.index.?)];

                SemanticCache.codec.encodeInto(&buffer, entry.result.value, entry.context_digest, identity.*) catch |err| break :encode .{ .native_keys = null, .write_bytes = null, .access = null, .error_name = try cacheIoError(err) };

                const raw = buffer.writer.buffered();

                if (raw.len >= SemanticCache.maximum_file_size) break :encode .{ .native_keys = null, .write_bytes = null, .access = null, .error_name = null };

                saved_entry = entry;

                break :encode .{ .native_keys = null, .write_bytes = raw, .access = null, .error_name = null };
            },
            .Done => return step,
        };
    }
}
