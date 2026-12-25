const std = @import("std");
const compiler = @import("compiler");
const native = @import("../build/native.zig");
const Compilation = @import("state.zig");
const State = Compilation.State;
const layouts = @import("cli_abi").layouts.@"zig:compilation_host";
const TextEmission = layouts.TextEmission;
const OutputIssue = layouts.OutputIssue;
const GenerationStats = layouts.GenerationStats;
const rules = @import("cli_source");
const compilation_exports = rules.compilation_exports;
const Cache = compiler.zig.GenerationCache;

pub fn analyzeCompilation(self: *State, cache: bool) !?[]const u8 {
    const allocator = self.context.allocator;
    const semantic = self.semanticCache();

    self.analyzed = if (cache)
        try compiler.analyzeProjectIncremental(allocator, self.sources, self.loaded.project, semantic)

    else
        try compiler.analyzeProjectWithCache(allocator, self.sources, self.loaded.project, &semantic.parse_cache);

    const result = &self.analyzed.?.value;

    return if (result.* == .diagnostic) result.diagnostic.message else null;
}

pub fn verifyCompilationProgram(self: *State) !bool {
    defer closeAnalysis(self);

    const options = self.options();

    return compiler.verification.check(self.context.io, std.heap.smp_allocator, self.analyzed.?.value.ir, self.sources, self.loaded.project.entry, .{ .solver = options.solver, .output = options.output }, self.context.stderr);
}

pub fn generateCompilationFpga(self: *State) !bool {
    defer closeAnalysis(self);

    return runFpga(self.context, &self.analyzed.?.value.ir, self.sources, self.loaded.project.entry);
}

fn closeAnalysis(self: *State) void {
    self.analyzed.?.deinit();

    self.analyzed = null;
}

fn configuration(self: *State, type_output: ?*std.Io.Writer) compiler.CompileOptions {
    const context = &self.context;
    const options = self.options();
    const semantic = self.semanticCache();

    return .{
        .io = context.io,
        .concurrent_analysis = context.concurrent_analysis,
        .sources = self.sources,
        .project = self.loaded.project,
        .parse_cache = if (options.cache) null else &semantic.parse_cache,
        .semantic_cache = if (options.cache) semantic else null,
        .generation_cache = self.generationCache(),
        .compact = options.zig_format == .compact,
        .solver = options.solver,
        .verification_allocator = std.heap.smp_allocator,
        .writer = context.stderr,
        .type_output = type_output,
    };
}

fn outputIssue(allocator: std.mem.Allocator, self: *const State, original: []const u8, issue: compiler.Diagnostic) !OutputIssue {
    defer issue.deinit();

    const source = if (issue.source_index) |index| self.sources[index] else compiler.project.Source{ .path = self.options().input, .source = original };

    return compilation_exports.compilation_issue_record(allocator, &.{ .path = source.path, .source = source.source, .original = source.original, .offset = issue.span.start, .code = @tagName(issue.code), .message = issue.message, .copy_message = true });
}

pub fn emitCompilationText(allocator: std.mem.Allocator, self: *State, original: []const u8) !TextEmission {
    var abi: std.Io.Writer.Allocating = .init(allocator);

    defer abi.deinit();

    const type_output = if (self.options().output != null) &abi.writer else null;
    const result = try compiler.compileProjectVerified(self.context.allocator, configuration(self, type_output));

    if (result == .diagnostic) {
        return .{ .source = null, .abi = "", .issue = try outputIssue(allocator, self, original, result.diagnostic) };
    }

    self.text = result.source;

    return .{ .source = result.source, .abi = try abi.toOwnedSlice(), .issue = null };
}

pub fn emitCompilationModules(allocator: std.mem.Allocator, self: *State, original: []const u8, cache_directory: ?[]const u8) !?OutputIssue {
    if (cache_directory) |directory| {
        _ = try self.acquireGenerationCache(directory, @import("cache_identity").digest());
    }

    const result = try compiler.compileProjectModulesVerified(self.context.allocator, configuration(self, null));

    if (result == .diagnostic) return try outputIssue(allocator, self, original, result.diagnostic);

    self.bundle = result.bundle;

    return null;
}

