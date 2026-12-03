const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Validate = @import("../ir/validate.zig");
pub const ParseCache = @import("parse_cache.zig");
pub const SemanticCache = @import("semantic_cache.zig");
pub const artifact = @import("artifact.zig");
pub const FunctionImport = @import("function_import.zig");
const Signature = @import("source_signature.zig");
pub const public_exports = @import("public_exports.zig");
const Analysis = @import("../analysis/analyze.zig");
const TypeHashIndex = @import("../analysis/types/hash_index.zig");
const NominalOrigins = @import("nominal_origins.zig");
const ModuleRecord = @import("module_record.zig");
const CachePublication = SemanticCache.Publication;
const CompiledContext = @import("semantic_cache/compiled_context.zig");
const Loading = @import("project/load/host.zig");
const Target = @import("project/target/host.zig");
const target_registry = @import("project/target/registry.zig");
pub const signature_project = @import("source_signature.zig").Project;
pub const import_binding = @import("binding.zig");

pub const import_view = struct {
    pub fn get(header: anytype, index: usize) View(@TypeOf(header)) {
        const item = header.importAt(index);

        return .{ .header = header, .index = index, .kind = item.kind, .exported = item.exported, .wildcard = item.wildcard, .path = item.path, .span = item.span };
    }

    fn View(comptime Header: type) type {
        return struct {
            const Self = @This();

            header: Header,
            index: usize,
            kind: @FieldType(zx.ast.Import, "kind"),
            exported: bool,
            wildcard: bool,
            path: []const u8,
            span: zx.Span,
            pub fn sourceAt(self: Self, index: usize) zx.ast.Name {
                return self.header.importSourceAt(self.index, index);
            }
            pub fn nameCount(self: Self) usize {
                return self.header.importNameCount(self.index);
            }
            pub fn nameAt(self: Self, index: usize) zx.ast.Name {
                return self.header.importNameAt(self.index, index);
            }
        };
    }
};

pub const source_index = @import("source_index.zig");
pub const module_path = Target.Paths;
pub const Resource = struct { path: []const u8, source: []const u8 };
pub const Source = struct { path: []const u8, source: []const u8, templates: []const Resource = &.{}, original: ?[]const u8 = null, template_origins: []const @import("../frontend/resources/root.zig").Origin = &.{} };
pub const resources = @import("../frontend/resources/root.zig");
pub const prepareSources = resources.prepareSources;
pub const compiled = @import("compiled.zig");
pub const External = @import("interface.zig").External;
pub const standard = @import("standard_interfaces").modules;
pub const NativeInterface = @import("interface.zig").Native;
pub const package_scope = @import("package_scope.zig");
pub const Package = package_scope.Package;
pub const PackageScope = package_scope.Scope;
pub const specifier = @import("project/target/host.zig").Specifier;

pub const Options = struct {
    source_index: ?*const source_index.Map = null,
    native_interfaces: []const NativeInterface = &.{},
    internal_modules: []const NativeInterface = &.{},
    externals: []const External = &.{},
    packages: []const Package = &.{},
    package_scopes: []const PackageScope = &.{},
    compiled_libraries: []const compiled.Library = &.{},
    entry: []const u8,
    root_dir: []const u8 = ".",
    scratch_allocator: ?std.mem.Allocator = null,
    context: Analysis.Context = .{},
    pub fn internalModule(self: *const Options, name: []const u8) ?*const NativeInterface {
        if (self.internal_modules.len == 0) return null;

        const selected = target_registry.select(self.internal_modules, "module", name, false).first orelse return null;

        return &self.internal_modules[selected];
    }

    pub fn jsonStringify(self: Options, writer: anytype) !void {
        try writer.beginObject();

        inline for (@typeInfo(Options).@"struct".field_names) |name| {
            if (comptime !std.mem.eql(u8, name, "source_index") and !std.mem.eql(u8, name, "internal_modules") and !std.mem.eql(u8, name, "scratch_allocator")) {
                try writer.objectField(name);
                try writer.write(@field(self, name));
            }
        }

        try writer.endObject();
    }
};

