const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Validate = @import("../ir/validate.zig");
pub const ParseCache = @import("parse_cache.zig");
pub const SemanticCache = @import("semantic_cache.zig");
pub const capability_firewall = @import("capability_firewall.zig");
pub const monomorphize = @import("monomorphize.zig");
pub const test_tier = @import("test_tier.zig");
pub const artifact = @import("artifact.zig");
pub const FunctionImport = @import("function_import.zig");
const Signature = @import("source_signature.zig");
const Analysis = @import("../analysis/analyze.zig");
const TypeHashIndex = @import("../analysis/types/hash_index.zig");
const NominalOrigins = @import("nominal_origins.zig");
const ModuleRecord = @import("module_record.zig");
const CachePublication = SemanticCache.Publication;
pub const Loading = @import("project/load/host.zig");
const Target = @import("project/target/host.zig");
pub const signature_project = @import("source_signature.zig").Project;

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
pub const Resource = struct { path: []const u8, source: []const u8 };
pub const PackageTrust = package_scope.PackageTrust;

pub const Source = struct {
    trust: PackageTrust = .user,
    internal_exports: []const []const u8 = &.{},
    path: []const u8,
    source: []const u8,
    templates: []const Resource = &.{},
    original: ?[]const u8 = null,
    template_origins: []const @import("../frontend/resources/root.zig").Origin = &.{},
};

pub const resources = @import("../frontend/resources/root.zig");
pub const prepareSources = resources.prepareSources;
pub const compiled = @import("compiled.zig");
pub const External = @import("interface.zig").External;
pub const standard = @import("standard_interfaces").modules;
pub const standard_sources = @import("standard_sources.zig");
pub const std_bundle = @import("project/std_bundle/root.zig");
pub const NativeInterface = @import("interface.zig").Native;
pub const package_scope = @import("package_scope.zig");
pub const Package = package_scope.Package;
pub const PathPrefix = package_scope.PathPrefix;
pub const PackageScope = package_scope.Scope;
pub const specifier = @import("project/target/host.zig").Specifier;

