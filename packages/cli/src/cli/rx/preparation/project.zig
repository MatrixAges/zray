const std = @import("std");
const compiler = @import("compiler");
const analysis = @import("rx_analysis");
const rx = @import("rx");
const Inputs = @import("watch_inputs").Inputs;
const Text = @import("../../sources/text.zig");
const collection = @import("../collection.zig");
const Sources = @import("../../sources.zig");
const Libraries = @import("../../library/inputs.zig");
const effects = @import("../../sources/effects.zig");
const Error = effects.Error;
const rule = @import("cli_source").prepare_rx_project;
const Inferred = analysis.module.Result;
const memory = @import("zx").memory;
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
    failure: effects.Failure = .{},
    loaded: ?collection.Result = null,
    physical_root: ?[]const u8 = null,
    functions: host.FunctionSources = undefined,
    loaded_root: host.LoadedRoot = undefined,
    inferred: ?Inferred = null,
    evidence_paths: memory.TextColumn = undefined,
    fn get(handle: *const anyopaque) *State {
        return effects.state(State, handle);
    }
    fn deinit(self: *State) void {
        if (self.inferred) |*result| result.deinit();

        self.traversal.deinit();

        if (self.physical_root) |path| self.allocator.free(path);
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
    fn validatePath(self: *State, path: []const u8) !void {
        const io = self.options.io;
        const allocator = self.allocator;
        const inputs = self.options.inputs;

        if (inputs) |observed| try observed.add(io, path);

        const real = try std.Io.Dir.cwd().realPathFileAlloc(io, path, allocator);

        defer allocator.free(real);

        const root = self.physical_root.?;
        const relative = try std.fs.path.relative(allocator, root, null, root, real);

        defer allocator.free(relative);

        if (collection.outside(relative)) return error.RxSourceOutsideProject;
        try @import("../../../package/source.zig").validateWithInputs(io, allocator, path, self.options.project.package_scopes, inputs);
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

    const reference = &state;

    const request: std.meta.Child(rule.Input) = .{
        .preparation = @ptrCast(&reference),
        .scoped = project.package_scopes.len != 0,
        .root = root,
        .evidence_paths = @ptrCast(&state.evidence_paths),
    };

    defer state.deinit();

    var known: StoreState = &.{ .paths = &.{}, .index = &.{ .keys = &.{}, .values = &.{}, .buckets = &.{} } };
    var store_host: StoreHost = .{ .store_0 = &known };
    const paths = rule.executeIn(allocator, &request, &store_host) catch |err| return state.failure.unwrap(err);

    return try state.finish(paths orelse return null);
}

pub fn loadPreparationDocuments(handle: *const anyopaque) Error!bool {
    const self = State.get(handle);
    const options = self.options;

    self.loaded = collection.load(self.allocator, .{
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
    }) catch |err| return self.failure.save(err);

    return self.loaded != null;
}

pub fn preparePhysicalRoot(handle: *const anyopaque) Error![]const []const u8 {
    const self = State.get(handle);

    self.physical_root = std.Io.Dir.cwd().realPathFileAlloc(self.options.io, self.root, self.allocator) catch |err| return self.failure.save(err);
    const modules = self.loaded.?.data.modules;
    const paths = self.allocator.alloc([]const u8, modules.len) catch |err| return self.failure.save(err);

    for (modules, paths) |module, *path| path.* = module.path;

    return paths;
}

pub fn validatePreparedPath(handle: *const anyopaque, path: []const u8) Error!void {
    const self = State.get(handle);

    self.validatePath(path) catch |err| return self.failure.save(err);
}

pub fn collectPreparationTypes(handle: *const anyopaque) Error!?*const host.FunctionSources {
    const self = State.get(handle);
    const options = self.options;
    const loaded = &self.loaded.?.data;

    const functions = (@import("../type_sources.zig").collect(self.allocator, .{
        .io = options.io,
        .project = options.project,
        .modules = loaded.modules,
        .stores = loaded.stores,
        .functions = loaded.functions,
        .writer = options.writer,
        .inputs = options.inputs,
        .texts = options.texts,
    }) catch |err| return self.failure.save(err)) orelse return null;

    const paths = self.allocator.alloc([]const u8, functions.len) catch |err| return self.failure.save(err);
    const rows = self.allocator.alloc([]const u8, functions.len) catch |err| return self.failure.save(err);

    for (functions, paths, rows) |item, *path, *source| {
        path.* = item.path;
        source.* = item.source;
    }

    self.functions = .{ .paths = paths, .rows = rows };

    return &self.functions;
}

pub fn loadPreparationRoot(handle: *const anyopaque, path: []const u8, source: []const u8, known: *const host.KnownSources, scoped: bool) Error!*const host.LoadedRoot {
    const self = State.get(handle);

    self.validatePath(path) catch |err| return self.failure.save(err);

    const first = self.traversal.sources.items.len;

    _ = self.traversal.readEntry(path, source, true, known) catch |err| return self.failure.save(err);
    self.loaded_root = .{ .paths = &.{}, .seen = self.traversal.seen_paths };

    if (!scoped) {
        const discovered = self.traversal.sources.items[first + 1 ..];
        const paths = self.allocator.alloc([]const u8, discovered.len) catch |err| return self.failure.save(err);

        for (discovered, paths) |item, *entry| entry.* = item.path;

        self.loaded_root.paths = paths;
    }

    return &self.loaded_root;
}

pub fn collectPreparationLibraries(handle: *const anyopaque) Error!bool {
    const self = State.get(handle);
    const options = self.options;

    return @import("references.zig").collectCompiled(self.allocator, .{
        .io = options.io,
        .modules = self.loaded.?.data.modules,
        .project = options.project,
        .libraries = &self.libraries,
        .inputs = options.inputs,
        .writer = options.writer,
    }) catch |err| return self.failure.save(err);
}

pub fn inferPreparedProject(handle: *const anyopaque) Error!?u64 {
    const self = State.get(handle);
    const options = self.options;
    const loaded = &self.loaded.?.data;
    var project = options.project;
    project.compiled_libraries = self.libraries.libraries.items;

    self.inferred = analysis.project.infer(self.allocator, .{
        .entry = self.owner,
        .exports = options.exports,
        .modules = loaded.modules,
        .stores = loaded.stores,
        .sources = self.traversal.sources.items,
        .project = project,
        .parse_cache = options.parse_cache,
        .scratch_allocator = std.heap.smp_allocator,
    }) catch |err| return self.failure.save(err);

    const value = &self.inferred.?.value;

    if (value.* != .diagnostic) {
        self.evidence_paths = memory.borrowTextColumn("path", loaded.sources);

        return loaded.sources.len;
    }

    const issue = value.diagnostic;

    options.writer.print("{s}:{d}:{d}: {s}: {s}\n", .{ issue.path, issue.location.line, issue.location.column, issue.code, issue.message }) catch |err| return self.failure.save(err);

    return null;
}
