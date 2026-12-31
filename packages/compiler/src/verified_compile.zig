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
    check_ownership: bool = true,
    compact: bool = true,
};

pub fn compile(allocator: std.mem.Allocator, options: Options) !compiler.Result {
    var analyzed = try analyze(allocator, options);

    defer analyzed.deinit();

    if (analyzed.value == .diagnostic) return .{ .diagnostic = try analyzed.value.diagnostic.clone(allocator) };

    return render(allocator, options, analyzed.value.ir);
}

pub fn emit(allocator: std.mem.Allocator, options: Options, analyzed: *const compiler.AnalysisResult) !compiler.Result {
    if (analyzed.value == .diagnostic) return .{ .diagnostic = try analyzed.value.diagnostic.clone(allocator) };
    if (try checkProgram(allocator, options, analyzed.value.ir)) |issue| return .{ .diagnostic = try takeDiagnostic(allocator, issue) };

    return render(allocator, options, analyzed.value.ir);
}

fn render(allocator: std.mem.Allocator, options: Options, program: compiler.ir.Program) !compiler.Result {
    if (program.native_modules.count() != 0) {
        const writer = options.type_output orelse return .{ .diagnostic = .{ .code = .module, .span = .{ .start = 0, .end = 0 }, .message = "native modules require shared type output; use --out or build" } };

        const bundle = if (options.concurrent_analysis)
            try genz.zx.bundleConcurrentWith(allocator, program, options.compact)
        else
            try genz.zx.bundleWith(allocator, program, options.compact);

        defer allocator.free(bundle.types);
        errdefer allocator.free(bundle.source);

        try writeSourceTypes(allocator, writer, bundle.types, program.native_modules, options.project);

        return .{ .source = bundle.source };
    }

    const source = if (options.concurrent_analysis)
        try genz.zx.emitConcurrentWith(allocator, program, options.compact)
    else
        try genz.zx.emitWith(allocator, program, options.compact);

    return .{ .source = source };
}

fn writeSourceTypes(allocator: std.mem.Allocator, writer: *std.Io.Writer, types: []const u8, modules: compiler.ir.NativeModuleTable, options: compiler.project.Options) !void {
    const rule = zx.facade.OperationWith(@import("generated_execution_compiler_facade"), "SourceAbi", "source_abi", .{ .wrap_out = true });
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
        .interfaces = scope_interfaces,
        .externals = scope_externals,
    };

    const fallback_interfaces = default_interfaces.bind(Lists);
    const fallback_externals = default_externals.bind(Lists);

    const fallback_val: Sources = .{
        .interfaces = fallback_interfaces,
        .externals = fallback_externals,
    };

    const input: Input = .{
        .modules = modules_val,
        .scopes = scopes_val,
        .fallback = fallback_val,
        .root = options.root_dir,
    };

    const aliases = (rule.executeCanonical(scratch.allocator(), input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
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

        if (try checkProgram(allocator, scoped, program)) |issue| return .{ .diagnostic = try takeDiagnostic(allocator, issue) };
    }

    return .{ .bundle = try @import("backends/zig/library.zig").createCachedWith(allocator, library, options.generation_cache, options.compact) };
}

pub fn compileModules(allocator: std.mem.Allocator, options: Options) !ModuleResult {
    var analyzed = try analyze(allocator, options);

    defer analyzed.deinit();

    if (analyzed.value == .diagnostic) return .{ .diagnostic = try analyzed.value.diagnostic.clone(allocator) };

    return .{ .bundle = try @import("backends/zig/modules.zig").createCachedWith(allocator, &analyzed, options.generation_cache, options.compact) };
}

fn analyze(allocator: std.mem.Allocator, options: Options) !compiler.AnalysisResult {
    var analyzed = if (options.semantic_cache) |cache| try compiler.analyzeProjectIncremental(allocator, options.sources, options.project, cache) else if (options.parse_cache) |cache| try compiler.analyzeProjectWithCache(allocator, options.sources, options.project, cache) else try compiler.analyzeProject(allocator, options.sources, options.project);

    errdefer analyzed.deinit();

    if (analyzed.value == .diagnostic) return analyzed;

    // Every project analysis branch validates its final IR before returning it.
    if (try checkRequirements(allocator, options, analyzed.value.ir)) |issue| {
        defer issue.deinit();

        var arena_issue = try issue.clone(analyzed.arena.allocator());

        arena_issue.message_allocator = null;
        analyzed.value = .{ .diagnostic = arena_issue };
    }

    return analyzed;
}