pub const SourceStoreInitializer = struct {
    identity: []const u8,
    schema_version: u32,
    program: ir.Program,
    /// The source definition owns the program for the duration of linking or emission.
    pub const Borrowed = struct {
        identity: []const u8,
        schema_version: u32,
        program: *const ir.Program,
    };
    pub fn borrow(self: *const SourceStoreInitializer) Borrowed {
        return .{ .identity = self.identity, .schema_version = self.schema_version, .program = &self.program };
    }
};

pub const Unit = struct {
    path: []const u8,
    signature: ?@import("source_signature.zig").Result = null,
    signature_aliases: []const ir.Export = &.{},
    signature_imports: []const FunctionImport = &.{},
    signature_reexports: []const FunctionImport = &.{},
    signature_constant_imports: []const ir.Constant = &.{},
    function: ?ir.FunctionId = null,
    exports: []const ir.Export = &.{},
    constants: []const ir.Constant = &.{},
    members: []const FunctionImport = &.{},
};

pub const NativeUnit = struct { exports: []const ir.Export, members: []const FunctionImport };
pub const Imported = struct { exports: []const ir.Export, constant_exports: []const ir.Constant = &.{}, members: []const FunctionImport = &.{}, default_member: ?FunctionImport = null, signatures: []const Signature.Member = &.{} };
pub const ImportTarget = Target.Target;

pub const LoadFrame = struct {
    index: usize,
    parsed: ParseCache.Version,
    scope: ?Target.Scope = null,
    suspended_import: u64 = 0,
    aliases: std.ArrayList(ir.Export) = .empty,
    imported_names: @import("project/load/host.zig").ImportIndex = .{},
    imports: std.ArrayList(FunctionImport) = .empty,
    constant_imports: std.ArrayList(ir.Constant) = .empty,
    dependencies: std.ArrayList(ModuleRecord.Import) = .empty,
    export_aliases: std.ArrayList(ir.Export) = .empty,
    export_constants: std.ArrayList(ir.Constant) = .empty,
    export_functions: std.ArrayList(FunctionImport) = .empty,
    signature_members: std.ArrayList(Signature.Member) = .empty,
    pub fn packageScope(self: *LoadFrame, scopes: []const PackageScope, path: []const u8) Target.Scope {
        if (self.scope) |scope| return scope;

        const scope = Target.Scope.init(scopes, path);

        self.scope = scope;

        return scope;
    }
    pub fn deinitScratch(self: *LoadFrame, allocator: std.mem.Allocator) void {
        self.imported_names.deinit(allocator);
        self.signature_members.deinit(allocator);
    }
};