pub fn finishCompilationGeneration(allocator: std.mem.Allocator, self: *State, show_stats: bool) std.mem.Allocator.Error!?GenerationStats {
    const cache = self.generationCache();

    return generationStats(allocator, cache, self.options().cache, show_stats);
}

fn generationStats(allocator: std.mem.Allocator, cache: ?*Cache, enabled: bool, show_stats: bool) std.mem.Allocator.Error!?GenerationStats {
    if (cache) |active| active.flush();

    const SnapshotInput = @import("zx").facade.DerefOne(@typeInfo(@TypeOf(compilation_exports.generation_cache_snapshot)).@"fn".param_types[1].?);
    const Counts = std.meta.Child(@FieldType(SnapshotInput, "active"));

    return compilation_exports.generation_cache_snapshot(allocator, &.{
        .active = if (cache) |active| try @import("zx").columns.bridge(Counts, allocator, active.*) else null,
        .error_name = if (cache) |active| if (active.last_io_error) |err| @errorName(err) else null else null,
        .enabled = enabled,
        .show_stats = show_stats,
    }) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => unreachable,
    };
}

pub fn reportGeneration(cache: ?*Cache, context: *const Compilation.Context) !void {
    var arena = std.heap.ArenaAllocator.init(context.allocator);

    defer arena.deinit();

    const allocator = arena.allocator();
    const stats = try generationStats(allocator, cache, context.options.cache, context.options.cache_stats) orelse return;
    const notices = try compilation_exports.generation_cache_report(allocator, &stats);

    if (notices.io_notice) |message| try context.stderr.writeAll(message);
    if (notices.stats) |message| try context.stderr.writeAll(message);
}

pub fn resolveCompilationToolchain(self: *State) !?[]const u8 {
    const context = &self.context;

    self.paths = @import("toolchain_cache").resolve(context.io, context.allocator, context.environment) catch |err| {
        if (err == error.OutOfMemory or err == error.InternalOverflow or err == error.Canceled) return err;

        return @errorName(err);
    };

    return null;
}

pub fn buildCompilationModules(self: *State) !Compilation.Status {
    const bundle = &self.bundle.?;
    const project = try @import("../project.zig").includeStandard(self.context.allocator, self.loaded, bundle.native_modules.import_names, self.paths.standard, bundle.modules);

    return native.run(&self.context, bundle, &project, self.paths);
}

pub fn runFpga(context: Compilation.Context, program: *const compiler.ir.Program, sources: []const compiler.project.Source, entry: []const u8) !bool {
    var arena = std.heap.ArenaAllocator.init(context.allocator);

    defer arena.deinit();

    const rule = rules.compilation_io_ops;
    const allocator = arena.allocator();

    var input = try compilation_exports.initial_fpga(allocator, &.{
        .has_contracts = compiler.verification.hasContracts(program),
        .solver = context.options.solver,
        .output = context.options.output.?,
        .clocked = context.options.clocked,
        .ir_version = program.version,
    });

    var circuit: ?compiler.hardware.CircuitResult = null;

    defer if (circuit) |*result| result.deinit();

    while (true) {
        const step = (try rule.executeIn(allocator, .{
            .op = .RunFpga,
            .publish_library = null,
            .run_fpga = input,
        }, context.io)).run_fpga.?;

        input.stage = step.stage;

        switch (step.stage) {
            .Start => unreachable,
            .Verify => input.accepted = try compiler.verification.check(context.io, std.heap.smp_allocator, program.*, sources, entry, .{
                .solver = context.options.solver,
            }, context.stderr),
            .Lower => {
                circuit = try compiler.hardware.generateCircuit(context.allocator, program.*);
                const result = circuit.?.value;

                input.lowering_issue = if (result == .diagnostic) result.diagnostic.message else null;
            },
            .Artifacts => {
                const hardware = circuit.?.value.module;

                input.verilog = try compiler.verilog.emitCircuit(allocator, hardware, input.clocked);
                input.evidence_json = try std.json.Stringify.valueAlloc(allocator, .{ .sources = sources, .hardware = hardware }, .{ .whitespace = .indent_2 });
            },
            .Done => {
                if (step.notice) |notice| try context.stderr.writeAll(notice);

                return step.published orelse false;
            },
        }
    }
}

