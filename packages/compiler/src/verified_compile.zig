const std = @import("std");
const compiler = @import("root.zig");
const genz = @import("genz");
const zx = @import("zx");

pub const Options = struct {
    io: std.Io,
    sources: []const compiler.project.Source,
    project: compiler.project.Options,
    parse_cache: ?*compiler.project.ParseCache = null,
    semantic_cache: ?*compiler.project.SemanticCache = null,
    generation_cache: ?*compiler.zig.GenerationCache = null,
    solver: ?[]const u8 = null,
    verification_allocator: ?std.mem.Allocator = null,
    dependencies: ?*std.ArrayList([]const u8) = null,
    writer: *std.Io.Writer,
    type_output: ?*std.Io.Writer = null,
    /// Requires a threadsafe allocator and threadsafe parents for parallel source analysis.
    concurrent_analysis: bool = false,
};

pub fn compile(allocator: std.mem.Allocator, options: Options) !compiler.Result {
    var analyzed = try analyze(allocator, options);

    defer analyzed.deinit();

    if (analyzed.value == .diagnostic) return .{ .diagnostic = try analyzed.value.diagnostic.clone(allocator) };

    return render(allocator, options, analyzed.value.ir);
}

pub fn emit(allocator: std.mem.Allocator, options: Options, analyzed: *const compiler.AnalysisResult) !compiler.Result {
    if (analyzed.value == .diagnostic) return .{ .diagnostic = try analyzed.value.diagnostic.clone(allocator) };
    if (try checkProgram(allocator, options, analyzed.value.ir)) |issue| return .{ .diagnostic = try issue.clone(allocator) };

    return render(allocator, options, analyzed.value.ir);
}

fn render(allocator: std.mem.Allocator, options: Options, program: compiler.ir.Program) !compiler.Result {
    if (program.native_modules.count() != 0) {
        const writer = options.type_output orelse return .{ .diagnostic = .{ .code = .module, .span = .{ .start = 0, .end = 0 }, .message = "native modules require shared type output; use --out or build" } };
        const bundle = if (options.concurrent_analysis) try genz.zx.bundleConcurrent(allocator, program) else try genz.zx.bundle(allocator, program);

        defer allocator.free(bundle.types);
        errdefer allocator.free(bundle.source);

        const aliases = try renderSourceAliases(allocator, program.native_modules, options.project);

        defer allocator.free(aliases);

        try writer.writeAll(bundle.types);
        try writer.writeAll(aliases);

        return .{ .source = bundle.source };
    }

    return .{ .source = if (options.concurrent_analysis) try genz.zx.emitConcurrent(allocator, program) else try genz.zx.emit(allocator, program) };
}

fn renderSourceAliases(allocator: std.mem.Allocator, modules: compiler.ir.NativeModuleTable, options: compiler.project.Options) ![]u8 {
    const rule = @import("generated_source_abi");
    const Input = std.meta.Child(rule.Input);
    const Sources = std.meta.Child(@FieldType(Input, "fallback"));
    const Lists = std.meta.Child(@FieldType(Sources, "interfaces"));
    const fields = .{ .specifiers = "specifier", .identities = "identity" };
    const memory = zx.memory;
    const scopes = options.package_scopes;
    const roots = memory.borrowTextColumn("root", scopes);
    const interfaces = memory.borrowListFields(&.{"native_interfaces"}, fields, scopes);
    const externals = memory.borrowListFields(&.{"externals"}, fields, scopes);

    const defaults: []const compiler.project.PackageScope = &.{.{
        .root = options.root_dir,
        .packages = &.{},
        .native_interfaces = options.native_interfaces,
        .externals = options.externals,
    }};

    const default_interfaces = memory.borrowListFields(&.{"native_interfaces"}, fields, defaults);
    const default_externals = memory.borrowListFields(&.{"externals"}, fields, defaults);
    var arena = std.heap.ArenaAllocator.init(allocator);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    defer arena.deinit();

    const input: Input = .{
        .modules = &.{ .specifiers = modules.specifiers, .identities = modules.identities },
        .scopes = &.{
            .count = scopes.len,
            .roots = @ptrCast(&roots),
            .interfaces = &interfaces.bind(Lists),
            .externals = &externals.bind(Lists),
        },
        .fallback = &.{ .interfaces = &default_interfaces.bind(Lists), .externals = &default_externals.bind(Lists) },
        .root = options.root_dir,
    };

    const module = (rule.executeIn(scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    }) orelse return allocator.dupe(u8, "");

    if (!module.valid) return error.OutOfMemory;

    return compiler.zig.file_ledger.renderModule(allocator, arena.allocator(), std.meta.Child(@TypeOf(module)), module);
}

