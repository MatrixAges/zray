const std = @import("std");
const compiler = @import("compiler");
const store = @import("rx_analysis").store;
const Loaded = @import("../project.zig").Loaded;
const Inputs = @import("watch_inputs").Inputs;
const memory = @import("zx").memory;
const workflow = @import("cli_source").library_analyze;
const Sources = @import("../sources.zig");
const Libraries = @import("inputs.zig");
const std_bundle = @import("../std_bundle/root.zig");
const abi = @import("cli_abi").layouts.@"zig:library_workflow_host";
const CompiledLoad = std.meta.Child(@FieldType(workflow.Output, "compiled"));
const rules = @import("cli_source");
const compilation_exports = rules.compilation_exports;
const zx = @import("zx");

pub const Module = struct {
    name: []const u8,
    analysis: compiler.AnalysisResult,
    sources: []const compiler.project.Source,
    store_definitions: []const store.Definition = &.{},
};

pub const Result = struct {
    arena: *std.heap.ArenaAllocator,
    modules: []Module,
    parse_cache: ?*compiler.project.ParseCache = null,
    compiled: ?compiler.library.Result = null,
    legacy_single: bool = false,
    pub fn deinit(self: *Result) void {
        for (self.modules) |*module| module.analysis.deinit();
        if (self.compiled) |*library| library.deinit();
        if (self.parse_cache) |cache| cache.deinit();

        const allocator = self.arena.child_allocator;

        self.arena.deinit();
        allocator.destroy(self.arena);

        self.* = undefined;
    }

    pub fn link(self: *Result, allocator: std.mem.Allocator) !compiler.library.Result {
        if (self.compiled) |compiled| {
            self.compiled = null;

            return compiled;
        }

        var scratch = std.heap.ArenaAllocator.init(allocator);

        defer scratch.deinit();

        const temporary = scratch.allocator();
        const inputs = try temporary.alloc(compiler.library.Input, self.modules.len);

        for (self.modules, inputs) |*module, *input| {
            if (module.analysis.value != .ir) return error.InvalidAnalysis;

            const initializers = try store.collectInitializers(temporary, module.store_definitions, &module.analysis.value.ir, module.analysis.public_functions);

            input.* = .{ .name = module.name, .analysis = &module.analysis, .borrowed_initializers = initializers };
        }

        return compiler.library.link(allocator, inputs);
    }
    pub fn collectSources(self: *const Result, allocator: std.mem.Allocator) !std.ArrayList(compiler.project.Source) {
        const modules = self.modules;
        var scratch = std.heap.ArenaAllocator.init(allocator);

        defer scratch.deinit();

        const temporary = scratch.allocator();
        const sources = memory.borrowListColumn([]const u8, "sources", "path", modules);
        const SourcesInput = zx.facade.DerefOne(@typeInfo(@TypeOf(compilation_exports.library_sources)).@"fn".param_types[1].?);

        const layout = compilation_exports.library_sources(temporary, &.{ .sources = zx.columns.columns(@FieldType(SourcesInput, "sources"), sources), .count = modules.len }) catch |err| switch (@as(anyerror, err)) {
            error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
            else => return err,
        };

        const total = std.math.cast(usize, layout.total) orelse return error.OutOfMemory;
        const items = try allocator.alloc(compiler.project.Source, total);

        for (modules, layout.offsets) |module, offset| {
            @memcpy(items[@intCast(offset)..][0..module.sources.len], module.sources);
        }

        return .fromOwnedSlice(items);
    }
};

pub const Options = struct {
    io: std.Io,
    backing: std.mem.Allocator,
    loaded: Loaded,
    writer: *std.Io.Writer,
    inputs: ?*Inputs = null,
    parse_cache: ?*compiler.project.ParseCache = null,
    preserve_zig_entry: bool = false,
    unreferenced_sink: ?*compiler.unreferenced.Collector = null,
};