pub const Options = struct {
    source_index: ?*const source_index.Map = null,
    native_interfaces: []const NativeInterface = &.{},
    internal_modules: []const NativeInterface = &.{},
    externals: []const External = &.{},
    packages: []const Package = &.{},
    package_scopes: []const PackageScope = &.{},
    path_prefixes: []const PathPrefix = &.{},
    alias_roots: []const []const u8 = &.{},
    compiled_libraries: []const compiled.Library = &.{},
    entry: []const u8,
    root_dir: []const u8 = ".",
    preserve_generic_templates: bool = false,
    scratch_allocator: ?std.mem.Allocator = null,
    app_state_resolver: ?*const fn (ctx: *anyopaque, project: *Project, path: []const u8) zx.Error!?Imported = null,
    app_state_ctx: ?*anyopaque = null,
    app_state_native_specifiers: []const []const u8 = &.{},
    app_state_compiled_targets: []const compiled.Target = &.{},
    context: Analysis.Context = .{},
    pub fn aliasRoot(self: Options, from: []const u8, fallback: []const u8) []const u8 {
        var best: ?[]const u8 = null;

        for (self.alias_roots) |candidate| {
            const trimmed = trimAliasEnd(candidate);

            if (trimmed.len != 0 and (best == null or trimmed.len > best.?.len) and containsAliasPath(from, trimmed)) best = trimmed;
        }

        return best orelse fallback;
    }

    pub fn jsonStringify(self: Options, writer: anytype) !void {
        try writer.beginObject();

        inline for (@typeInfo(Options).@"struct".field_names) |name| {
            if (comptime !std.mem.eql(u8, name, "source_index") and !std.mem.eql(u8, name, "internal_modules") and !std.mem.eql(u8, name, "scratch_allocator") and !std.mem.eql(u8, name, "app_state_resolver") and !std.mem.eql(u8, name, "app_state_ctx") and !std.mem.eql(u8, name, "app_state_native_specifiers") and !std.mem.eql(u8, name, "app_state_compiled_targets")) {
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
        ref_kind: u8 = 0,
        ref_sync: bool = false,
        ref_name: []const u8 = "",
        dispose_program: ?*const ir.Program = null,
    };
    pub fn borrow(self: *const SourceStoreInitializer) Borrowed {
        return .{ .identity = self.identity, .schema_version = self.schema_version, .program = &self.program };
    }
};

pub const GeneratorImport = struct { name: []const u8, module_idx: u32 };

pub const GeneratorModule = struct {
    path: []const u8,
    bytes: []const u8,
    parsed: ParseCache.Version,
    input_type: ir.TypeId,
    element_type: ir.TypeId,
    aliases: []const ir.Export,
    constants: []const ir.Constant,
    function_imports: []const FunctionImport,
    privates: []const FunctionImport,
    generator_imports: []const GeneratorImport,
};

pub const Unit = struct {
    path: []const u8,
    origin: []const u8 = "",
    signature: ?@import("source_signature.zig").Result = null,
    signature_aliases: []const ir.Export = &.{},
    signature_imports: []const FunctionImport = &.{},
    signature_reexports: []const FunctionImport = &.{},
    signature_constant_imports: []const ir.Constant = &.{},
    signature_generator_exports: []const GeneratorImport = &.{},
    function: ?ir.FunctionId = null,
    is_generator: bool = false,
    generator_module: ?u32 = null,
    generator_exports: []const GeneratorImport = &.{},
    exports: []const ir.Export = &.{},
    constants: []const ir.Constant = &.{},
    members: []const FunctionImport = &.{},
    named_exports: []const FunctionImport = &.{},
    pub fn nominalOrigin(self: Unit) []const u8 { return if (self.origin.len != 0) self.origin else self.path; }
};

pub const NativeUnit = struct { exports: []const ir.Export, members: []const FunctionImport };
pub const Imported = struct { exports: []const ir.Export, constant_exports: []const ir.Constant = &.{}, members: []const FunctionImport = &.{}, default_member: ?FunctionImport = null, signatures: []const Signature.Member = &.{}, generator_module: ?u32 = null, generator_exports: []const GeneratorImport = &.{} };
pub const ImportTarget = Target.Target;

pub const LoadFrame = struct {
    index: usize,
    parsed: ParseCache.Version,
    scope: ?Target.Scope = null,
    suspended_import: u64 = 0,
    aliases: std.ArrayList(ir.Export) = .empty,
    imported_names: @import("project/load/host.zig").ImportIndex = .{},
    imports: std.ArrayList(FunctionImport) = .empty,
    generator_imports: std.ArrayList(GeneratorImport) = .empty,
    constant_imports: std.ArrayList(ir.Constant) = .empty,
    dependencies: std.ArrayList(ModuleRecord.Import) = .empty,
    export_aliases: std.ArrayList(ir.Export) = .empty,
    export_constants: std.ArrayList(ir.Constant) = .empty,
    export_functions: std.ArrayList(FunctionImport) = .empty,
    export_generators: std.ArrayList(GeneratorImport) = .empty,
    signature_members: std.ArrayList(Signature.Member) = .empty,
    signature_imports: std.ArrayList(Signature.Member) = .empty,
    pub fn packageScope(self: *LoadFrame, scopes: []const PackageScope, path: []const u8) Target.Scope {
        if (self.scope) |scope| return scope;

        const scope = Target.Scope.init(scopes, path);

        self.scope = scope;

        return scope;
    }
    pub fn deinitScratch(self: *LoadFrame, allocator: std.mem.Allocator) void {
        self.imported_names.deinit(allocator);
        self.signature_members.deinit(allocator);
        self.signature_imports.deinit(allocator);
    }
};

pub const Project = struct {
    arena: *std.heap.ArenaAllocator,
    allocator: std.mem.Allocator,
    scratch_allocator: ?std.mem.Allocator = null,
    binding_scratch: std.heap.ArenaAllocator,
    sig_arena: zx.Arena,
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
    generator_modules: std.ArrayList(GeneratorModule) = .empty,
    verified: Validate.Verified = .{},
    native_modules: ir.NativeModuleStorage = .{},
    native_units: zx.simd.SimdMap([]const u8, NativeUnit, zx.bytes.Context) = .empty,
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
    pub fn deinitScratch(self: *Project) void {
        const allocator = self.scratch();

        self.unit_indices.deinit(allocator);
        self.type_index.deinit(allocator);
        for (self.load_frames.items) |*frame| frame.deinitScratch(allocator);

        self.load_frames.deinit(allocator);
        self.cache_records.deinit(allocator);
        self.binding_scratch.deinit();
        self.sig_arena.deinit();
    }

    pub fn loadSignatureDependency(self: *Project, index: usize) zx.Error!void {
        return Loading.Walk.run(self, index, .signature);
    }
    pub fn resolveNativeExports(self: *Project, owner_path: []const u8, spec: []const u8, span: zx.Span) zx.Error!?[]const ir.Export {
        return @import("project/execution/delivery/frame.zig").resolveNativeExports(self, owner_path, spec, span);
    }
    pub fn pushFrame(self: *Project, index: usize) zx.Error!void {
        const unit = &self.units[index];
        const frames = &self.load_frames;
        self.current_source = index;

        const parsed = if (self.prefetched) |batch| (if (batch.get(index)) |v| borrowed: {
            self.parse_cache.reused += 1;

            break :borrowed v;
        } else try self.parse_cache.getModuleVersion(self.sources[index].source, unit.path)) else try self.parse_cache.getModuleVersion(self.sources[index].source, unit.path);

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
            .work_arena = &self.sig_arena,
            .reporter = self.reporter,
            .declarations = &.{},
            .aliases = frame.aliases.items,
            .shared = .{ .origins = &self.nominal_origins, .origin = .{ .source = unit.nominalOrigin() } },
            .items = self.types,
            .construction_index = self.type_index,
            .index_allocator = self.scratch(),
            .native_modules = self.native_modules.view(),
        };

        self.types = .{};
        self.type_index = .{};

        defer {
            self.sig_arena.reset(256 << 10);

            self.types = types.items;
            self.type_index = types.construction_index;
        }

        unit.is_generator = input.output.generator;
        unit.signature = try Signature.resolveParsed(&types, input, frame.constant_imports.items);

        {
            try Signature.publish(self, frame, &unit.signature.?, &types.items);
        }

        unit.signature_aliases = frame.aliases.items;
        unit.signature_imports = frame.imports.items;
        unit.signature_reexports = frame.export_functions.items;
        unit.signature_constant_imports = frame.constant_imports.items;
        unit.signature_generator_exports = frame.export_generators.items;
    }

    pub fn importedSource(unit: *const Unit, phase: Loading.Phase) Imported {
        if (phase == .signature) {
            const signature = &unit.signature.?;

            return .{ .exports = signature.exports, .constant_exports = signature.constant_exports, .signatures = signature.members, .generator_module = if (unit.is_generator) 0 else null, .generator_exports = unit.signature_generator_exports };
        }

        return .{ .exports = unit.exports, .constant_exports = unit.constants, .members = unit.members, .generator_module = unit.generator_module, .generator_exports = unit.generator_exports };
    }
    pub fn rememberImport(self: *Project, frame: *LoadFrame, item: anytype, target: ModuleRecord.Target.Wire, identity: ?[]const u8) std.mem.Allocator.Error!void {
        const dependency = try ModuleRecord.copyImport(self.allocator, item, target, identity);

        try frame.dependencies.append(self.allocator, dependency);
    }
    pub fn cacheContextDigest(self: *const Project, base: [32]u8) ?[32]u8 {
        const libraries = self.compiled_cache_digest orelse return null;
        const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "SemanticCompiledContext", "semantic_compiled_context");
        var buffer: [2048]u8 = undefined;
        var fixed = std.heap.FixedBufferAllocator.init(&buffer);
        const encoded = rule.executeCanonical(fixed.allocator(), .{ .libraries = null, .base = &base, .libraries_digest = &libraries }) catch unreachable;

        return encoded[0..32].*;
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

            break :binding .{ .name = "", .id = id, .input_type = @fromBackingInt(self.functions.input_types.items[index]), .output_type = @fromBackingInt(self.functions.output_types.items[index]), .mut_mask = self.functions.mut_masks.items[index] };
        } else null;

        return .{ .exports = exported.types, .constant_exports = exported.constants, .members = exported.members, .default_member = default };
    }
    pub fn find(self: *Project, path: []const u8) ?usize {
        const index = self.options.source_index.?.get(path) orelse return null;

        return if (index < self.units.len) index else null;
    }
    /// Indexes the unit paths for `find`; reports whether they are unique.
    pub fn indexUnits(self: *Project) zx.HostError!bool {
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

pub fn openShared(allocator: std.mem.Allocator, context: *const Analysis.Context) zx.HostError!OpenState {
    const generated = zx.facade.Operation(@import("generated_execution_frontend_facade"), "ProjectStateOpen", "project_state_open");
    const Input = generated.ValueInput;
    const table = ir.TypeTable.borrow(@FieldType(Input, "table"), context.types);
    const modules = zx.columns.pointer(@FieldType(Input, "modules"), &context.native_modules);
    const origins = NominalOrigins.Table.borrow(@FieldType(Input, "origins"), context.nominal_types);

    const input: Input = .{
        .table = table,
        .modules = modules,
        .origins = origins,
        .names = context.nominal_types.names,
        .scalar_count = std.enums.values(ir.Scalar).len,
        .maximum_count = std.math.maxInt(u32),
    };

    const opened = zx.columns.invoke(generated.executeCanonical, allocator, &input) catch |err| return switch (@as(anyerror, err)) {
        error.OutOfMemory => error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => error.InternalOverflow,
        else => unreachable,
    };

    if (opened.message) |message| return .{ .diagnostic = .{ .code = .contract, .span = .{ .start = 0, .end = 0 }, .message = message } };

    const snapshot = opened.snapshot.?;

    return .{ .state = .{
        .types = zx.columns.storage.adopt(ir.TypeStorage, snapshot.types),
        .native_modules = zx.columns.storage.adopt(ir.NativeModuleStorage, snapshot.modules),
        .origins = .{ .allocator = allocator, .items = zx.columns.storage.adopt(NominalOrigins.Storage, snapshot.origins) },
    } };
}

pub fn analyze(allocator: std.mem.Allocator, sources: []const Source, options: Options) zx.HostError!Analysis.Result {
    var cache = ParseCache{ .allocator = allocator };

    defer cache.deinit();

    return analyzeWithCache(allocator, sources, options, &cache);
}

pub fn analyzeWithCache(allocator: std.mem.Allocator, sources: []const Source, options: Options, cache: *ParseCache) zx.HostError!Analysis.Result {
    return analyzeWithCaches(allocator, sources, options, cache, null);
}

pub fn analyzeIncremental(allocator: std.mem.Allocator, sources: []const Source, options: Options, cache: *SemanticCache) zx.HostError!Analysis.Result {
    return analyzeWithCaches(allocator, sources, options, &cache.parse_cache, cache);
}

pub fn analyzeSignatures(allocator: std.mem.Allocator, sources: []const Source, entries: []const []const u8, options: Options) zx.HostError!signature_project.Result {
    return analyzeSignaturesWithCache(allocator, sources, entries, options, null);
}

/// A shared cache must outlive the returned signatures, since they may borrow parsed syntax.
pub fn analyzeSignaturesWithCache(allocator: std.mem.Allocator, sources: []const Source, entries: []const []const u8, options: Options, shared: ?*ParseCache) zx.HostError!signature_project.Result {
    return analyzeSignatureEntries(allocator, sources, .{ .paths = entries }, options, shared, null, null);
}

/// The batch and registry come from the same graph scan. Their cache is unchanged until analysis finishes.
pub fn analyzePrefetchedSignatures(allocator: std.mem.Allocator, prefetched: ParseCache.Prefetched, entries: []const u64, options: Options, registered: *const source_index.Map) zx.HostError!signature_project.Result {
    std.debug.assert(prefetched.paths.len == 0 or prefetched.paths.ptr == registered.keys.ptr);

    return analyzeSignatureEntries(allocator, prefetched.sources, .{ .rows = entries }, options, prefetched.cache.?, registered, prefetched);
}

fn analyzeSignatureEntries(allocator: std.mem.Allocator, sources: []const Source, entries: signature_project.Entries, options: Options, shared: ?*ParseCache, registered: ?*const source_index.Map, prefetched: ?ParseCache.Prefetched) zx.HostError!signature_project.Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const owned = arena.allocator();

    const active: standard_sources.Augmented = if (registered == null)
        try standard_sources.augment(owned, sources, options)
    else
        .{ .sources = sources, .options = options };

    const active_sources = active.sources;
    const active_options = active.options;
    var local = ParseCache{ .allocator = owned };

    defer local.deinit();

    const cache = shared orelse &local;
    var reporter: zx.Reporter = .{};

    const state = switch (try openShared(owned, &active_options.context)) {
        .state => |state| state,
        .diagnostic => |issue| return .{ .arena = arena, .value = .{ .diagnostic = issue } },
    };

    const backing = active_options.scratch_allocator orelse allocator;
    const units = try backing.alloc(Unit, active_sources.len);

    defer backing.free(units);

    const load_states = try Loading.states(backing, units.len);

    defer backing.free(load_states);

    const indexed_paths = if (registered) |index| index.keys[0..active_sources.len] else null;
    const paths = if (prefetched) |batch| batch.paths else indexed_paths;

    if (paths) |canonical| {
        for (units, canonical, active_sources) |*unit, path, source| unit.* = .{ .path = path, .origin = (try standardOrigin(owned, source.path, true)) orelse path };
    } else {
        for (units, active_sources) |*unit, source| {
            const resolved = try std.fs.path.resolve(owned, &.{ active_options.root_dir, source.path });
            unit.* = .{ .path = resolved, .origin = (try standardOrigin(owned, source.path, true)) orelse resolved };
        }
    }

    var project = Project{ .binding_scratch = std.heap.ArenaAllocator.init(backing), .sig_arena = zx.Arena.init(backing), .arena = &arena, .scratch_allocator = backing, .allocator = owned, .sources = active_sources, .parse_cache = cache, .prefetched = prefetched, .units = units, .load_states = load_states, .options = active_options, .reporter = &reporter, .types = state.types, .native_modules = state.native_modules, .nominal_origins = state.origins };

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

    for (options.app_state_native_specifiers) |spec| {
        _ = project.resolveNativeExports(".", spec, .{ .start = 0, .end = 0 }) catch |err| switch (err) {
            error.InvalidSource => return .{ .arena = arena, .value = .{ .diagnostic = reporter.diagnostic.? } },
            else => |e| return e,
        };
    }

    for (options.app_state_compiled_targets) |target| {
        _ = project.loadCompiled(".", target, .{ .start = 0, .end = 0 }) catch |err| switch (err) {
            error.InvalidSource => return .{ .arena = arena, .value = .{ .diagnostic = reporter.diagnostic.? } },
            else => |e| return e,
        };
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

fn analyzeWithCaches(allocator: std.mem.Allocator, raw_sources: []const Source, options: Options, cache: *ParseCache, semantic_cache: ?*SemanticCache) zx.HostError!Analysis.Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    var restored_payloads: ?zx.Arena = if (semantic_cache != null) zx.Arena.init(allocator) else null;

    defer if (restored_payloads) |*payloads| payloads.deinit();

    const temporary = arena.allocator();
    var reporter: zx.Reporter = .{};
    const active = try standard_sources.augment(temporary, raw_sources, options);
    const active_options = active.options;

    const sources = switch (try prepareSources(temporary, active.sources, active_options)) {
        .sources => |items| items,
        .diagnostic => |issue| return .{ .arena = arena, .value = .{ .diagnostic = issue } },
    };

    const state = switch (try openShared(temporary, &active_options.context)) {
        .state => |state| state,
        .diagnostic => |issue| return .{ .arena = arena, .value = .{ .diagnostic = issue } },
    };

    const units = try allocator.alloc(Unit, sources.len);

    defer allocator.free(units);

    const load_states = try Loading.states(allocator, units.len);

    defer allocator.free(load_states);

    for (sources, 0..) |source, index| {
        const resolved = try std.fs.path.resolve(temporary, &.{ active_options.root_dir, source.path });

        units[index] = .{ .path = resolved, .origin = (try standardOrigin(temporary, source.path, true)) orelse resolved };
    }

    const backing = active_options.scratch_allocator orelse allocator;
    var normalized = active_options;
    normalized.entry = try std.fs.path.resolve(temporary, &.{ active_options.root_dir, active_options.entry });

    var project = Project{ .binding_scratch = std.heap.ArenaAllocator.init(backing), .sig_arena = zx.Arena.init(backing), .arena = &arena, .scratch_allocator = backing, .allocator = temporary, .sources = sources, .parse_cache = cache, .semantic_cache = semantic_cache, .restored_payloads = if (restored_payloads) |*payloads| payloads else null, .units = units, .load_states = load_states, .options = normalized, .reporter = &reporter, .types = state.types, .native_modules = state.native_modules, .nominal_origins = state.origins };

    defer project.deinitScratch();

    if (!try project.indexUnits()) return .{ .arena = arena, .value = .{ .diagnostic = .{ .code = .module, .span = .{ .start = 0, .end = 0 }, .message = "source paths must be unique after normalization" } } };

    project.options.source_index = &project.unit_indices;
    const root = project.find(normalized.entry) orelse return .{ .arena = arena, .value = .{ .diagnostic = .{ .code = .module, .span = .{ .start = 0, .end = 0 }, .message = "entry module is missing" } } };

    if (semantic_cache != null and normalized.compiled_libraries.len != 0)
        project.compiled_cache_digest = try @import("compiled/host/input.zig").digest(allocator, normalized.compiled_libraries);

    Loading.Walk.run(&project, root, .body) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        var issue = try resources.diagnostic(temporary, sources[project.current_source], reporter.diagnostic.?);

        issue.source_index = project.current_source;

        return .{ .arena = arena, .value = .{ .diagnostic = issue } };
    };

    // Recheck resolved calls even when the semantic cache supplied the body.
    for (project.modules.items) |module| {
        for (module.function_imports) |binding| {
            if (!binding.is_internal) continue;

            const expressions = switch (module.body) {
                .entry => project.entry_program.?.expressions,
                .function => |id| project.functions.expressions.items[@backingInt(id)],
                .types => continue,
            };

            if (binding.internalUse(expressions)) |span| {
                const row = project.find(module.path).?;

                const issue = try resources.diagnostic(temporary, sources[row], .{
                    .code = .capability,
                    .span = span,
                    .message = FunctionImport.visibility_error,
                    .source_index = row,
                });

                return .{ .arena = arena, .value = .{ .diagnostic = issue } };
            }
        }
    }

    var result = try @import("project/execution/entry.zig").run(&project, root);

    if (result.value == .diagnostic) return result;

    result.restored_payloads = restored_payloads;
    restored_payloads = null;

    return result;
}