pub fn emitModules(allocator: std.mem.Allocator, options: Options, analyzed: *const compiler.AnalysisResult) !ModuleResult {
    if (analyzed.value == .diagnostic) return .{ .diagnostic = try analyzed.value.diagnostic.clone(allocator) };
    if (try checkProgram(allocator, options, analyzed.value.ir)) |issue| return .{ .diagnostic = try takeDiagnostic(allocator, issue) };

    return .{ .bundle = try @import("backends/zig/modules.zig").createCachedWith(allocator, analyzed, options.generation_cache, options.compact) };
}

fn takeDiagnostic(allocator: std.mem.Allocator, issue: compiler.Diagnostic) !compiler.Diagnostic {
    defer issue.deinit();

    return issue.clone(allocator);
}

fn checkProgram(allocator: std.mem.Allocator, options: Options, program: compiler.ir.Program) !?compiler.Diagnostic {
    if (try compiler.validateIr(allocator, program)) |issue| return issue;

    return checkRequirements(allocator, options, program);
}

fn findSource(sources: []const compiler.project.Source, path: []const u8) ?usize {
    for (sources, 0..) |src, si| if (std.mem.eql(u8, src.path, path)) return si;

    return null;
}

fn checkRequirements(allocator: std.mem.Allocator, options: Options, program: compiler.ir.Program) !?compiler.Diagnostic {
    if (options.dependencies) |dependencies| {
        for (program.native_modules.import_names) |name| try dependencies.append(allocator, try allocator.dupe(u8, name));
    }

    if (compiler.verification.requiresProof(&program, program.type_only, options.solver != null)) {
        if (!try compiler.verification.check(options.io, options.verification_allocator orelse allocator, program, options.sources, options.project.entry, .{ .solver = options.solver }, options.writer)) return .{ .code = .contract, .span = .{ .start = 0, .end = 0 }, .message = "program verification did not succeed; code was not generated" };
    }

    if (!options.check_ownership) return null;

    const conflicts = try compiler.loop_copy.analyzeOwnershipConflicts(allocator, options.verification_allocator orelse allocator, program, &.{});

    defer compiler.loop_copy.deinitWarnings(allocator, conflicts);

    if (conflicts.len == 0) return null;

    var first_buf: std.Io.Writer.Allocating = .init(allocator);

    defer first_buf.deinit();

    var line_arena = std.heap.ArenaAllocator.init(allocator);

    defer line_arena.deinit();

    var lines: compiler.loop_copy.LineCache = .empty;
    var first_src: ?usize = null;

    for (conflicts, 0..) |c, idx| {
        const raw_path = if (c.function_index) |fi| if (fi < program.functions.files.len) program.functions.files[fi] else options.project.entry else options.project.entry;
        const path = if (std.mem.indexOfScalar(u8, raw_path, '#')) |hash| raw_path[0..hash] else raw_path;
        const si = findSource(options.sources, path);
        const text = if (si) |i| options.sources[i].original orelse options.sources[i].source else "";

        if (idx == 0) first_src = si;

        const offsets = try compiler.loop_copy.cachedLines(&lines, line_arena.allocator(), path, text);

        try compiler.loop_copy.formatConflictWithLines(if (idx == 0) &first_buf.writer else options.writer, path, text, c, offsets);
    }

    const raw = std.mem.trimEnd(u8, first_buf.written(), "\r\n");
    const msg = if (std.mem.indexOf(u8, raw, "error[ownership-conflict]:")) |pos| raw[pos..] else raw;

    return .{ .code = .ownership, .span = .{ .start = @intCast(conflicts[0].span_start), .end = @intCast(conflicts[0].span_end) }, .source_index = first_src, .message = try allocator.dupe(u8, msg), .message_allocator = allocator };
}
