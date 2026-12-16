const std = @import("std");
const compiler = @import("compiler");
const analysis = @import("rx_analysis");
const zx = @import("zx");
const graph = analysis.project.source_graph;
const Collection = @import("collection.zig").Data;
const Libraries = @import("../library/inputs.zig");
const rules = @import("cli_source");
const rule = zx.facade.Operation(rules.rx_check_ops, "CheckStoreTypes", "check_store_types");
const initial = rules.rx_exports.initial_store_type_check;
const Param = @typeInfo(@TypeOf(initial)).@"fn".param_types[1].?;
const Request = zx.facade.DerefOne(Param);
const Column = @FieldType(Request, "paths");

const State = struct {
    allocator: std.mem.Allocator,
    collection: Collection,
    project: compiler.project.Options,
    writer: *std.Io.Writer,
    cache: compiler.project.ParseCache,
    libraries: Libraries,
    traversal: @import("../sources.zig").Traversal = undefined,
    sources: []const compiler.project.Source = &.{},
    paths: compiler.project.source_index.Map = .empty,
    prefetched: compiler.project.ParseCache.Prefetched = .{},
    graph_result: ?graph.Result = null,
    signatures: ?compiler.project.signature_project.Result = null,
    fn deinit(self: *State) void {
        if (self.signatures) |*signatures| signatures.deinit();

        self.prefetched.deinit(self.allocator);

        if (self.graph_result) |*result| result.deinit();

        self.paths.deinit(self.allocator);
        self.traversal.deinit();
        self.libraries.deinit();
        self.cache.deinit();
    }
};

pub fn validate(io: std.Io, allocator: std.mem.Allocator, collection: Collection, project: compiler.project.Options, writer: *std.Io.Writer) !bool {
    if (collection.stores.len == 0) return true;

    var state: State = .{
        .allocator = allocator,
        .collection = collection,
        .project = project,
        .writer = writer,
        .cache = .{ .allocator = allocator },
        .libraries = .{ .allocator = allocator },
    };

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();
    defer state.deinit();

    const temporary = arena.allocator();

    state.traversal = .{ .io = io, .allocator = temporary, .project = project, .cache = &state.cache, .inputs = null, .libraries = &state.libraries };

    const paths = zx.memory.borrowTextColumn("path", collection.functions);
    const sources = zx.memory.borrowTextColumn("source", collection.functions);

    const request: Request = .{
        .root = project.root_dir,
        .paths = zx.columns.pointer(Column, &paths),
        .sources = zx.columns.pointer(Column, &sources),
    };

    var input = try initial(temporary, zx.facade.ref(Param, &request));

    while (true) {
        input = try rule.executeIn(temporary, input);

        switch (input.phase) {
            .ReadRoot => {
                _ = try state.traversal.readEntry(input.path.?, input.source.?, true, null);
                input.seen = state.traversal.seen_paths;
            },
            .Graph => input.valid = try buildStoreCheckGraph(&state),
            .Signatures => input.valid = try analyzeStoreCheckSignatures(&state),
            .Registry => input.valid = try checkStoreRegistry(&state),
            .Done => return input.valid,
            .Start, .FindRoot => unreachable,
        }
    }
}

fn buildStoreCheckGraph(self: *State) !bool {
    const collection = self.collection;

    self.sources = self.traversal.sources.items;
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