pub const resolvePath = Target.resolvePath;

pub fn resolveImport(allocator: std.mem.Allocator, from: []const u8, path: []const u8, options: Options, reporter: *zx.Reporter, span: zx.Span) zx.Error![]const u8 {
    const target = (try resolveModuleReference(allocator, from, path, options, reporter, span)).target;

    return switch (target) {
        .source => |source| if (!std.mem.endsWith(u8, source, ".zx")) reporter.fail(.module, span, "ZX package entry must be a .zx source file") else source,
        .compiled => reporter.fail(.module, span, "compiled package imports require structured target loading"),
    };
}

pub const ModuleReference = struct { target: ImportTarget, file: bool };
pub const LocalPrefix = Target.LocalPrefix;
pub const LocalPrefixIssue = Target.LocalPrefixIssue;
pub const findLocalPrefixIssue = Target.findLocalPrefixIssue;
pub const validateLocalPrefixes = Target.validateLocalPrefixes;
pub const validateLocalPrefixesWithSpans = Target.validateLocalPrefixesWithSpans;

pub fn resolveModuleReference(allocator: std.mem.Allocator, from: []const u8, path: []const u8, options: Options, reporter: *zx.Reporter, span: zx.Span) zx.Error!ModuleReference {
    return resolveModuleReferenceWithPrefixes(allocator, from, path, options, &.{}, reporter, span);
}

