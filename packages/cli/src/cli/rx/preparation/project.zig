const std = @import("std");
const rx_exports = @import("cli_source").rx_exports;
const compiler = @import("compiler");
const analysis = @import("rx_analysis");
const rx = @import("rx");
const Inputs = @import("watch_inputs").Inputs;
const collection = @import("../collection.zig");
const Sources = @import("../../sources.zig");
const Libraries = @import("../../library/inputs.zig");
const std_bundle = @import("../../std_bundle/root.zig");
const rule = @import("cli_source").prepare_rx_project;
const Inferred = analysis.module.Result;
const zx = @import("zx");
const Input = rule.Input;
const SourceColumns = std.meta.Child(@FieldType(Input, "source_columns"));
const LoadedRoot = std.meta.Child(@FieldType(Input, "discovered"));
const Paths = @FieldType(SourceColumns, "paths");

fn initialKnown(comptime T: type) T {
    return .{ .paths = &.{}, .index = .{ .keys = &.{}, .values = &.{}, .buckets = &.{} } };
}

pub const Result = struct { analysis: compiler.AnalysisResult, sources: []const compiler.project.Source, store_definitions: []const analysis.store.Definition, provider_bindings: []const compiler.project.test_tier.ProviderBinding = &.{} };

pub const Options = struct {
    io: std.Io,
    project: compiler.project.Options,
    writer: *std.Io.Writer,
    parse_cache: *compiler.project.ParseCache,
    inputs: ?*Inputs = null,
    exports: []const analysis.project.Export = &.{},
    texts: ?*Sources.RetainedTexts = null,
    unreferenced_sink: ?*compiler.unreferenced.Collector = null,
};

const State = struct {
    allocator: std.mem.Allocator,
    options: *const Options,
    owner: []const u8 = undefined,
    libraries: Libraries,
    traversal: Sources.Traversal,
    loaded: ?collection.Result = null,
    module_paths: zx.memory.TextColumn = undefined,
    function_paths: zx.memory.TextColumn = undefined,
    function_sources: zx.memory.TextColumn = undefined,
    discovered_paths: zx.memory.TextColumn = undefined,
    functions: SourceColumns = undefined,
    loaded_root: LoadedRoot = undefined,
    inferred: ?Inferred = null,
    fn deinit(self: *State) void {
        if (self.inferred) |*result| result.deinit();

        self.traversal.deinit();
        if (self.loaded) |*loaded| loaded.deinit();

        self.libraries.deinit();
    }
    fn finish(self: *State, paths: []const []const u8) !Result {
        const inferred = &self.inferred.?;
        const contract = &inferred.value.contract;
        const evidence = self.loaded.?.data.sources;
        const sources = try self.traversal.sources.addManyAsSlice(self.allocator, evidence.len);

        for (sources, evidence, paths) |*slot, source, path| {
            slot.* = .{ .path = path, .source = source.source };
        }

        const result: Result = .{
            .analysis = .{
                .arena = inferred.arena,
                .value = .{ .ir = contract.program },
                .nominal_types = contract.nominal_types,
                .store_initializers = contract.store_initializers,
                .entry_function = contract.entry_function,
                .public_functions = contract.public_functions,
            },
            .sources = try self.traversal.sources.toOwnedSlice(self.allocator),
            .store_definitions = contract.store_definitions,
            .provider_bindings = contract.provider_bindings,
        };

        self.inferred = null;

        return result;
    }
};

pub fn run(allocator: std.mem.Allocator, options: Options) !?Result {
    const project = options.project;

    var state: State = .{
        .allocator = allocator,
        .options = &options,
        .libraries = .{ .allocator = allocator },
        .traversal = undefined,
    };

    state.traversal = .{
        .io = options.io,
        .allocator = allocator,
        .project = project,
        .cache = options.parse_cache,
        .inputs = options.inputs,
        .libraries = &state.libraries,
        .texts = options.texts,
    };

    defer state.deinit();

    const registration = if (options.inputs) |inputs| inputs.context() else undefined;
    const execution = Inputs.executionAllocator(options.inputs, allocator);
    var stores = try Inputs.StoreHost(rule, initialKnown).init(execution, options.inputs);
    const roots = zx.memory.borrowTextColumn("root", project.package_scopes);

    var input = try rx_exports.initial_rx_preparation(allocator, &.{
        .root = project.root_dir,
        .entry = project.entry,
        .scope_roots = zx.columns.pointer(Paths, &roots),
        .registration = if (options.inputs != null) registration else null,
    });

    while (true) {
        const step = try rule.executeIn(execution, input, &stores, options.io);

        input = step;
        input.waiting = false;

        switch (input.phase) {
            .Documents => {
                state.owner = input.owner.?;
                input.paths = try loadPreparationDocuments(&state, input.root);
            },
            .Types => input.source_columns = preparationTypes(&state),
            .LoadRoot => input.discovered = try loadPreparationRoot(&state, input.path.?, input.bytes.?, input.known.?),
            .Infer => input.valid = try inferPreparedProject(&state),
            .Done => {
                if (input.failure) |failure| return switch (failure) {
                    inline else => |reason| @field(anyerror, @tagName(reason)),
                };

                return try state.finish(input.evidence orelse return null);
            },
            .Start, .ModulePaths, .Roots, .DiscoveredPaths => unreachable,
        }
    }
}

