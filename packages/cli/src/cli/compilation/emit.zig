const std = @import("std");
const compiler = @import("compiler");
const zx = @import("zx");
const native = @import("../build/native.zig");
const Error = @import("../sources/effects.zig").Error;
const State = @import("state.zig").State;
const layouts = @import("cli_abi").layouts.@"zig:compilation_host";
const Text = layouts.CompilationText;
const TextEmission = layouts.TextEmission;
const ModuleEmission = layouts.ModuleEmission;
const OutputIssue = layouts.OutputIssue;
const GenerationStats = layouts.GenerationStats;
const StageError = Error || std.mem.Allocator.Error;
const verification = @import("../verify.zig");
const rules = @import("cli_source");
const Cache = compiler.zig.GenerationCache;

pub fn writeCompilationDiagnostic(handle: *const anyopaque, message: []const u8) Error!void {
    const self = State.get(handle);

    self.context.stderr.writeAll(message) catch |err| return self.failure.save(err);
}

pub fn analyzeCompilation(handle: *const anyopaque, cache: bool) Error!?[]const u8 {
    const self = State.get(handle);
    const allocator = self.context.allocator;

    self.analyzed = if (cache)
        compiler.analyzeProjectIncremental(allocator, self.sources, self.loaded.project, &self.semantic.?) catch |err| return self.failure.save(err)

    else
        compiler.analyzeProjectWithCache(allocator, self.sources, self.loaded.project, &self.semantic.?.parse_cache) catch |err| return self.failure.save(err);

    const result = &self.analyzed.?.value;

    return if (result.* == .diagnostic) result.diagnostic.message else null;
}

pub fn verifyCompilationProgram(handle: *const anyopaque) Error!bool {
    const self = State.get(handle);

    defer closeAnalysis(self);

    const options = self.options();

    return compiler.verification.check(self.context.io, verification.workspace_allocator, self.analyzed.?.value.ir, self.sources, self.loaded.project.entry, .{ .solver = options.solver, .output = options.output }, self.context.stderr) catch |err| self.failure.save(err);
}

pub fn generateCompilationFpga(handle: *const anyopaque) Error!bool {
    const self = State.get(handle);

    defer closeAnalysis(self);

    return @import("../fpga.zig").runProgram(self.context, &self.analyzed.?.value.ir, self.sources, self.loaded.project.entry) catch |err| self.failure.save(err);
}

fn closeAnalysis(self: *State) void {
    self.analyzed.?.deinit();

    self.analyzed = null;
}

pub fn openCompilationGeneration(handle: *const anyopaque) Error!void {
    const self = State.get(handle);
    const context = &self.context;

    self.generation = openGeneration(context.io, context.allocator, self.loaded.project.root_dir) catch |err| return self.failure.save(err);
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
        .verification_allocator = verification.workspace_allocator,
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

pub fn emitCompilationText(allocator: std.mem.Allocator, handle: *const anyopaque, original: []const u8) StageError!*const TextEmission {
    const self = State.get(handle);
    var abi: std.Io.Writer.Allocating = .init(allocator);

    defer abi.deinit();

    const type_output = if (self.options().output != null) &abi.writer else null;
    const emitted = try allocator.create(TextEmission);
    const result = compiler.compileProjectVerified(self.context.allocator, configuration(self, type_output)) catch |err| return self.failure.save(err);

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

pub fn emitCompilationModules(allocator: std.mem.Allocator, handle: *const anyopaque, original: []const u8, cache_directory: ?[]const u8) StageError!*const ModuleEmission {
    const self = State.get(handle);

    if (cache_directory) |directory| {
        self.generation = try Cache.initPersistent(self.context.allocator, self.context.io, directory, @import("cache_identity").digest());
    }

    var abi: std.Io.Writer.Allocating = .init(allocator);

    defer abi.deinit();

    const emitted = try allocator.create(ModuleEmission);
    const type_output = if (self.options().output != null) &abi.writer else null;
    const result = compiler.compileProjectModulesVerified(self.context.allocator, configuration(self, type_output)) catch |err| return self.failure.save(err);

    if (result == .diagnostic) {
        emitted.* = .{ .issue = try outputIssue(allocator, self, original, result.diagnostic) };

        return emitted;
    }

    self.bundle = result.bundle;
    emitted.* = .{ .issue = null };

    return emitted;
}

pub fn finishCompilationGeneration(allocator: std.mem.Allocator, handle: *const anyopaque, show_stats: bool) std.mem.Allocator.Error!?*const GenerationStats {
    const self = State.get(handle);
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

pub fn reportCompilationGeneration(handle: *const anyopaque) Error!void {
    const self = State.get(handle);
    const cache = if (self.generation) |*active| active else null;

    reportGeneration(cache, &self.context) catch |err| return self.failure.save(err);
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

pub fn resolveCompilationToolchain(handle: *const anyopaque) Error!bool {
    const self = State.get(handle);
    const context = &self.context;
    const writer = context.stderr;

    self.paths = @import("toolchain_cache").resolve(context.io, context.allocator, context.environment) catch |err| {
        if (err == error.OutOfMemory or err == error.Canceled) return self.failure.save(err);

        writer.print("zxc toolchain cache: {s}\n", .{@errorName(err)}) catch |issue| return self.failure.save(issue);

        if (err == error.ZxcZigRequired) writer.writeAll("this zxc does not embed Zig; set ZXC_ZIG to a Zig " ++ @import("bundle").zig_version ++ " executable\n") catch |issue| return self.failure.save(issue);

        writer.flush() catch |issue| return self.failure.save(issue);

        return false;
    };

    return true;
}

pub fn buildCompilationModules(handle: *const anyopaque) Error!native.CompilationStatus {
    const self = State.get(handle);
    const bundle = &self.bundle.?;
    const project = @import("../standard.zig").resolve(self.context.allocator, self.loaded, bundle.native_modules.import_names, self.paths.standard, bundle.modules) catch |err| return self.failure.save(err);
    const result = native.run(&self.context, bundle, &project, self.paths) catch |err| return self.failure.save(err);

    return native.sourceStatusAs(native.CompilationStatus, result);
}