pub fn resolveModuleReferenceWithPrefixes(allocator: std.mem.Allocator, from: []const u8, path: []const u8, options: Options, local_prefixes: []const LocalPrefix, reporter: *zx.Reporter, span: zx.Span) zx.Error!ModuleReference {
    const effective = if (local_prefixes.len != 0)
        try Target.expandLocalPrefix(allocator, path, local_prefixes, reporter, span)
    else
        path;

    defer if (effective.ptr != path.ptr) allocator.free(effective);

    const route = Target.classify(effective);

    return .{
        .target = try Target.resolve(allocator, from, effective, route, options, reporter, span),
        .file = route == .File,
    };
}

fn isAliasSep(b: u8) bool {
    return b == '/' or (@import("builtin").os.tag == .windows and b == '\\');
}

pub fn standardOrigin(allocator: std.mem.Allocator, path: []const u8, exact_only: bool) std.mem.Allocator.Error!?[]const u8 {
    if (std.mem.indexOf(u8, path, "std/") == null and (@import("builtin").os.tag != .windows or std.mem.indexOf(u8, path, "std\\") == null)) return null;

    for (standard_sources.catalog) |item| {
        if (path.len < item.path.len) continue;

        const offset = path.len - item.path.len;

        if ((exact_only and offset != 0) or (offset > 0 and !isAliasSep(path[offset - 1]))) continue;

        const tail = path[offset..];

        const eq = if (@import("builtin").os.tag != .windows) std.mem.eql(u8, tail, item.path) else blk: {
            for (tail, item.path) |a, b| if (a != b and !(b == '/' and a == '\\')) break :blk false;

            break :blk true;
        };

        if (eq) return try std.fmt.allocPrint(allocator, "std:{s}", .{if (std.mem.startsWith(u8, item.path, "std/")) item.path["std/".len..] else item.path});
    }

    return null;
}

