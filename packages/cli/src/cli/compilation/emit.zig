const std = @import("std");
const compiler = @import("compiler");
const zx = @import("zx");
const native = @import("../build/native.zig");
const State = @import("state.zig").State;
const layouts = @import("cli_abi").layouts.@"zig:compilation_host";
const Text = layouts.CompilationText;
const TextEmission = layouts.TextEmission;
const ModuleEmission = layouts.ModuleEmission;
const OutputIssue = layouts.OutputIssue;
const GenerationStats = layouts.GenerationStats;
const rules = @import("cli_source");
const Cache = compiler.zig.GenerationCache;

pub fn analyzeCompilation(self: *State, cache: bool) !?[]const u8 {
    const allocator = self.context.allocator;

    self.analyzed = if (cache)
        try compiler.analyzeProjectIncremental(allocator, self.sources, self.loaded.project, &self.semantic.?)

    else
        try compiler.analyzeProjectWithCache(allocator, self.sources, self.loaded.project, &self.semantic.?.parse_cache);

    const result = &self.analyzed.?.value;

    return if (result.* == .diagnostic) result.diagnostic.message else null;
}

pub fn verifyCompilationProgram(self: *State) !bool {
    defer closeAnalysis(self);

    const options = self.options();

    return compiler.verification.check(self.context.io, std.heap.page_allocator, self.analyzed.?.value.ir, self.sources, self.loaded.project.entry, .{ .solver = options.solver, .output = options.output }, self.context.stderr);
}

pub fn generateCompilationFpga(self: *State) !bool {
    defer closeAnalysis(self);

    return runFpga(self.context, &self.analyzed.?.value.ir, self.sources, self.loaded.project.entry);
}

fn closeAnalysis(self: *State) void {
    self.analyzed.?.deinit();

    self.analyzed = null;
}

pub fn openGeneration(io: std.Io, allocator: std.mem.Allocator, root: []const u8) !Cache {
    const digest = @import("cache_identity").digest();
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const directory = try rules.generation_cache_location.executeIn(arena.allocator(), &.{
        .root = root,
        .digest = &digest,
    });

    return Cache.initPersistent(allocator, io, directory, digest);
}

fn configuration(self: *State, type_output: ?*std.Io.Writer) compiler.CompileOptions {
    const context = &self.context;
    const options = self.options();

    return .{
        .io = context.io,
        .concurrent_analysis = context.concurrent_analysis,
        .sources = self.sources,
        .project = self.loaded.project,
        .parse_cache = if (options.cache) null else &self.semantic.?.parse_cache,
        .semantic_cache = if (options.cache) &self.semantic.? else null,
        .generation_cache = if (self.generation) |*cache| cache else null,
        .solver = options.solver,
        .verification_allocator = std.heap.page_allocator,
        .writer = context.stderr,
        .type_output = type_output,
    };
}

fn outputIssue(allocator: std.mem.Allocator, self: *const State, original: []const u8, issue: compiler.Diagnostic) std.mem.Allocator.Error!*const OutputIssue {
    defer issue.deinit();

    const source = if (issue.source_index) |index| self.sources[index].original orelse self.sources[index].source else original;
    const path = if (issue.source_index) |index| self.sources[index].path else self.options().input;
    const location = zx.source.locate(source, issue.span.start);
    const result = try allocator.create(OutputIssue);

    result.* = .{
        .path = path,
        .line = location.line,
        .column = location.column,
        .code = @tagName(issue.code),
        .message = try allocator.dupe(u8, issue.message),
    };

    return result;
}

pub fn emitCompilationText(allocator: std.mem.Allocator, self: *State, original: []const u8) !*const TextEmission {
    var abi: std.Io.Writer.Allocating = .init(allocator);

    defer abi.deinit();

    const type_output = if (self.options().output != null) &abi.writer else null;
    const emitted = try allocator.create(TextEmission);
    const result = try compiler.compileProjectVerified(self.context.allocator, configuration(self, type_output));

    if (result == .diagnostic) {
        emitted.* = .{
            .text = &.{ .source = "", .abi = "", .input_path = "", .original = &.{} },
            .issue = try outputIssue(allocator, self, original, result.diagnostic),
        };

        return emitted;
    }

    self.text = result.source;

    const view = try allocator.create(Text);

    view.* = .{
        .source = result.source,
        .abi = try abi.toOwnedSlice(),
        .input_path = self.options().input,
        .original = original,
    };

    emitted.* = .{ .text = view, .issue = null };

    return emitted;
}