pub const Project = struct {
    arena: *std.heap.ArenaAllocator,
    allocator: std.mem.Allocator,
    scratch_allocator: ?std.mem.Allocator = null,
    binding_scratch: std.heap.ArenaAllocator,
    sources: []const Source,
    parse_cache: *ParseCache,
    prefetched: ?ParseCache.Prefetched = null,
    semantic_cache: ?*SemanticCache = null,
    restored_payloads: ?*zx.Arena = null,
    load_frames: std.ArrayList(LoadFrame) = .empty,
    entry_program: ?ir.Program = null,
    cache_context: CachePublication.Digests = .{},
    compiled_cache_digest: ?[32]u8 = null,
    cache_records: std.ArrayList(usize) = .empty,
    cache_root: ?usize = null,
    units: []Unit,
    load_states: []Loading.State,
    /// Each unit path to the first unit with it.
    unit_indices: source_index.Map = .empty,
    options: Options,
    reporter: *zx.Reporter,
    types: ir.TypeStorage = .{},
    type_index: TypeHashIndex = .{},
    nominal_origins: NominalOrigins,
    modules: std.ArrayList(ModuleRecord) = .empty,
    functions: ir.FunctionStorage = .{},
    verified: Validate.Verified = .{},
    native_modules: ir.NativeModuleStorage = .{},
    native_units: std.StringHashMapUnmanaged(NativeUnit) = .empty,
    store_initializers: std.ArrayList(compiled.StoreInitializer) = .empty,
    compiled_units: compiled.imports.Cache = .empty,
    current_source: usize = 0,
    pub fn bindingAllocator(self: *Project) std.mem.Allocator {
        _ = self.binding_scratch.reset(.retain_capacity);

        return self.binding_scratch.allocator();
    }

    pub fn scratch(self: *const Project) std.mem.Allocator {
        return self.scratch_allocator orelse self.arena.child_allocator;
    }
    pub fn loadFrames(self: *Project, index: usize, comptime phase: Loading.Phase) zx.Error!void {
        return Loading.Walk.run(self, index, phase);
    }
    fn deinitScratch(self: *Project) void {
        const allocator = self.scratch();

        self.unit_indices.deinit(allocator);
        self.type_index.deinit(allocator);
        for (self.load_frames.items) |*frame| frame.deinitScratch(allocator);

        self.load_frames.deinit(allocator);
        self.cache_records.deinit(allocator);
        self.binding_scratch.deinit();
    }
    pub fn pushFrame(self: *Project, index: usize) zx.Error!void {
        const unit = &self.units[index];
        const frames = &self.load_frames;
        self.current_source = index;

        const parsed = if (self.prefetched) |batch| borrowed: {
            self.parse_cache.reused += 1;

            break :borrowed batch.at(index);
        } else try self.parse_cache.getModuleVersion(self.sources[index].source, unit.path);

        if (parsed.result.diagnostic()) |diagnostic| {
            var issue = try diagnostic.clone(self.allocator);

            issue.message_allocator = null;
            self.reporter.diagnostic = issue;

            return error.InvalidSource;
        }

        try frames.append(self.scratch(), .{ .index = index, .parsed = parsed });
    }
    pub fn dependencyCycle(self: *Project) zx.Error {
        return self.reporter.fail(.module, .{ .start = 0, .end = 0 }, "ZX module imports must be acyclic, including unused imports");
    }
    pub fn dependencyDepth(self: *Project) zx.Error {
        return self.reporter.fail(.module, .{ .start = 0, .end = 0 }, "module dependency depth exceeds 256");
    }
    pub fn finishSignature(self: *Project, frame: *LoadFrame, input: anytype) zx.Error!void {
        const unit = &self.units[frame.index];

        var types = @import("../analysis/types.zig"){
            .allocator = self.allocator,
            .scratch = self.scratch(),
            .reporter = self.reporter,
            .declarations = &.{},
            .aliases = frame.aliases.items,
            .shared = .{ .origins = &self.nominal_origins, .origin = .{ .source = unit.path } },
            .items = self.types,
            .construction_index = self.type_index,
            .index_allocator = self.scratch(),
            .native_modules = self.native_modules.view(),
        };

        self.types = .{};
        self.type_index = .{};

        defer {
            self.types = types.items;
            self.type_index = types.construction_index;
        }

        unit.signature = try Signature.resolveParsed(&types, input, frame.constant_imports.items);

        {
            try Signature.publish(self, frame, &unit.signature.?);
        }

        unit.signature_aliases = frame.aliases.items;
        unit.signature_imports = frame.imports.items;
        unit.signature_reexports = frame.export_functions.items;
        unit.signature_constant_imports = frame.constant_imports.items;
    }

    pub fn importedSource(unit: *const Unit, phase: Loading.Phase) Imported {
        if (phase == .signature) {
            const signature = &unit.signature.?;

            return .{ .exports = signature.exports, .constant_exports = signature.constant_exports, .signatures = signature.members };
        }

        return .{ .exports = unit.exports, .constant_exports = unit.constants, .members = unit.members };
    }
    pub fn rememberImport(self: *Project, frame: *LoadFrame, item: anytype, target: ModuleRecord.Target.Wire, identity: ?[]const u8) std.mem.Allocator.Error!void {
        const dependency = try ModuleRecord.copyImport(self.allocator, item, target, identity);

        try frame.dependencies.append(self.allocator, dependency);
    }
    pub fn cacheContextDigest(self: *const Project, base: [32]u8) ?[32]u8 {
        return CompiledContext.combine(base, self.compiled_cache_digest orelse return null);
    }
    pub fn finishInput(self: *Project, frame: *LoadFrame, input: anytype) zx.Error!void {
        return @import("project/execution/body.zig").run(self, frame, input);
    }
    pub fn loadCompiled(self: *Project, from: []const u8, target: compiled.Target, span: zx.Span) zx.Error!Imported {
        const exported = compiled.imports.load(self.allocator, &self.options, target, .{
            .types = &self.types,
            .origins = &self.nominal_origins,
            .functions = &self.functions,
            .native_modules = &self.native_modules,
        }, &self.compiled_units, &self.store_initializers) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;

            return self.reporter.fail(.module, span, compiled.imports.message(err));
        };

        try Target.checkImportDirection(std.mem.endsWith(u8, from, ".rx"), exported.path, self.reporter, span);

        const default: ?FunctionImport = if (exported.function) |id| binding: {
            const index = @backingInt(id);

            break :binding .{ .name = "", .id = id, .input_type = @fromBackingInt(self.functions.input_types.items[index]), .output_type = @fromBackingInt(self.functions.output_types.items[index]) };
        } else null;

        return .{ .exports = exported.types, .constant_exports = exported.constants, .members = exported.members, .default_member = default };
    }
    fn find(self: *Project, path: []const u8) ?usize {
        const index = self.options.source_index.?.get(path) orelse return null;

        return if (index < self.units.len) index else null;
    }

    /// Indexes the unit paths for `find`; reports whether they are unique.
    fn indexUnits(self: *Project) std.mem.Allocator.Error!bool {
        self.unit_indices = try source_index.Map.init(self.scratch(), self.units.len);

        const paths = zx.memory.borrowTextColumn("path", self.units);
        const duplicate = try self.unit_indices.registerPaths(self.scratch(), &paths);

        return duplicate == null;
    }
    pub fn loadCachedNative(self: *Project, entry: *const NativeInterface, module: ir.NativeModuleId, span: zx.Span) zx.Error!@import("native.zig").Result {
        const current: @import("semantic_cache/native.zig").Current = .{
            .target = .{ .allocator = self.allocator, .module = module, .types = &self.types, .functions = &self.functions, .modules = &self.native_modules },
            .origins = &self.nominal_origins,
            .backing = self.scratch(),
        };

        return self.semantic_cache.?.native.load(self.allocator, entry.*, current, self.reporter, span);
    }
};

