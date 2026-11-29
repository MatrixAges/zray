const std = @import("std");
const compiler = @import("compiler");
const analysis = @import("rx_analysis");
const rx = @import("rx");
const Inputs = @import("watch_inputs").Inputs;
const Text = @import("../../sources/text.zig");
const collection = @import("../collection.zig");
const Sources = @import("../../sources.zig");
const Libraries = @import("../../library/inputs.zig");
const rule = @import("cli_source").prepare_rx_project;
const Inferred = analysis.module.Result;
const host = @import("cli_abi").layouts.@"zig:rx_preparation_host";
const StoreState = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

const StoreHost = struct {
    store_0: *StoreState,
    pub fn commit(self: *StoreHost, pending: anytype) error{}!void {
        if (pending.store_0) |next| self.store_0.* = next;
    }
};

pub const Result = struct { analysis: compiler.AnalysisResult, sources: []const compiler.project.Source, store_definitions: []const analysis.store.Definition };

pub const Options = struct {
    io: std.Io,
    project: compiler.project.Options,
    writer: *std.Io.Writer,
    parse_cache: *compiler.project.ParseCache,
    inputs: ?*Inputs = null,
    exports: []const analysis.project.Export = &.{},
    texts: ?*Text.Cache = null,
};

const State = struct {
    allocator: std.mem.Allocator,
    options: *const Options,
    root: []const u8,
    owner: []const u8,
    libraries: Libraries,
    traversal: Sources.Traversal,
    loaded: ?collection.Result = null,
    functions: host.FunctionSources = undefined,
    loaded_root: host.LoadedRoot = undefined,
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
        };

        self.inferred = null;

        return result;
    }
    fn validatePath(self: *State, path: []const u8, physical_root: []const u8) !void {
        const io = self.options.io;
        const allocator = self.allocator;
        const inputs = self.options.inputs;

        if (inputs) |observed| try observed.add(io, path);

        const real = try std.Io.Dir.cwd().realPathFileAlloc(io, path, allocator);

        defer allocator.free(real);

        const relative = try std.fs.path.relative(allocator, physical_root, null, physical_root, real);

        defer allocator.free(relative);

        if (collection.outside(relative)) return error.RxSourceOutsideProject;
        try @import("../../../package/project.zig").validateWithInputs(io, allocator, path, self.options.project.package_scopes, inputs);
    }
};

pub fn run(allocator: std.mem.Allocator, options: Options) !?Result {
    const project = options.project;
    const root = try std.fs.path.resolve(allocator, &.{project.root_dir});
    const owner = try std.fs.path.relative(allocator, root, null, root, project.entry);

    if (collection.outside(owner)) return error.RxEntryOutsideProject;

    var state: State = .{
        .allocator = allocator,
        .options = &options,
        .root = root,
        .owner = owner,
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

    var known: StoreState = &.{ .paths = &.{}, .index = &.{ .keys = &.{}, .values = &.{}, .buckets = &.{} } };
    var store_host: StoreHost = .{ .store_0 = &known };

    var input: std.meta.Child(rule.Input) = .{
        .phase = .Start,
        .waiting = false,
        .scoped = project.package_scopes.len != 0,
        .root = root,
        .paths = null,
        .physical_root = "",
        .functions = null,
        .index = 0,
        .checked = 0,
        .seen = &.{},
        .discovered = null,
        .path = null,
        .bytes = null,
        .known = null,
        .valid = false,
        .evidence = null,
    };

    while (true) {
        const step = try rule.executeIn(allocator, &input, &store_host, options.io);

        input = step.*;
        input.waiting = false;

        switch (input.phase) {
            .Documents => input.paths = try loadPreparationDocuments(&state),
            .ValidateModule, .ValidateDiscovered => try state.validatePath(input.path.?, input.physical_root),
            .Types => input.functions = try collectPreparationTypes(&state),
            .LoadRoot => input.discovered = try loadPreparationRoot(&state, input.path.?, input.bytes.?, input.known.?, input.physical_root, input.scoped),
            .Libraries => input.valid = try collectPreparationLibraries(&state),
            .Infer => input.valid = try inferPreparedProject(&state),
            .Done => return try state.finish(input.evidence orelse return null),
            .Start, .ModulePaths, .Roots, .DiscoveredPaths => unreachable,
        }
    }
}

fn loadPreparationDocuments(self: *State) !?[]const []const u8 {
    const options = self.options;

    self.loaded = try collection.load(self.allocator, .{
        .io = options.io,
        .root = self.root,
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
    const paths = try self.allocator.alloc([]const u8, modules.len);

    for (modules, paths) |module, *path| path.* = module.path;

    return paths;
}

fn collectPreparationTypes(self: *State) !?*const host.FunctionSources {
    const options = self.options;
    const loaded = &self.loaded.?.data;

    const functions = (try @import("../type_sources.zig").collect(self.allocator, .{
        .io = options.io,
        .project = options.project,
        .modules = loaded.modules,
        .stores = loaded.stores,
        .functions = loaded.functions,
        .writer = options.writer,
        .inputs = options.inputs,
        .texts = options.texts,
    })) orelse return null;

    const paths = try self.allocator.alloc([]const u8, functions.len);
    const rows = try self.allocator.alloc([]const u8, functions.len);

    for (functions, paths, rows) |item, *path, *source| {
        path.* = item.path;
        source.* = item.source;
    }

    self.functions = .{ .paths = paths, .rows = rows };

    return &self.functions;
}

fn loadPreparationRoot(self: *State, path: []const u8, source: []const u8, known: *const host.KnownSources, physical_root: []const u8, scoped: bool) !*const host.LoadedRoot {
    try self.validatePath(path, physical_root);

    const first = self.traversal.sources.items.len;

    _ = try self.traversal.readEntry(path, source, true, known);
    self.loaded_root = .{ .paths = &.{}, .seen = self.traversal.seen_paths };

    if (!scoped) {
        const discovered = self.traversal.sources.items[first + 1 ..];
        const paths = try self.allocator.alloc([]const u8, discovered.len);

        for (discovered, paths) |item, *entry| entry.* = item.path;

        self.loaded_root.paths = paths;
    }

    return &self.loaded_root;
}

fn collectPreparationLibraries(self: *State) !bool {
    const options = self.options;

    return @import("../type_sources.zig").collectCompiled(self.allocator, .{
        .io = options.io,
        .modules = self.loaded.?.data.modules,
        .project = options.project,
        .libraries = &self.libraries,
        .inputs = options.inputs,
        .writer = options.writer,
    });
}

fn inferPreparedProject(self: *State) !bool {
    const options = self.options;
    const loaded = &self.loaded.?.data;
    var project = options.project;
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
    });

    const value = &self.inferred.?.value;

    if (value.* != .diagnostic) return true;

    const issue = value.diagnostic;

    try options.writer.print("{s}:{d}:{d}: {s}: {s}\n", .{ issue.path, issue.location.line, issue.location.column, issue.code, issue.message });

    return false;
}