pub fn emitCompilationModules(allocator: std.mem.Allocator, self: *State, original: []const u8, cache_directory: ?[]const u8) !*const ModuleEmission {
    if (cache_directory) |directory| {
        self.generation = try Cache.initPersistent(self.context.allocator, self.context.io, directory, @import("cache_identity").digest());
    }

    var abi: std.Io.Writer.Allocating = .init(allocator);

    defer abi.deinit();

    const emitted = try allocator.create(ModuleEmission);
    const type_output = if (self.options().output != null) &abi.writer else null;
    const result = try compiler.compileProjectModulesVerified(self.context.allocator, configuration(self, type_output));

    if (result == .diagnostic) {
        emitted.* = .{ .issue = try outputIssue(allocator, self, original, result.diagnostic) };

        return emitted;
    }

    self.bundle = result.bundle;
    emitted.* = .{ .issue = null };

    return emitted;
}

pub fn finishCompilationGeneration(allocator: std.mem.Allocator, self: *State, show_stats: bool) std.mem.Allocator.Error!?*const GenerationStats {
    const cache = if (self.generation) |*active| active else null;
    const stats = generationStats(cache, self.options().cache, show_stats) orelse return null;
    const view = try allocator.create(GenerationStats);
    view.* = stats;

    return view;
}

fn generationStats(cache: ?*Cache, enabled: bool, show_stats: bool) ?GenerationStats {
    if (cache) |active| active.flush();

    const last_error = if (cache) |active| active.last_io_error else null;

    if (!show_stats and last_error == null) return null;

    return .{
        .enabled = cache != null and enabled,
        .show_stats = show_stats,
        .error_name = if (last_error) |err| @errorName(err) else null,
        .generated = if (cache) |active| active.generated else 0,
        .reused = if (cache) |active| active.reused else 0,
        .loaded = if (cache) |active| active.loaded else 0,
        .written = if (cache) |active| active.written else 0,
        .discarded = if (cache) |active| active.discarded else 0,
        .io_errors = if (cache) |active| active.io_errors else 0,
    };
}

pub fn reportGeneration(cache: ?*Cache, context: *const @import("state.zig").Context) !void {
    const stats = generationStats(cache, context.options.cache, context.options.cache_stats) orelse return;
    var arena = std.heap.ArenaAllocator.init(context.allocator);

    defer arena.deinit();

    const notices = try rules.generation_cache_report.executeIn(arena.allocator(), &.{
        .enabled = stats.enabled,
        .show_stats = stats.show_stats,
        .error_name = stats.error_name,
        .generated = stats.generated,
        .reused = stats.reused,
        .loaded = stats.loaded,
        .written = stats.written,
        .discarded = stats.discarded,
        .io_errors = stats.io_errors,
    });

    if (notices.io_notice) |message| try context.stderr.writeAll(message);
    if (notices.stats) |message| try context.stderr.writeAll(message);
}

pub fn resolveCompilationToolchain(self: *State) !?[]const u8 {
    const context = &self.context;

    self.paths = @import("toolchain_cache").resolve(context.io, context.allocator, context.environment) catch |err| {
        if (err == error.OutOfMemory or err == error.Canceled) return err;

        return @errorName(err);
    };

    return null;
}

pub fn buildCompilationModules(self: *State) !@import("state.zig").Status {
    const bundle = &self.bundle.?;
    const project = try @import("../standard.zig").resolve(self.context.allocator, self.loaded, bundle.native_modules.import_names, self.paths.standard, bundle.modules);

    return native.run(&self.context, bundle, &project, self.paths);
}