const SharedState = struct {
    types: ir.TypeStorage,
    native_modules: ir.NativeModuleStorage,
    origins: NominalOrigins,
};

const OpenState = union(enum) {
    state: SharedState,
    diagnostic: zx.Diagnostic,
};

fn openShared(allocator: std.mem.Allocator, context: *const Analysis.Context) std.mem.Allocator.Error!OpenState {
    const generated = zx.facade.Operation(@import("generated_execution_frontend_facade"), "ProjectStateOpen", "project_state_open");
    const Input = std.meta.Child(generated.Input);
    const table = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "table")), context.types);
    const modules = zx.columns.pointer(@FieldType(Input, "modules"), &context.native_modules);
    const origins = NominalOrigins.Table.borrow(std.meta.Child(@FieldType(Input, "origins")), context.nominal_types);

    const input: Input = .{
        .table = &table,
        .modules = modules,
        .origins = &origins,
        .names = context.nominal_types.names,
        .scalar_count = std.enums.values(ir.Scalar).len,
        .maximum_count = std.math.maxInt(u32),
    };

    const opened = zx.columns.invoke(generated.executeIn, allocator, &input) catch |err| return switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
        else => unreachable,
    };

    if (opened.message) |message| return sharedFailure(message);

    const snapshot = opened.snapshot.?;

    return .{ .state = .{
        .types = zx.columns.storage.adopt(ir.TypeStorage, snapshot.types),
        .native_modules = zx.columns.storage.adopt(ir.NativeModuleStorage, snapshot.modules),
        .origins = .{ .allocator = allocator, .items = zx.columns.storage.adopt(NominalOrigins.Storage, snapshot.origins) },
    } };
}

