const std = @import("std");
const compiler = @import("compiler");
const store = @import("rx_analysis").store;
const Loaded = @import("../project.zig").Loaded;
const Inputs = @import("watch_inputs").Inputs;
const memory = @import("zx").memory;
const workflow = @import("cli_source").library_analyze;
const Export = @import("../../package/manifest/model.zig").Export;
const Text = @import("../sources/text.zig");
const Libraries = @import("inputs.zig");
const abi = @import("cli_abi").layouts.@"zig:library_workflow_host";
const constants = @import("cli_source").library_publication_constants.@"zx.constants";
const rules = @import("cli_source");
const zx = @import("zx");
const LinkInput = std.meta.Child(rules.library_link.Input);
const LinkRow = std.meta.Child(std.meta.Elem(@FieldType(LinkInput, "modules")));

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
        var scratch = std.heap.ArenaAllocator.init(allocator);

        defer scratch.deinit();

        const temporary = scratch.allocator();
        const rows = if (self.compiled == null) try linkRows(temporary, self.modules) else &.{};

        const selection = rules.library_link.executeIn(temporary, &.{
            .has_compiled = self.compiled != null,
            .modules = rows,
        }) catch |err| switch (@as(anyerror, err)) {
            error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => return err,
        };

        switch (selection.status) {
            .Reuse => {
                const compiled = self.compiled.?;

                self.compiled = null;

                return compiled;
            },
            .Invalid => return error.InvalidAnalysis,
            .Ready => {},
        }

        const inputs = try temporary.alloc(compiler.library.Input, self.modules.len);

        for (self.modules, selection.initializers, inputs) |*module, selected, *input| {
            const Initializer = std.meta.Elem(@FieldType(compiler.library.Input, "borrowed_initializers"));
            const initializers = try temporary.alloc(Initializer, selected.len);

            for (selected, initializers) |item, *value| {
                const definition = &module.store_definitions[@intCast(item.definition)];
                const object = &definition.objects[@intCast(item.object)];
                value.* = .{ .identity = object.identity, .schema_version = definition.version, .program = &object.initial };
            }

            input.* = .{ .name = module.name, .analysis = &module.analysis, .borrowed_initializers = initializers };
        }

        return compiler.library.link(allocator, inputs);
    }
    pub fn collectSources(self: *const Result, allocator: std.mem.Allocator) !std.ArrayList(compiler.project.Source) {
        const modules = self.modules;
        var scratch = std.heap.ArenaAllocator.init(allocator);

        defer scratch.deinit();

        const temporary = scratch.allocator();
        const counts = try temporary.alloc(u64, modules.len);

        for (modules, counts) |module, *count| count.* = module.sources.len;

        const layout = rules.library_sources.executeValue(temporary, counts) catch |err| switch (@as(anyerror, err)) {
            error.Overflow => return error.OutOfMemory,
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

const BorrowedSelection = struct {
    const Selection = std.meta.Child(std.meta.Child(@FieldType(LinkRow, "stores")));
    const Members = std.meta.Child(@FieldType(Selection, "members"));
    const Bindings = std.meta.Child(@FieldType(Members, "bindings"));
    row: LinkRow,
    selection: Selection,
    members: Members,
    bindings: Bindings,
    exported: compiler.project.FunctionImport.Readable,
    identities: memory.ListColumn,
    fn init(self: *BorrowedSelection, module: *const Module) void {
        self.row = .{ .valid = module.analysis.value == .ir, .stores = null };

        if (!self.row.valid or module.store_definitions.len == 0) return;

        const program = &module.analysis.value.ir;
        const exports = module.analysis.public_functions;

        if (program.stores.count() == 0 and exports.len == 0) return;

        self.exported = .borrowRows(exports);
        self.identities = memory.borrowListPath([]const u8, &.{"objects"}, &.{"identity"}, module.store_definitions);
        self.bindings = self.exported.view(Bindings);

        self.members = .{
            .bindings = &self.bindings,
            .stores = zx.columns.slice(@FieldType(Members, "stores"), program.functions.stores),
        };

        self.selection = .{
            .entry = program.stores.paths,
            .members = &self.members,
            .identities = @ptrCast(&self.identities),
            .count = module.store_definitions.len,
        };

        self.row.stores = &self.selection;
    }
};

fn linkRows(allocator: std.mem.Allocator, modules: []const Module) !@FieldType(LinkInput, "modules") {
    const storage = try allocator.alloc(BorrowedSelection, modules.len);
    const rows = try allocator.alloc(*const LinkRow, modules.len);

    for (modules, storage, rows) |*module, *borrowed, *row| {
        borrowed.init(module);

        row.* = &borrowed.row;
    }

    return rows;
}

pub const Options = struct {
    io: std.Io,
    backing: std.mem.Allocator,
    loaded: Loaded,
    writer: *std.Io.Writer,
    inputs: ?*Inputs = null,
    parse_cache: ?*compiler.project.ParseCache = null,
    preserve_zig_entry: bool = false,
};

pub fn run(allocator: std.mem.Allocator, options: Options) !?Result {
    var analysis: State = .{ .allocator = allocator, .options = &options };
    const exports = options.loaded.config.exports;
    const names = memory.borrowTextColumn("path", exports);
    const modules = memory.borrowReadColumn(?[]const u8, "module", exports);
    const sources = memory.borrowTextColumn("source", exports);
    var invocation = std.heap.ArenaAllocator.init(options.backing);

    defer invocation.deinit();
    defer analysis.deinit();

    var input: std.meta.Child(workflow.Input) = .{
        .phase = .Start,
        .index = 0,
        .entry = null,
        .inference = null,
        .has_rx = false,
        .export_count = exports.len,
        .exports = &.{
            .root = options.loaded.project.root_dir,
            .names = @ptrCast(&names),
            .sources = @ptrCast(&sources),
        },
        .compiled = if (options.loaded.config.library != null) &.{
            .source = &.{ .count = exports.len, .names = @ptrCast(&names), .modules = @ptrCast(&modules) },
            .preserve_legacy = options.preserve_zig_entry,
        } else null,
    };

    while (true) {
        const step = try workflow.executeIn(invocation.allocator(), &input);

        input.phase = step.phase;

        if (step.index) |index| input.index = index;
        if (step.entry) |entry| input.entry = entry;

        input.inference = null;

        switch (step.phase) {
            .Compiled => try loadCompiledLibrary(&analysis, step.compiled.?),
            .Begin => try beginLibraryAnalysis(&analysis),
            .Discover => input.has_rx = try readLibraryDependencies(&analysis, input.entry.?.path),
            .InferRx => {
                const entry = input.entry.?;

                input.inference = try inferLibraryRx(&analysis, input.index, entry.name, entry.path);
            },
            .InferZx => input.inference = try inferLibraryZx(&analysis, input.index, input.entry.?.name),
            .Done => {
                const result = step.result.?;

                if (result.issue) |issue| {
                    try options.writer.print("{s}:{d}:{d}: {s}: {s}\n", .{ issue.path, issue.line, issue.column, issue.code, issue.message });
                }

                return switch (result.outcome) {
                    .Ready => analysis.take(),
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
    texts: ?Text.Cache = null,
    active: ?compiler.project.Options = null,
    detected: []const compiler.project.Source = &.{},
    fn deinit(self: *State) void {
        if (self.texts) |*texts| texts.deinit();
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

    fn exports(self: *const State) []const Export {
        return self.options.loaded.config.exports;
    }
};

fn loadCompiledLibrary(self: *State, selected: *const abi.CompiledSelection) anyerror!void {
    self.result = try loadCompiled(self.allocator, self.options.*, selected);
}

fn beginLibraryAnalysis(self: *State) anyerror!void {
    const allocator = self.allocator;
    const arena = try allocator.create(std.heap.ArenaAllocator);
    arena.* = .init(allocator);
    self.result = .{ .arena = arena, .modules = &.{} };

    const owned = arena.allocator();

    self.result.?.modules = try owned.alloc(Module, self.exports().len);

    self.cache = self.options.parse_cache orelse local: {
        const cache = try owned.create(compiler.project.ParseCache);
        cache.* = .{ .allocator = allocator, .keeps_replaced = true };
        self.result.?.parse_cache = cache;

        break :local cache;
    };

    self.libraries = .{ .allocator = owned };
    self.texts = .{ .allocator = owned };
}

fn readLibraryDependencies(self: *State, path: []const u8) anyerror!bool {
    var project = self.options.loaded.project;
    project.entry = try self.memory().dupe(u8, path);

    const options = self.options;
    const stored = try @import("../sources.zig").readLibrary(options.io, self.memory(), project, self.cache, options.inputs, &self.libraries.?, &self.texts.?);

    project.compiled_libraries = self.libraries.?.libraries.items;
    self.active = project;
    self.detected = stored.sources;

    return stored.has_rx;
}

fn inferLibraryRx(self: *State, row: u64, name: []const u8, path: []const u8) anyerror!*const abi.Inference {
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
    })) orelse return &.{ .valid = false, .issue = null };

    return append(self, row, .{
        .name = name,
        .analysis = prepared.analysis,
        .sources = prepared.sources,
        .store_definitions = prepared.store_definitions,
    });
}

fn inferLibraryZx(self: *State, row: u64, name: []const u8) anyerror!*const abi.Inference {
    const inferred = try compiler.analyzeProjectWithCache(self.memory(), self.detected, self.active.?, self.cache);

    self.active = null;

    return append(self, row, .{ .name = name, .analysis = inferred, .sources = self.detected });
}

fn append(self: *State, row: u64, value: Module) !*const abi.Inference {
    const module = &self.result.?.modules[@intCast(row)];
    const allocator = self.memory();

    module.* = value;
    self.count += 1;
    module.name = try allocator.dupe(u8, value.name);

    if (module.analysis.value != .diagnostic) return &.{ .valid = true, .issue = null };

    const issue = module.analysis.value.diagnostic;
    const source = module.sources[issue.source_index orelse 0];
    const location = zx.source.locate(source.original orelse source.source, issue.span.start);
    const diagnostic = try allocator.create(abi.AnalysisIssue);
    const outcome = try allocator.create(abi.Inference);

    diagnostic.* = .{
        .path = source.path,
        .line = location.line,
        .column = location.column,
        .code = @tagName(issue.code),
        .message = issue.message,
    };

    outcome.* = .{ .valid = false, .issue = diagnostic };

    return outcome;
}

fn loadCompiled(allocator: std.mem.Allocator, options: Options, selected: *const abi.CompiledSelection) !Result {
    const arena = try allocator.create(std.heap.ArenaAllocator);
    arena.* = std.heap.ArenaAllocator.init(allocator);

    errdefer {
        arena.deinit();
        allocator.destroy(arena);
    }

    const owned = arena.allocator();
    const project = options.loaded.project;
    const config = options.loaded.config;
    const path = try std.fs.path.resolve(owned, &.{ project.root_dir, config.library.? });

    var decoded = try Libraries.openArtifact(options.backing, .{
        .io = options.io,
        .path = path,
        .scopes = project.package_scopes,
        .inputs = options.inputs,
    });

    defer decoded.deinit();

    if (!selected.valid) return error.InvalidCompiledExport;

    const exports = try owned.alloc(compiler.library.PublicReference, selected.references.len);

    for (selected.references, exports) |item, *slot| {
        slot.* = .{ .name = item.name, .module = item.module };
    }

    const legacy_single = selected.legacy and try legacySingle(owned, options);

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

fn legacySingle(allocator: std.mem.Allocator, options: Options) !bool {
    const path = try std.fs.path.resolve(allocator, &.{ options.loaded.project.root_dir, constants.inventory_name });

    if (options.inputs) |inputs| try inputs.add(options.io, path);

    @import("../../package/project.zig").validateWithInputs(options.io, allocator, path, options.loaded.project.package_scopes, options.inputs) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };

    const bytes = std.Io.Dir.cwd().readFileAlloc(options.io, path, options.backing, .limited(constants.inventory_limit)) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };

    defer options.backing.free(bytes);

    if (options.inputs) |inputs| try inputs.record(options.io, path, bytes);

    const Metadata = struct { public_modules: []const struct { name: []const u8, path: []const u8 } = &.{} };
    var scratch = std.heap.ArenaAllocator.init(options.backing);

    defer scratch.deinit();

    const metadata = try std.json.parseFromSliceLeaky(Metadata, scratch.allocator(), bytes, .{ .ignore_unknown_fields = true });
    const modules = metadata.public_modules;
    const layout = @import("cli_source").library_legacy_output;
    const Legacy = std.meta.Child(layout.Input);

    const facade: Legacy = .{
        .count = modules.len,
        .name = if (modules.len == 0) null else modules[0].name,
        .path = if (modules.len == 0) null else modules[0].path,
        .form = .Facade,
    };

    var fixed = std.heap.FixedBufferAllocator.init(&.{});

    return zx.columns.invoke(layout.executeValue, fixed.allocator(), &facade) catch unreachable;
}