pub fn runFpga(context: @import("state.zig").Context, program: *const compiler.ir.Program, sources: []const compiler.project.Source, entry: []const u8) !bool {
    var arena = std.heap.ArenaAllocator.init(context.allocator);

    defer arena.deinit();

    const rule = rules.run_fpga_program;
    const allocator = arena.allocator();
    const function_contracts = try allocator.alloc(bool, program.functions.count());

    for (function_contracts, 0..) |*required, index| {
        required.* = program.functions.at(index).contracts.count() != 0;
    }

    var input: std.meta.Child(rule.Input) = .{
        .stage = .Start,
        .accepted = false,
        .local_required = program.contracts.count() != 0 or context.options.solver != null,
        .function_contracts = function_contracts,
        .output = context.options.output.?,
        .clocked = context.options.clocked,
        .ir_version = program.version,
        .verilog = null,
        .publication = null,
        .manifest_json = null,
    };

    var circuit: ?compiler.hardware.CircuitResult = null;

    defer if (circuit) |*result| result.deinit();

    while (true) {
        const step = try rule.executeIn(allocator, &input, context.io);

        input.stage = step.stage;

        switch (step.stage) {
            .Start => unreachable,
            .Verify => input.accepted = try compiler.verification.check(context.io, std.heap.page_allocator, program.*, sources, entry, .{
                .solver = context.options.solver,
            }, context.stderr),
            .Lower => {
                circuit = try compiler.hardware.generateCircuit(context.allocator, program.*);
                const result = &circuit.?.value;

                input.accepted = result.* != .diagnostic;

                if (result.* == .diagnostic) try context.stderr.print("fpga: {s}\n", .{result.diagnostic.message});
            },
            .Render => input.verilog = try compiler.verilog.emitCircuit(allocator, circuit.?.value.module, input.clocked),
            .Encode => {
                input.publication = step.publication;

                const metadata = input.publication.?.manifest;

                input.manifest_json = try std.json.Stringify.valueAlloc(allocator, .{
                    .format_version = metadata.format_version,
                    .source_ir_version = metadata.source_ir_version,
                    .top = metadata.top,
                    .clocked = metadata.clocked,
                    .latency_cycles = metadata.latency_cycles,
                    .initiation_interval = metadata.initiation_interval,
                    .handshake = metadata.handshake,
                    .reset = metadata.reset,
                    .fault = metadata.fault,
                    .sources = sources,
                    .hardware = circuit.?.value.module,
                }, .{ .whitespace = .indent_2 });
            },
            .Done => {
                try context.stderr.writeAll(step.notice orelse return false);

                return true;
            },
        }
    }
}

pub fn publishLibrary(self: *State) !bool {
    const context = &self.context;
    const build = &self.library_build.?;
    const inputs = self.inputs().?;
    const host = @import("publication_host");
    const io = context.io;
    const backing = context.backing;
    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    const allocator = arena.allocator();
    const destination = try std.fs.path.resolve(allocator, &.{ inputs.cwd, context.options.output.? });
    var failure: host.Failure = .{};
    var directory: host.directory = .{ .io = io, .allocator = allocator, .failure = &failure, .source = build.staging.? };

    defer directory.deinit();

    const cursor = &directory;
    const observation = @import("watch_inputs").observation;
    var retained = false;
    var snapshot = try inputs.observed(backing);

    defer if (!retained) snapshot.deinit();

    const publish_entry = rules.library_publish_step;
    const Request = std.meta.Child(publish_entry.Input);
    const paths = try @import("watch_inputs").Inputs.collectPaths(allocator, inputs);

    var request: Request = .{
        .retired = null,
        .destination = destination,
        .directory = @ptrCast(&cursor),
        .snapshot = &.{ .rows = snapshot.entries, .consistent = snapshot.consistent },
        .inputs = &.{ .cwd = inputs.cwd, .logical_inputs = paths.logical, .physical_inputs = paths.physical },
        .versioned = inputs.retain_versions,
        .separator = std.fs.path.sep,
    };

    var result = publish_entry.executeIn(allocator, &request, io) catch |err| return failure.unwrap(err);

    if (result.scan) |scan| {
        if (scan.failure) |err| return observation.read.failure(err);

        snapshot.applyUpdates(scan.updates);
    }

    if (result.retire) {
        request.retired = try host.retirement.retired(io, allocator, backing, destination, build.managed_paths, inputs);
        result = publish_entry.executeIn(allocator, &request, io) catch |err| return failure.unwrap(err);
    }

    if (result.retain) {
        std.debug.assert(inputs.published == null);

        inputs.published = snapshot;
        retained = true;
    }

    return switch (result.status) {
        .Changed => false,
        .Overlap => error.OutputOverlapsInput,
        .MissingInventory => error.MissingLibraryInventory,
        .MissingParent => error.FileNotFound,
        .Published => true,
        .Retirement => unreachable,
    };
}