fn sharedFailure(message: []const u8) OpenState {
    return .{ .diagnostic = .{ .code = .contract, .span = .{ .start = 0, .end = 0 }, .message = message } };
}

pub fn analyze(allocator: std.mem.Allocator, sources: []const Source, options: Options) std.mem.Allocator.Error!Analysis.Result {
    var cache = ParseCache{ .allocator = allocator };

    defer cache.deinit();

    return analyzeWithCache(allocator, sources, options, &cache);
}

pub fn analyzeWithCache(allocator: std.mem.Allocator, sources: []const Source, options: Options, cache: *ParseCache) std.mem.Allocator.Error!Analysis.Result {
    return analyzeWithCaches(allocator, sources, options, cache, null);
}

pub fn analyzeIncremental(allocator: std.mem.Allocator, sources: []const Source, options: Options, cache: *SemanticCache) std.mem.Allocator.Error!Analysis.Result {
    return analyzeWithCaches(allocator, sources, options, &cache.parse_cache, cache);
}

pub fn analyzeSignatures(allocator: std.mem.Allocator, sources: []const Source, entries: []const []const u8, options: Options) std.mem.Allocator.Error!signature_project.Result {
    return analyzeSignaturesWithCache(allocator, sources, entries, options, null);
}

/// A shared cache must outlive the returned signatures, since they may borrow parsed syntax.
pub fn analyzeSignaturesWithCache(allocator: std.mem.Allocator, sources: []const Source, entries: []const []const u8, options: Options, shared: ?*ParseCache) std.mem.Allocator.Error!signature_project.Result {
    return analyzeSignatureEntries(allocator, sources, .{ .paths = entries }, options, shared, null, null);
}

/// The batch and registry come from the same graph scan. Their cache is unchanged until analysis finishes.
pub fn analyzePrefetchedSignatures(allocator: std.mem.Allocator, prefetched: ParseCache.Prefetched, entries: []const u64, options: Options, registered: *const source_index.Map) std.mem.Allocator.Error!signature_project.Result {
    std.debug.assert(prefetched.paths.len == 0 or prefetched.paths.ptr == registered.keys.ptr);

    return analyzeSignatureEntries(allocator, prefetched.sources, .{ .rows = entries }, options, prefetched.cache.?, registered, prefetched);
}

