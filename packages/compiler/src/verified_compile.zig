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

        try writeSourceTypes(allocator, writer, bundle.types, program.native_modules, options.project);

        return .{ .source = bundle.source };
    }

    return .{ .source = if (options.concurrent_analysis) try genz.zx.emitConcurrent(allocator, program) else try genz.zx.emit(allocator, program) };
}

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

fn writeSourceTypes(allocator: std.mem.Allocator, writer: *std.Io.Writer, types: []const u8, modules: compiler.ir.NativeModuleTable, options: compiler.project.Options) !void {
    const rule = zx.facade.OperationWith(@import("generated_compiler_facade"), "SourceAbi", "source_abi", .{ .wrap_out = true });
    const Input = rule.ValueInput;
    const Modules = zx.facade.DerefOne(@FieldType(Input, "modules"));
    const Scopes = zx.facade.DerefOne(@FieldType(Input, "scopes"));
    const Sources = zx.facade.DerefOne(@FieldType(Input, "fallback"));
    const Lists = zx.facade.DerefOne(@FieldType(Sources, "interfaces"));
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

    const modules_val: Modules = .{ .specifiers = modules.specifiers, .identities = modules.identities };
    const scope_interfaces = interfaces.bind(Lists);
    const scope_externals = externals.bind(Lists);

    const scopes_val: Scopes = .{
        .count = scopes.len,
        .roots = zx.columns.pointer(@FieldType(Scopes, "roots"), &roots),
        .interfaces = ptrOrVal(@FieldType(Scopes, "interfaces"), &scope_interfaces),
        .externals = ptrOrVal(@FieldType(Scopes, "externals"), &scope_externals),
    };

    const fallback_interfaces = default_interfaces.bind(Lists);
    const fallback_externals = default_externals.bind(Lists);

    const fallback_val: Sources = .{
        .interfaces = ptrOrVal(@FieldType(Sources, "interfaces"), &fallback_interfaces),
        .externals = ptrOrVal(@FieldType(Sources, "externals"), &fallback_externals),
    };

    const input: Input = .{
        .modules = ptrOrVal(@FieldType(Input, "modules"), &modules_val),
        .scopes = ptrOrVal(@FieldType(Input, "scopes"), &scopes_val),
        .fallback = ptrOrVal(@FieldType(Input, "fallback"), &fallback_val),
        .root = options.root_dir,
    };

    const aliases = (rule.executeCanonical(scratch.allocator(), input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    }) orelse return error.OutOfMemory;

    const chunks = try scratch.allocator().dupe([]const u8, aliases);

    try writer.writeAll(types);
    try writer.writeVecAll(chunks);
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

    if (compiler.verification.requiresProof(&program, program.type_only, options.solver != null)) {
        if (!try compiler.verification.check(options.io, options.verification_allocator orelse allocator, program, options.sources, options.project.entry, .{ .solver = options.solver }, options.writer)) return .{ .code = .contract, .span = .{ .start = 0, .end = 0 }, .message = "program verification did not succeed; code was not generated" };
    }

    return null;
}