fn trimAliasEnd(p: []const u8) []const u8 {
    var s = p;

    while (s.len > 1 and isAliasSep(s[s.len - 1])) s = s[0 .. s.len - 1];

    return s;
}

fn trimDotPrefix(p: []const u8) []const u8 {
    var s = p;

    while (s.len >= 2 and s[0] == '.' and isAliasSep(s[1])) s = s[2..];

    return s;
}

fn containsAliasPath(path: []const u8, root: []const u8) bool {
    const p, const r = .{ trimDotPrefix(path), trimDotPrefix(root) };

    if (r.len == 0 or r.len > p.len) return false;

    for (p[0..r.len], r) |a, b| {
        if (!(isAliasSep(a) and isAliasSep(b)) and (if (@import("builtin").os.tag == .windows) std.ascii.toLower(a) != std.ascii.toLower(b) else a != b)) return false;
    }

    return r.len == p.len or isAliasSep(r[r.len - 1]) or isAliasSep(p[r.len]);
}

pub const ImportScope = Target.Scope;
pub const ImportRoute = Target.Route;
pub const unreferenced = @import("unreferenced.zig");
pub const intrinsic_import = @import("function_import.zig").Intrinsic.specifier;
pub const resolveScopedTarget = Target.resolveScoped;
pub const resolveIndexedTarget = Target.resolveIndexed;
pub const PackageMatch = Target.PackageMatch;

pub fn executionError(err: anyerror) zx.Error {
    return switch (err) {
        error.OutOfMemory, error.WriteFailed => error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull, error.InternalOverflow => error.InternalOverflow,
        error.InvalidSource => error.InvalidSource,
        else => unreachable,
    };
}