fn analyzeSignatureEntries(allocator: std.mem.Allocator, sources: []const Source, entries: signature_project.Entries, options: Options, shared: ?*ParseCache, registered: ?*const source_index.Map, prefetched: ?ParseCache.Prefetched) std.mem.Allocator.Error!signature_project.Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const owned = arena.allocator();
    var local = ParseCache{ .allocator = owned };

    defer local.deinit();

    const cache = shared orelse &local;
    var reporter: zx.Reporter = .{};

    const state = switch (try openShared(owned, &options.context)) {
        .state => |state| state,
        .diagnostic => |issue| return .{ .arena = arena, .value = .{ .diagnostic = issue } },
    };

    const backing = options.scratch_allocator orelse allocator;
    const units = try backing.alloc(Unit, sources.len);

    defer backing.free(units);

    const load_states = try Loading.states(backing, units.len);

    defer backing.free(load_states);

    const indexed_paths = if (registered) |index| index.keys[0..sources.len] else null;
    const paths = if (prefetched) |batch| batch.paths else indexed_paths;

    if (paths) |canonical| {
        for (units, canonical) |*unit, path| unit.* = .{ .path = path };
    } else {
        for (units, sources) |*unit, source| unit.* = .{ .path = try std.fs.path.resolve(owned, &.{ options.root_dir, source.path }) };
    }

    var project = Project{ .binding_scratch = std.heap.ArenaAllocator.init(backing), .arena = &arena, .scratch_allocator = backing, .allocator = owned, .sources = sources, .parse_cache = cache, .prefetched = prefetched, .units = units, .load_states = load_states, .options = options, .reporter = &reporter, .types = state.types, .native_modules = state.native_modules, .nominal_origins = state.origins };

    defer project.deinitScratch();

    if (registered == null and !try project.indexUnits()) return .{ .arena = arena, .value = .{ .diagnostic = .{ .code = .module, .span = .{ .start = 0, .end = 0 }, .message = "source paths must be unique after normalization" } } };

    project.options.source_index = registered orelse &project.unit_indices;

    const count = switch (entries) {
        inline else => |items| items.len,
    };

    const modules = try owned.alloc(signature_project.Module, count);

    {
        if (try signature_project.runGenerated(&project, entries, registered != null, modules)) |issue| {
            return .{ .arena = arena, .value = .{ .diagnostic = issue } };
        }
    }

    return .{ .arena = arena, .value = .{ .data = .{
        .types = project.types.view(),
        .nominal_types = project.nominal_origins.items.view(),
        .native_modules = project.native_modules.view(),
        .functions = project.functions.view(),
        .store_initializers = project.store_initializers.items,
        .modules = modules,
        .libraries = project.compiled_units.added,
    } } };
}

fn analyzeWithCaches(allocator: std.mem.Allocator, raw_sources: []const Source, options: Options, cache: *ParseCache, semantic_cache: ?*SemanticCache) std.mem.Allocator.Error!Analysis.Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    var restored_payloads: ?zx.Arena = if (semantic_cache != null) zx.Arena.init(allocator) else null;

    defer if (restored_payloads) |*payloads| payloads.deinit();

    const temporary = arena.allocator();
    var reporter: zx.Reporter = .{};

    const sources = switch (try prepareSources(temporary, raw_sources, options)) {
        .sources => |items| items,
        .diagnostic => |issue| return .{ .arena = arena, .value = .{ .diagnostic = issue } },
    };

    const state = switch (try openShared(temporary, &options.context)) {
        .state => |state| state,
        .diagnostic => |issue| return .{ .arena = arena, .value = .{ .diagnostic = issue } },
    };

    const units = try allocator.alloc(Unit, sources.len);

    defer allocator.free(units);

    const load_states = try Loading.states(allocator, units.len);

    defer allocator.free(load_states);

    for (sources, 0..) |source, index| units[index] = .{ .path = try std.fs.path.resolve(temporary, &.{ options.root_dir, source.path }) };

    const backing = options.scratch_allocator orelse allocator;
    var normalized = options;
    normalized.entry = try std.fs.path.resolve(temporary, &.{ options.root_dir, options.entry });
    var project = Project{ .binding_scratch = std.heap.ArenaAllocator.init(backing), .arena = &arena, .scratch_allocator = backing, .allocator = temporary, .sources = sources, .parse_cache = cache, .semantic_cache = semantic_cache, .restored_payloads = if (restored_payloads) |*payloads| payloads else null, .units = units, .load_states = load_states, .options = normalized, .reporter = &reporter, .types = state.types, .native_modules = state.native_modules, .nominal_origins = state.origins };

    defer project.deinitScratch();

    if (!try project.indexUnits()) return .{ .arena = arena, .value = .{ .diagnostic = .{ .code = .module, .span = .{ .start = 0, .end = 0 }, .message = "source paths must be unique after normalization" } } };

    project.options.source_index = &project.unit_indices;
    const root = project.find(normalized.entry) orelse return .{ .arena = arena, .value = .{ .diagnostic = .{ .code = .module, .span = .{ .start = 0, .end = 0 }, .message = "entry module is missing" } } };

    if (semantic_cache != null and normalized.compiled_libraries.len != 0)
        project.compiled_cache_digest = try CompiledContext.digest(allocator, normalized.compiled_libraries);

    project.loadFrames(root, .body) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        var issue = try resources.diagnostic(temporary, sources[project.current_source], reporter.diagnostic.?);

        issue.source_index = project.current_source;

        return .{ .arena = arena, .value = .{ .diagnostic = issue } };
    };

    var result = try @import("project/execution/entry.zig").run(&project, root);

    if (result.value == .diagnostic) return result;

    result.restored_payloads = restored_payloads;
    restored_payloads = null;

    return result;
}

