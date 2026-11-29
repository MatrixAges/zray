const std = @import("std");
const compiler = @import("compiler");
const analysis = @import("rx_analysis");
const zx = @import("zx");
const rx = @import("rx");
const graph = analysis.project.source_graph;
const Collection = @import("collection.zig").Data;
const Libraries = @import("../library/inputs.zig");
const rule = @import("cli_source").check_store_types;
const StoreImport = @import("cli_abi").native.@"zig:rx_checking_host".StoreImport;
const StoreState = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

const StoreHost = struct {
    store_0: *StoreState,
    pub fn commit(self: *StoreHost, pending: anytype) error{}!void {
        if (pending.store_0) |next| self.store_0.* = next;
    }
};

const State = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    collection: Collection,
    functions: []const rx.TextSource,
    project: compiler.project.Options,
    writer: *std.Io.Writer,
    cache: compiler.project.ParseCache,
    libraries: Libraries,
    sources: []const compiler.project.Source = &.{},
    batches: [][]const compiler.project.Source,
    import_paths: [][]const u8 = &.{},
    paths: compiler.project.source_index.Map = .empty,
    prefetched: compiler.project.ParseCache.Prefetched = .{},
    graph_result: ?graph.Result = null,
    signatures: ?compiler.project.signature_project.Result = null,
    fn deinit(self: *State) void {
        if (self.signatures) |*signatures| signatures.deinit();

        self.prefetched.deinit(self.allocator);

        if (self.graph_result) |*result| result.deinit();

        self.paths.deinit(self.allocator);
        self.allocator.free(self.import_paths);
        for (self.batches) |batch| self.allocator.free(batch);

        self.allocator.free(self.batches);
        self.allocator.free(self.sources);
        self.libraries.deinit();
        self.cache.deinit();
    }
};

pub fn validate(io: std.Io, allocator: std.mem.Allocator, collection: Collection, functions: []const rx.TextSource, project: compiler.project.Options, writer: *std.Io.Writer) !bool {
    if (collection.stores.len == 0) return true;

    const batches = try allocator.alloc([]const compiler.project.Source, functions.len);

    @memset(batches, &.{});

    var state: State = .{
        .io = io,
        .allocator = allocator,
        .collection = collection,
        .functions = functions,
        .batches = batches,
        .project = project,
        .writer = writer,
        .cache = .{ .allocator = allocator },
        .libraries = .{ .allocator = allocator },
    };

    defer state.deinit();

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var visited_value: std.meta.Child(StoreState) = .{ .paths = &.{}, .imports = &.{} };
    var visited: StoreState = &visited_value;
    var host: StoreHost = .{ .store_0 = &visited };

    var input: std.meta.Child(rule.Input) = .{
        .phase = .Start,
        .index = 0,
        .root_count = functions.len,
        .paths = null,
        .valid = false,
    };

    while (true) {
        const step = try rule.execute(&arena, &input, &host);

        input.phase = step.phase;

        switch (step.phase) {
            .ReadRoot => {
                input.index = step.index.?;
                input.paths = try loadStoreCheckRoot(&state, input.index);
            },
            .Graph => input.valid = try buildStoreCheckGraph(&state, step.imports.?),
            .Signatures => input.valid = try analyzeStoreCheckSignatures(&state),
            .Registry => input.valid = try checkStoreRegistry(&state),
            .Done => return step.valid.?,
            .Start => unreachable,
        }
    }
}

fn loadStoreCheckRoot(self: *State, index: u64) ![]const []const u8 {
    const allocator = self.allocator;
    const function = self.functions[@intCast(index)];
    var options = self.project;

    options.entry = try std.fs.path.resolve(allocator, &.{ options.root_dir, function.path });

    allocator.free(self.import_paths);

    self.import_paths = &.{};

    const sources = try @import("../sources.zig").readWithLibraries(self.io, allocator, function.source, options, &self.cache, null, &self.libraries);

    self.batches[@intCast(index)] = sources;

    const paths = try allocator.alloc([]const u8, sources.len);

    for (sources, 0..) |source, row| {
        paths[row] = source.path;
    }

    self.import_paths = paths;

    return paths;
}

fn buildStoreCheckGraph(self: *State, imports: []const StoreImport) !bool {
    const collection = self.collection;
    const sources = try self.allocator.alloc(compiler.project.Source, imports.len);

    for (imports, sources) |selected, *source| {
        source.* = self.batches[@intCast(selected.@"0")][@intCast(selected.@"1")];
    }

    self.sources = sources;
    self.project.compiled_libraries = self.libraries.libraries.items;

    self.graph_result = try graph.build(self.allocator, .{
        .entry = collection.stores[0].path,
        .include_rx_modules = true,
        .modules = collection.modules,
        .stores = collection.stores,
        .sources = self.sources,
        .project = self.project,
        .parse_cache = &self.cache,
        .prefetched = &self.prefetched,
        .registered_paths = &self.paths,
    });

    const value = &self.graph_result.?.value;

    return if (value.* == .diagnostic) try report(self.writer, value.diagnostic) else true;
}

fn analyzeStoreCheckSignatures(self: *State) !bool {
    const allocator = self.allocator;
    const entries = try graph.orderedRows(allocator, &self.graph_result.?.value.graph, .zx);

    defer allocator.free(entries);

    self.signatures = try compiler.project.analyzePrefetchedSignatures(allocator, self.prefetched, entries, self.project, &self.paths);

    self.prefetched.deinit(allocator);

    const result = &self.signatures.?.value;

    if (result.* != .diagnostic) return true;

    const issue = result.diagnostic;
    const source = if (issue.source_index) |index| self.sources[index] else null;
    const location: zx.source.Location = if (source) |value| zx.source.locate(value.source, issue.span.start) else .{ .line = 1, .column = 1 };
    const path = if (source) |value| value.path else self.collection.stores[0].path;

    try self.writer.print("{s}:{d}:{d}: {t}: {s}\n", .{ path, location.line, location.column, issue.code, issue.message });

    return false;
}

fn checkStoreRegistry(self: *State) !bool {
    const signatures = &self.signatures.?.value.data;
    const closure = &self.graph_result.?.value.graph;
    var context = self.project.context;
    context.types = signatures.types;
    context.nominal_types = signatures.nominal_types;
    context.native_modules = signatures.native_modules;
    const indexed = try graph.Signatures.init(self.allocator, closure.*, signatures.modules, &self.paths);
    const edges = closure.modules.items(.dependencies)[closure.sources.rx_end..];
    const registry = try analysis.store.registry.loadSignatures(self.allocator, self.collection.stores, context, edges, indexed);

    return if (registry == .diagnostic) try report(self.writer, registry.diagnostic) else true;
}

fn report(writer: *std.Io.Writer, issue: anytype) !bool {
    try writer.print("{s}:{d}:{d}: {s}: {s}\n", .{ issue.path, issue.location.line, issue.location.column, issue.code, issue.message });

    return false;
}