pub fn run(allocator: std.mem.Allocator, options: Options) !?Result {
    var analysis: State = .{ .allocator = allocator, .options = &options };
    const exports = options.loaded.config.exports;
    var invocation = std.heap.ArenaAllocator.init(options.backing);

    defer invocation.deinit();
    defer analysis.deinit();

    var input = try compilation_exports.initial_library_analysis(invocation.allocator(), &.{ .exports = exports, .root = options.loaded.project.root_dir, .library = options.loaded.config.library, .preserve_legacy = options.preserve_zig_entry });

    while (true) {
        const step = try workflow.executeIn(invocation.allocator(), input);

        input = step.next;

        switch (step.phase) {
            .Begin => try beginLibraryAnalysis(&analysis),
            .Discover => input.has_rx = try readLibraryDependencies(&analysis, input.entry.?.path),
            .InferRx => {
                const entry = input.entry.?;

                input.inference = try inferLibraryRx(&analysis, input.index, entry.name, entry.path);
            },
            .InferZx => input.inference = try inferLibraryZx(&analysis, input.index, input.entry.?.name),
            .Done => {
                const result = step.result.?;

                if (result.diagnostic) |message| try options.writer.writeAll(message);

                return switch (result.outcome) {
                    .Ready => if (step.compiled) |selected| try loadCompiled(allocator, options, selected) else analysis.take(),
                    .Invalid => null,
                    .MissingExports => error.MissingPublicModules,
                };
            },
            .Start => unreachable,
        }
    }
}

const State = struct {
    allocator: std.mem.Allocator,
    options: *const Options,
    result: ?Result = null,
    count: usize = 0,
    cache: *compiler.project.ParseCache = undefined,
    libraries: ?Libraries = null,
    texts: ?Sources.RetainedTexts = null,
    active: ?compiler.project.Options = null,
    detected: []const compiler.project.Source = &.{},
    fn deinit(self: *State) void {
        if (self.texts) |*texts| texts.store.deinit();
        if (self.libraries) |*libraries| libraries.deinit();

        if (self.result) |*result| {
            result.modules = result.modules[0..self.count];

            result.deinit();
        }
    }

    fn take(self: *State) Result {
        const result = self.result.?;

        self.result = null;

        return result;
    }
    fn memory(self: *State) std.mem.Allocator {
        return self.result.?.arena.allocator();
    }
};

fn beginLibraryAnalysis(self: *State) anyerror!void {
    const allocator = self.allocator;
    const arena = try allocator.create(std.heap.ArenaAllocator);
    arena.* = .init(allocator);
    self.result = .{ .arena = arena, .modules = &.{} };

    const owned = arena.allocator();

    self.result.?.modules = try owned.alloc(Module, self.options.loaded.config.exports.len);

    self.cache = self.options.parse_cache orelse local: {
        const cache = try owned.create(compiler.project.ParseCache);
        cache.* = .{ .allocator = allocator, .keeps_replaced = true };
        self.result.?.parse_cache = cache;

        break :local cache;
    };

    self.libraries = .{ .allocator = owned };
    self.texts = .{ .store = .{ .arena = arena } };

    try self.texts.?.store.initialize();
}

fn readLibraryDependencies(self: *State, path: []const u8) anyerror!bool {
    var project = self.options.loaded.project;
    project.entry = try self.memory().dupe(u8, path);

    const options = self.options;
    const stored = try Sources.readLibrary(options.io, self.memory(), project, self.cache, options.inputs, &self.libraries.?, &self.texts.?);

    try std_bundle.ensureLoaded(options.io, &self.libraries.?, project, stored.sources, &.{});

    project.compiled_libraries = self.libraries.?.libraries.items;
    self.active = project;
    self.detected = stored.sources;

    return stored.has_rx;
}

fn inferLibraryRx(self: *State, row: u64, name: []const u8, path: []const u8) anyerror!abi.Inference {
    const options = self.options;

    const project = self.active orelse direct: {
        var direct = options.loaded.project;

        direct.entry = try self.memory().dupe(u8, path);

        break :direct direct;
    };

    self.active = null;

    const prepared = (try @import("../rx/preparation/project.zig").run(self.memory(), .{
        .io = options.io,
        .project = project,
        .writer = options.writer,
        .parse_cache = self.cache,
        .inputs = options.inputs,
        .exports = &.{.{ .name = name, .path = project.entry }},
        .texts = &self.texts.?,
        .unreferenced_sink = options.unreferenced_sink,
    })) orelse return .{ .valid = false, .issue = null };

    return append(self, row, .{
        .name = name,
        .analysis = prepared.analysis,
        .sources = prepared.sources,
        .store_definitions = prepared.store_definitions,
    });
}