fn loadPreparationDocuments(self: *State, root: []const u8) !?Paths {
    const options = self.options;

    self.loaded = try collection.load(self.allocator, .{
        .io = options.io,
        .root = root,
        .entry = self.owner,
        .writer = options.writer,
        .inputs = options.inputs,
        .project = options.project,
        .parse_cache = options.parse_cache,
        .libraries = &self.libraries,
        .retained_source_allocator = self.allocator,
        .texts = options.texts,
    });

    const modules = if (self.loaded) |*loaded| loaded.data.modules else return null;

    self.module_paths = zx.memory.borrowTextColumn("path", modules);

    return zx.columns.pointer(Paths, @as(*const zx.memory.TextColumn, &self.module_paths));
}

fn preparationTypes(self: *State) SourceColumns {
    const functions = self.loaded.?.data.functions;

    self.function_paths = zx.memory.borrowTextColumn("path", functions);
    self.function_sources = zx.memory.borrowTextColumn("source", functions);
    self.functions = .{ .paths = zx.columns.pointer(Paths, @as(*const zx.memory.TextColumn, &self.function_paths)), .bytes = zx.columns.pointer(Paths, @as(*const zx.memory.TextColumn, &self.function_sources)) };

    return self.functions;
}

fn loadPreparationRoot(self: *State, path: []const u8, source: []const u8, known: Sources.KnownSources) !LoadedRoot {
    const first = self.traversal.sources.items.len;

    _ = try self.traversal.readEntry(path, source, true, known);
    self.discovered_paths = zx.memory.borrowTextColumn("path", self.traversal.sources.items[first + 1 ..]);
    self.loaded_root = .{ .paths = zx.columns.pointer(Paths, @as(*const zx.memory.TextColumn, &self.discovered_paths)), .seen = self.traversal.seen_paths };

    return self.loaded_root;
}

fn inferPreparedProject(self: *State) !bool {
    const options = self.options;
    const loaded = &self.loaded.?.data;
    var project = options.project;

    try std_bundle.ensureLoaded(options.io, &self.libraries, project, self.traversal.sources.items, loaded.modules);

    project.compiled_libraries = self.libraries.libraries.items;

    self.inferred = try analysis.project.infer(self.allocator, .{
        .entry = self.owner,
        .exports = options.exports,
        .modules = loaded.modules,
        .stores = loaded.stores,
        .sources = self.traversal.sources.items,
        .project = project,
        .parse_cache = options.parse_cache,
        .scratch_allocator = std.heap.smp_allocator,
        .unreferenced_sink = options.unreferenced_sink,
    });

    const value = &self.inferred.?.value;

    if (value.* != .diagnostic) return true;

    const issue = value.diagnostic;

    if (std.mem.eql(u8, issue.code, "naming") or std.mem.eql(u8, issue.code, "style")) {
        var matched_src: ?[]const u8 = null;

        for (self.traversal.sources.items) |item| {
            if (std.mem.eql(u8, item.path, issue.path)) {
                matched_src = item.source;

                break;
            }

            const resolved = try std.fs.path.resolve(self.allocator, &.{ project.root_dir, item.path });

            defer self.allocator.free(resolved);

            if (std.mem.eql(u8, resolved, issue.path)) {
                matched_src = item.source;

                break;
            }
        }

        if (matched_src) |src| {
            const cache_path = try std.fs.path.resolve(self.allocator, &.{ project.root_dir, issue.path });

            defer self.allocator.free(cache_path);

            const parsed = try options.parse_cache.getModule(src, cache_path);
            const issues = try parsed.checkAll(self.allocator);

            defer {
                for (issues) |diag| diag.deinit();

                self.allocator.free(issues);
            }

            if (issues.len > 1) {
                for (issues) |diag| {
                    const loc = zx.source.locate(src, diag.span.start);

                    try options.writer.writeAll(try rx_exports.cli_diagnostic(self.allocator, &.{
                        .path = issue.path,
                        .code = @tagName(diag.code),
                        .message = diag.message,
                        .position = .{ .line = loc.line, .column = loc.column },
                        .source = null,
                    }));
                }

                return false;
            }
        }
    }

    try options.writer.writeAll(try rx_exports.cli_diagnostic(self.allocator, &.{
        .path = issue.path, .code = issue.code, .message = issue.message,
        .position = .{ .line = issue.location.line, .column = issue.location.column }, .source = null,
    }));

    return false;
}