const publication = rules.library_publish_step;
const PublicationStore = std.meta.Child(@FieldType(publication.zx_pending, "store_0"));
const PublicationHost = @import("watch_inputs").Inputs.StoreHost(publication, null);

pub fn publishLibrary(self: *State, destination: []const u8, staging: []const u8, managed_paths: []const []const u8) !?bool {
    const context = &self.context;
    const inputs = self.inputs().?;
    const host = @import("publication_host");
    const io = context.io;
    const backing = context.backing;
    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    const allocator = arena.allocator();
    const observation = @import("watch_inputs").observation;
    var retained = false;
    var snapshot = try inputs.observed(backing);

    defer if (!retained) snapshot.deinit();

    const Request = publication.Input;
    const kept_value: @import("zx").facade.DerefOne(PublicationStore) = .{ .paths = &.{} };
    var kept: PublicationStore = if (comptime @typeInfo(PublicationStore) == .pointer) &kept_value else kept_value;
    var effects: PublicationHost = undefined;
    effects.store_0 = &kept;

    const paths = try @import("watch_inputs").Inputs.collectPaths(allocator, inputs);

    const request: @FieldType(Request, "publication") = .{
        .destination = destination,
        .snapshot = .{ .rows = snapshot.entries, .consistent = snapshot.consistent },
        .inputs = .{ .cwd = inputs.cwd, .logical_inputs = paths.logical, .physical_inputs = paths.physical },
        .versioned = inputs.retain_versions,
        .separator = std.fs.path.sep,
    };

    const result = try publication.executeIn(allocator, .{ .publication = request, .managed = managed_paths, .input_path = context.options.input }, &effects, io);

    if (result.observation_error) |err| return observation.read.failure(err);

    if (result.diagnostic) |message| {
        try context.stderr.writeAll(message);
        try context.stderr.flush();

        return null;
    }

    if (result.failure) |failure| return switch (failure) {
        inline else => |reason| @field(anyerror, @tagName(reason)),
    };

    const prepared = result.prepared orelse return false;
    const staged = try std.Io.Dir.cwd().openDir(io, staging, .{ .iterate = true });

    defer staged.close(io);

    const completed = (try rules.compilation_io_ops.executeIn(allocator, .{
        .op = .PublishLibrary,
        .publish_library = .{
            .destination = destination,
            .inputs = request.inputs,
            .directory = host.handleValue(staged),
            .retired = prepared.retired,
        },
        .run_fpga = null,
    }, io)).publish_library.?;

    if (completed.failure) |failure| return switch (failure) {
        inline else => |reason| @field(anyerror, @tagName(reason)),
    };

    if (completed.published and inputs.retain_versions) {
        inputs.retainPublished(&snapshot, prepared.updates);

        retained = true;
    }

    return completed.published;
}

pub fn generateLibraryBundle(self: *State, build: *Compilation.LibraryResources) !bool {
    const context = &self.context;

    const emitted = try compiler.emitLibraryVerified(context.allocator, .{
        .io = context.io,
        .sources = build.sources.items,
        .project = self.loaded.project,
        .generation_cache = if (context.options.cache) self.generationCache() else null,
        .compact = context.options.zig_format == .compact,
        .solver = context.options.solver,
        .verification_allocator = std.heap.smp_allocator,
        .writer = context.stderr,
    }, &build.library.?);

    switch (emitted) {
        .bundle => |bundle| build.bundle = bundle,
        .diagnostic => |issue| {
            defer issue.deinit();

            try context.stderr.print("{s}: {t}: {s}\n", .{ context.options.input, issue.code, issue.message });

            return false;
        },
    }

    return true;
}