pub const resolvePath = Target.resolvePath;

pub fn resolveImport(allocator: std.mem.Allocator, from: []const u8, path: []const u8, options: Options, reporter: *zx.Reporter, span: zx.Span) zx.Error![]const u8 {
    return switch (try resolveTarget(allocator, from, path, options, reporter, span)) {
        .source => |source| source,
        .compiled => reporter.fail(.module, span, "compiled package imports require structured target loading"),
    };
}

pub fn resolveTarget(allocator: std.mem.Allocator, from: []const u8, path: []const u8, options: Options, reporter: *zx.Reporter, span: zx.Span) zx.Error!ImportTarget {
    const target = try resolveModuleTarget(allocator, from, path, options, reporter, span);

    if (target == .source and !std.mem.endsWith(u8, target.source, ".zx")) return reporter.fail(.module, span, "ZX package entry must be a .zx source file");

    return target;
}

pub const ModuleReference = struct { target: ImportTarget, file: bool };

pub fn resolveModuleReference(allocator: std.mem.Allocator, from: []const u8, path: []const u8, options: Options, reporter: *zx.Reporter, span: zx.Span) zx.Error!ModuleReference {
    const route = Target.classify(path);

    return .{
        .target = try Target.resolve(allocator, from, path, route, options, reporter, span),
        .file = route == .File,
    };
}

pub fn resolveModuleTarget(allocator: std.mem.Allocator, from: []const u8, path: []const u8, options: Options, reporter: *zx.Reporter, span: zx.Span) zx.Error!ImportTarget {
    return (try resolveModuleReference(allocator, from, path, options, reporter, span)).target;
}

pub const ImportScope = Target.Scope;
pub const ImportRoute = Target.Route;
pub const intrinsic_import = @import("function_import.zig").Intrinsic.specifier;
pub const importRoute = Target.classify;
pub const resolveScopedTarget = Target.resolveScoped;
pub const resolveIndexedTarget = Target.resolveIndexed;
pub const SourceSelection = Target.SourceSelection;
pub const selectIndexedSource = Target.selectIndexed;
pub const matchPackage = @import("project/target/registry.zig").package;
pub const PackageMatch = @import("project/target/registry.zig").Match;

pub fn selectSource(allocator: std.mem.Allocator, candidate: []const u8, options: Options) std.mem.Allocator.Error![]const u8 {
    return Target.select(allocator, candidate, options.source_index);
}

pub fn checkFileTarget(from: []const u8, target: []const u8, options: Options, reporter: *zx.Reporter, span: zx.Span) zx.Error!void {
    return Target.checkFile(from, target, options.package_scopes, reporter, span);
}

pub fn executionError(err: anyerror) zx.Error {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.InvalidSource => error.InvalidSource,
        else => unreachable,
    };
}