fn inferLibraryZx(self: *State, row: u64, name: []const u8) anyerror!abi.Inference {
    const entry = self.active.?.entry;
    var opts = self.active.?;
    opts.preserve_generic_templates = true;

    const inferred = try compiler.analyzeProjectWithCache(self.memory(), self.detected, opts, self.cache);

    if (self.options.unreferenced_sink) |sink| {
        if (inferred.value == .ir) try sink.recordZxProject(inferred, self.detected, entry);
    }

    self.active = null;

    return append(self, row, .{ .name = name, .analysis = inferred, .sources = self.detected });
}

fn append(self: *State, row: u64, value: Module) !abi.Inference {
    const module = &self.result.?.modules[@intCast(row)];
    const allocator = self.memory();

    module.* = value;
    self.count += 1;
    module.name = try allocator.dupe(u8, value.name);

    if (module.analysis.value != .diagnostic) return .{ .valid = true, .issue = null };

    const issue = module.analysis.value.diagnostic;
    const source = module.sources[issue.source_index orelse 0];

    if ((issue.code == .naming or issue.code == .style) and source.template_origins.len == 0) {
        const abs_path = try std.fs.path.resolve(allocator, &.{ self.options.loaded.project.root_dir, source.path });
        const parsed = try self.cache.getModule(source.source, abs_path);
        const issues = try parsed.checkAll(allocator);

        defer {
            for (issues) |diag| diag.deinit();

            allocator.free(issues);
        }

        if (issues.len > 1) {
            for (issues) |diag| {
                const loc = zx.source.locate(source.source, diag.span.start);

                try self.options.writer.print("{s}:{d}:{d}: {s}: {s}\n", .{ source.path, loc.line, loc.column, @tagName(diag.code), diag.message });
            }

            return .{ .valid = false, .issue = null };
        }
    }

    return compilation_exports.library_inference_issue(allocator, &.{ .path = source.path, .source = source.source, .original = source.original, .offset = issue.span.start, .code = @tagName(issue.code), .message = issue.message });
}

fn loadCompiled(allocator: std.mem.Allocator, options: Options, plan: CompiledLoad) !Result {
    const arena = try allocator.create(std.heap.ArenaAllocator);
    arena.* = std.heap.ArenaAllocator.init(allocator);

    errdefer {
        arena.deinit();
        allocator.destroy(arena);
    }

    const owned = arena.allocator();
    const project = options.loaded.project;
    const path = try owned.dupe(u8, plan.artifact);
    const selected = plan.selection;

    var decoded = try Libraries.openArtifact(options.backing, .{
        .io = options.io,
        .path = path,
        .scopes = project.package_scopes,
        .inputs = options.inputs,
    });

    defer decoded.deinit();

    if (!selected.valid) return error.InvalidCompiledExport;

    const exports = try zx.columns.bridge([]const compiler.library.PublicReference, owned, selected.references);
    const legacy_single = if (plan.inventory) |inventory| try legacySingle(owned, options, inventory) else false;

    const library = try compiler.library.load(allocator, .{
        .instance = project.root_dir,
        .artifact = path,
        .program = decoded.program,
        .exports = decoded.exports,
        .nominal_types = decoded.nominal_types,
        .store_initializers = decoded.store_initializers,
    }, exports);

    return .{ .arena = arena, .modules = &.{}, .compiled = library, .legacy_single = legacy_single };
}

fn legacySingle(allocator: std.mem.Allocator, options: Options, path: []const u8) !bool {
    if (options.inputs) |inputs| try inputs.add(options.io, path);

    @import("../../package/project.zig").validateWithInputs(options.io, allocator, path, options.loaded.project.package_scopes, options.inputs) catch |err| switch (@as(anyerror, err)) {
        error.FileNotFound => return false,
        else => return err,
    };

    var scratch = std.heap.ArenaAllocator.init(options.backing);

    defer scratch.deinit();

    const read = rules.library_legacy_output.executeIn(scratch.allocator(), path, options.io) catch |err| switch (@as(anyerror, err)) {
        error.FileNotFound => return false,
        else => return err,
    };

    if (options.inputs) |inputs| try inputs.record(options.io, path, read.bytes);

    return switch (read.output.status) {
        .Ready => read.output.legacy,
        inline else => |failure| @field(anyerror, @tagName(failure)),
    };
}