pub const ModuleResult = union(enum) {
    bundle: compiler.zig.ModuleBundle,
    diagnostic: compiler.Diagnostic,
    pub fn deinit(self: *ModuleResult) void {
        switch (self.*) {
            .bundle => |*bundle| bundle.deinit(),
            .diagnostic => |issue| issue.deinit(),
        }

        self.* = undefined;
    }
};

pub const LibraryResult = union(enum) {
    bundle: compiler.zig.LibraryBundle,
    diagnostic: compiler.Diagnostic,
};

pub fn emitLibrary(allocator: std.mem.Allocator, options: Options, library: *const compiler.library.Result) !LibraryResult {
    for (library.exports, 0..) |_, index| {
        var scoped = options;
        const program = try library.module(index);

        scoped.project.entry = program.file_name;

        if (try checkProgram(allocator, scoped, program)) |issue| return .{ .diagnostic = try issue.clone(allocator) };
    }

    return .{ .bundle = try @import("backends/zig/library.zig").createCached(allocator, library, options.generation_cache) };
}

pub fn compileModules(allocator: std.mem.Allocator, options: Options) !ModuleResult {
    var analyzed = try analyze(allocator, options);

    defer analyzed.deinit();

    if (analyzed.value == .diagnostic) return .{ .diagnostic = try analyzed.value.diagnostic.clone(allocator) };

    return .{ .bundle = try @import("backends/zig/modules.zig").createCached(allocator, &analyzed, options.generation_cache) };
}

fn analyze(allocator: std.mem.Allocator, options: Options) !compiler.AnalysisResult {
    var analyzed = if (options.semantic_cache) |cache| try compiler.analyzeProjectIncremental(allocator, options.sources, options.project, cache) else if (options.parse_cache) |cache| try compiler.analyzeProjectWithCache(allocator, options.sources, options.project, cache) else try compiler.analyzeProject(allocator, options.sources, options.project);

    errdefer analyzed.deinit();

    if (analyzed.value == .diagnostic) return analyzed;
    // Every project analysis branch validates its final IR before returning it.
    if (try checkRequirements(allocator, options, analyzed.value.ir)) |issue| analyzed.value = .{ .diagnostic = issue };

    return analyzed;
}

pub fn emitModules(allocator: std.mem.Allocator, options: Options, analyzed: *const compiler.AnalysisResult) !ModuleResult {
    if (analyzed.value == .diagnostic) return .{ .diagnostic = try analyzed.value.diagnostic.clone(allocator) };
    if (try checkProgram(allocator, options, analyzed.value.ir)) |issue| return .{ .diagnostic = try issue.clone(allocator) };

    return .{ .bundle = try @import("backends/zig/modules.zig").createCached(allocator, analyzed, options.generation_cache) };
}

fn checkProgram(allocator: std.mem.Allocator, options: Options, program: compiler.ir.Program) !?compiler.Diagnostic {
    if (try compiler.validateIr(allocator, program)) |issue| return issue;

    return checkRequirements(allocator, options, program);
}

fn checkRequirements(allocator: std.mem.Allocator, options: Options, program: compiler.ir.Program) !?compiler.Diagnostic {
    if (options.dependencies) |dependencies| {
        for (program.native_modules.import_names) |name| try dependencies.append(allocator, try allocator.dupe(u8, name));
    }

    if (!program.type_only and (options.solver != null or compiler.verification.hasContracts(&program))) {
        if (!try compiler.verification.check(options.io, options.verification_allocator orelse allocator, program, options.sources, options.project.entry, .{ .solver = options.solver }, options.writer)) return .{ .code = .contract, .span = .{ .start = 0, .end = 0 }, .message = "program verification did not succeed; code was not generated" };
    }

    return null;
}
