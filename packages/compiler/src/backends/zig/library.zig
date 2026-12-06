const std = @import("std");
const default_backing = if (@import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator;
const facade_scratch = @import("../facade/scratch.zig");
const zx = @import("zx");
const memory = zx.memory;
const Batch = modules.Batch;
const FunctionId = zx.ir.FunctionId;
const PublicMember = @import("genz").zx.modules.PublicMember;
const Library = model.Result;
const Export = model.Export;
const model = @import("../../library/root.zig");
const frontend = @import("frontend");
const validation = frontend.project.compiled;
const modules = @import("modules.zig");
const name_generator = @import("genz").zx.names;
const references = @import("genz").zx.references;
const Cache = @import("cache.zig");
pub const Error = modules.Error || modules.state.Error || error{ InvalidLibrary, InvalidModule };

pub const IoRequirement = enum(u8) {
    unknown = 0,
    disabled = 1,
    enabled = 2,
};

pub const PublicModule = struct {
    name: []const u8,
    file: modules.File,
    value_entry: bool = false,
    state_entry: bool = false,
    state_companion: []const u8 = "",
    allocator_entry: bool = false,
    pending_entry: bool = false,
    constant_only: bool = false,
    io_requirement: IoRequirement = .unknown,
    requires_process: bool = false,
};

pub const Options = struct {
    signatures: bool = false,
    type_names: bool = true,
};

pub const Bundle = struct {
    arena: std.heap.ArenaAllocator,
    public_modules: []const PublicModule,
    types: []const u8,
    type_declarations: ?@import("output.zig").tree.RawSource = null,
    signatures: ?[]const u8 = null,
    signature_declarations: ?@import("output.zig").tree.RawSource = null,
    modules: []const modules.File,
    type_names: []const []const u8,
    native_modules: @import("zx").ir.NativeModuleTable,
    store_initializers: []const modules.StoreInitializer = &.{},
    pub fn deinit(self: *Bundle) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

pub fn createCached(allocator: std.mem.Allocator, library: *const model.Result, cache: ?*Cache) Error!Bundle {
    return create(allocator, allocator, library, cache, false, false, .{});
}

/// A bundle of files that import each other, held in memory from `output`; what building it needs only meanwhile
/// comes from `allocator`.
pub fn createFilesCachedConcurrentWith(allocator: std.mem.Allocator, output: std.mem.Allocator, library: *const model.Result, cache: ?*Cache, options: Options) Error!Bundle {
    return create(allocator, output, library, cache, true, true, options);
}

fn create(allocator: std.mem.Allocator, output: std.mem.Allocator, library: *const model.Result, cache: ?*Cache, file_imports: bool, comptime concurrent_analysis: bool, options: Options) Error!Bundle {
    if (frontend.checks_internal_ir) try validation.validate(allocator, library.graph()) else try validation.validateHeader(&library.program, library.exports.len);

    var arena = std.heap.ArenaAllocator.init(output);

    errdefer arena.deinit();

    var publication_arena = std.heap.ArenaAllocator.init(default_backing);

    defer publication_arena.deinit();

    const owned = arena.allocator();
    const workspace = publication_arena.allocator();
    const program = try @import("genz").zx.prepareWithWorkspace(workspace, allocator, library.program);
    const publication = try planPublication(workspace, library, program.functions.count(), program.type_only);
    const manifest_digest = publication.manifest_digest;
    const keeps_memo = if (cache) |store| store.keeps_memo else false;
    var loaded = if (keeps_memo) null else try Cache.loadMemoFor(cache, default_backing, manifest_digest);

    defer if (loaded) |*value| value.deinit();

    if (keeps_memo) cache.?.setManifestDigest(manifest_digest);

    const memo = if (loaded) |*value| value else if (keeps_memo) try cache.?.keepMemo() else null;
    const Analysis = @import("genz").zx.modules.Analysis;

    var batch = initialized: {
        var analysis = if (concurrent_analysis) try Analysis.createRememberedConcurrent(allocator, program, publication.roots, memo) else try Analysis.createRemembered(allocator, program, publication.roots, memo);

        errdefer analysis.deinit();

        var identities = try name_generator.createWith(owned, allocator, program, library.nominal_types, .{ .io = analysis.value.io, .process = analysis.value.process });

        if (file_imports) identities.functions = try functionFileNames(owned, identities.functions);

        break :initialized modules.Batch.fromAnalysis(allocator, program, identities, cache, analysis);
    };

    batch.borrow_cached = true;

    const identities = batch.names;

    defer batch.deinit();

    if (loaded) |*value| {
        try Cache.saveMemoFor(cache, default_backing, value, manifest_digest);

        value.deinit();

        loaded = null;
    }

    var prepared_library = library.*;
    prepared_library.program = program;

    const entries = try publishEntries(owned, workspace, &prepared_library, &batch, publication, file_imports);
    const graph = try references.plan(workspace, allocator, program.functions, entries.roots, publication.member_ids);
    const units = try modules.publishFunctionUnits(workspace, graph, publication.regular, batch.analysis.value.value.values);
    const type_ast = if (file_imports) try @import("genz").zx.modules.typeDeclarations(workspace, batch.backing, program, identities, batch.analysis.value) else null;
    const type_decls = if (type_ast) |*a| try @import("output.zig").tree.extractRawSource(owned, a) else null;
    const type_source = if (type_ast) |a| try owned.dupe(u8, a.text) else try batch.emit(owned, .types);

    for (entries.modules, entries.batches) |*facade, *entry_batch| facade.file.source = try entry_batch.emit(owned, .entry);

    const initializers = try InitializerPublication.publishBacked(owned, &batch, library.store_initializers);
    var support: std.ArrayList(modules.File) = .fromOwnedSlice(initializers.files);
    var state: modules.state.Bindings = .{ .allocator = owned, .temporary = workspace, .initializers = initializers.entries, .cache = cache };

    if (file_imports) for (entries.modules, entries.roots[0..entries.modules.len]) |*facade, root| {
        if (root.stores.count() == 0) continue;

        const companion = try modules.state.bind(&state, root, identities, .{ .io = facade.io_requirement == .enabled, .process = facade.requires_process }, facade.file.name, true);

        facade.state_companion = companion.name;

        try support.append(owned, companion);
    };

    const native_modules = try modules.nativeModules(owned, program);
    const files = try modules.functionFilesFrom(owned, &batch, units, native_modules.import_names, support.items);
    const sig_ast = if (options.signatures) try @import("genz").zx.modules.functionSignatureDeclarations(workspace, batch.backing, program, identities, batch.analysis.value, units) else null;
    const sig_decls = if (sig_ast) |*a| try @import("output.zig").tree.extractRawSource(owned, a) else null;
    const signatures = if (sig_ast) |a| try owned.dupe(u8, a.text) else null;
    const type_names = if (options.type_names) try modules.typeNamesAnalyzed(owned, batch.backing, program, identities, batch.analysis.value.value.state) else &.{};

    return .{
        .arena = arena,
        .public_modules = entries.modules,
        .types = type_source,
        .type_declarations = type_decls,
        .signatures = signatures,
        .signature_declarations = sig_decls,
        .modules = files,
        .type_names = type_names,
        .native_modules = native_modules,
        .store_initializers = initializers.entries,
    };
}

pub const PublicationPlan = struct {
    roots: []const FunctionId,
    member_ids: []const FunctionId,
    members: []PublicMember,
    ends: []const u64,
    regular: []const u8,
    constant_only: []const bool = &.{},
    manifest_digest: [32]u8,
};

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

fn planPublication(workspace: std.mem.Allocator, library: *const model.Result, function_count: usize, type_only: bool) std.mem.Allocator.Error!PublicationPlan {
    const exports = library.exports;
    const rule = zx.facade.Operation(@import("generated_compiler_facade"), "LibraryPublication", "library_publication");
    const Input = rule.ValueInput;
    const Source = zx.facade.DerefOne(@FieldType(Input, "source"));
    const Manifest = zx.facade.DerefOne(@FieldType(Input, "manifest"));
    const ids = memory.borrowListColumn(?u32, "members", "id", exports);
    const defaults = memory.borrowOptionalU32Column("function", exports);
    const names = memory.borrowListColumn([]const u8, "members", "name", exports);
    const types = memory.borrowListColumn([]const u8, "types", "name", exports);
    const constants = memory.borrowListColumn([]const u8, "constants", "name", exports);
    const export_names = memory.borrowTextColumn("name", exports);
    const export_paths = memory.borrowTextColumn("path", exports);

    const source_val: Source = .{
        .count = exports.len,
        .defaults = zx.columns.pointer(@FieldType(Source, "defaults"), &defaults),
        .member_ids = zx.columns.pointer(@FieldType(Source, "member_ids"), &ids),
        .member_names = zx.columns.pointer(@FieldType(Source, "member_names"), &names),
    };

    const manifest_val: Manifest = .{
        .file_name = library.program.file_name,
        .export_count = exports.len,
        .export_names = zx.columns.pointer(@FieldType(Manifest, "export_names"), &export_names),
        .export_paths = zx.columns.pointer(@FieldType(Manifest, "export_paths"), &export_paths),
        .function_files = library.program.functions.files,
    };

    const collected = rule.executeCanonical(workspace, .{
        .function_count = function_count,
        .types = zx.columns.pointer(@FieldType(Input, "types"), &types),
        .constants = zx.columns.pointer(@FieldType(Input, "constants"), &constants),
        .type_only = type_only,
        .source = ptrOrVal(@FieldType(Input, "source"), &source_val),
        .manifest = ptrOrVal(@FieldType(Input, "manifest"), &manifest_val),
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    return .{
        .roots = @ptrCast(collected.roots),
        .member_ids = @ptrCast(collected.member_ids),
        .members = try zx.columns.bridge([]PublicMember, workspace, collected.members),
        .ends = collected.ends,
        .regular = collected.regular,
        .constant_only = collected.constant_only,
        .manifest_digest = collected.manifest_digest[0..32].*,
    };
}

fn functionFileNames(allocator: std.mem.Allocator, names: []const []const u8) std.mem.Allocator.Error![]const []const u8 {
    if (names.len == 0) return &.{};

    const publish = zx.facade.Operation(@import("generated_compiler_facade"), "LibraryFunctionFileNames", "library_function_file_names");

    return publish.executeIn(allocator, names) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };
}

const Published = struct { modules: []PublicModule, batches: []Batch, roots: []*const zx.ir.Program };

fn publishEntries(owned: std.mem.Allocator, workspace: std.mem.Allocator, library: *const Library, batch: *const Batch, plan: PublicationPlan, file_imports: bool) Error!Published {
    const count = library.exports.len;

    const published: Published = .{
        .modules = try owned.alloc(PublicModule, count),
        .batches = try workspace.alloc(Batch, count),
        .roots = try workspace.alloc(*const zx.ir.Program, count + library.store_initializers.len),
    };

    const rule = zx.facade.Operation(@import("generated_execution_compiler_facade"), "LibraryPublishEntries", "library_publish_entries");
    const Input = rule.ValueInput;
    const names = memory.borrowTextColumn("name", library.exports);
    const defaults = memory.borrowOptionalU32Column("function", library.exports);
    const functions = try zx.columns.borrowAlloc(zx.facade.DerefOne(@FieldType(Input, "functions")), workspace, &library.program.functions);

    const entries = rule.executeCanonical(workspace, .{
        .ends = plan.ends,
        .constant_only = plan.constant_only,
        .names = zx.columns.pointer(@FieldType(Input, "names"), &names),
        .defaults = zx.columns.pointer(@FieldType(Input, "defaults"), &defaults),
        .functions = ptrOrVal(@FieldType(Input, "functions"), &functions),
        .file_imports = file_imports,
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    for (entries, 0..) |entry, index| {
        var view = try library.moduleMetadata(index);
        const body_changed = entry.selected != null or entry.forwarded != null;

        if (entry.selected) |body| try frontend.applyFunctionBody(owned, &view, body);
        if (entry.forwarded) |body| try frontend.applyForwardedBody(workspace, &view, body);

        const identity = try InitializerPublication.Identity.pack(owned, entry.name, entry.prefix, entry.digest);
        const first: usize = @intCast(entry.first);
        const end: usize = @intCast(entry.end);
        const entry_batch = &published.batches[index];
        entry_batch.* = batch.*;
        entry_batch.program = view;
        entry_batch.public_members = plan.members[first..end];

        if (body_changed or !view.type_only) try entry_batch.analysis.value.reentry(workspace, entry_batch.backing, view);

        const program = &entry_batch.program;
        const imports = if (first == end and program.expressions.kinds.len == 0 and program.contracts.expressions.len == 0) &.{} else try references.imports(owned, entry_batch.backing, program.expressions, program.contracts, entry_batch.names.functions, plan.member_ids[first..end]);
        const flags = entry_batch.analysis.value.entry_flags;
        const has_entry = !program.type_only;

        published.modules[index] = .{
            .name = identity.identity,
            .value_entry = has_entry and flags.value,
            .state_entry = has_entry and flags.state,
            .allocator_entry = has_entry and flags.allocator,
            .pending_entry = has_entry and program.stores.count() > 0,
            .constant_only = entry.constant_only,
            .io_requirement = if (flags.io) .enabled else .disabled,
            .requires_process = flags.process,
            .file = .{ .name = identity.module, .source = &.{}, .imports = imports },
        };

        published.roots[index] = program;
    }

    const initializers = try workspace.alloc(zx.ir.Program, library.store_initializers.len);

    for (initializers, library.store_initializers, published.roots[count..]) |*root, initializer, *slot| {
        const id = @backingInt(initializer.function);
        root.* = library.program;
        root.expressions = library.program.functions.expressions[id].*;
        root.contracts = library.program.functions.contracts[id].*;
        slot.* = root;
    }

    return published;
}

pub const InitializerPublication = struct {
    const ir = zx.ir;
    const Names = @import("genz").zx.modules.Names;

    file: modules.File,
    entry: modules.StoreInitializer,
    pub fn emit(output: std.mem.Allocator, backing: std.mem.Allocator, identity: []const u8, version: u32, program: *const ir.Program, names: Names, cache: ?*Cache) modules.Error!@This() {
        const published = try Identity.create(output, .Store, identity);
        var view = program.*;
        view.file_name = published.module;

        return .{
            .file = .{ .name = published.module, .source = try modules.emitBacked(output, backing, view, names, .entry, cache), .imports = &.{} },
            .entry = .{ .identity = published.identity, .schema_version = version, .module_name = published.module, .type_name = names.types[@backingInt(view.output_type)] },
        };
    }
    pub const Identity = struct {
        const entry = zx.facade.Operation(@import("generated_compiler_facade"), "PublicationName", "publication_name");
        const Kind = @FieldType(entry.ValueInput, "kind");
        identity: []const u8,
        module: []const u8,
        pub fn create(allocator: std.mem.Allocator, comptime kind: Kind, name: []const u8) std.mem.Allocator.Error!@This() {
            const width = zx.Sha256.digest_length;
            var bytes: [width + width * 2 + facade_scratch.compiler + facade_scratch.bytes(entry.ValueOutput)]u8 = undefined;
            var scratch = std.heap.FixedBufferAllocator.init(&bytes);
            const input: entry.ValueInput = .{ .kind = kind, .identity = name };

            const parts = zx.columns.invoke(entry.executeCanonical, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory => return error.OutOfMemory,
                else => unreachable,
            };

            return pack(allocator, name, parts.prefix, parts.digest);
        }
        pub fn pack(allocator: std.mem.Allocator, name: []const u8, prefix: []const u8, digest: []const u8) std.mem.Allocator.Error!@This() {
            const data = try std.mem.concat(allocator, u8, &.{ prefix, digest, name });
            const end = data.len - name.len;

            return .{ .module = data[0..end], .identity = data[end..] };
        }
    };
    pub const Result = struct { files: []modules.File, entries: []const modules.StoreInitializer };

    pub fn publishBacked(allocator: std.mem.Allocator, batch: *const Batch, initializers: []const frontend.project.compiled.StoreInitializer) modules.Error!Result {
        const count = initializers.len;
        const files = try allocator.alloc(modules.File, count);
        const entries = try allocator.alloc(modules.StoreInitializer, count);
        const rule = zx.facade.Operation(@import("generated_execution_compiler_facade"), "LibraryInitializerWorkflow", "library_initializer_workflow");
        const Input = rule.ValueInput;
        const identities = zx.memory.borrowTextColumn("identity", initializers);
        const functions = zx.memory.borrowReadColumn(zx.ir.FunctionId, "function", initializers);
        const versions = zx.memory.borrowReadColumn(u32, "schema_version", initializers);
        var arena = std.heap.ArenaAllocator.init(default_backing);

        defer arena.deinit();

        const bodies = try zx.columns.borrowAlloc(zx.facade.DerefOne(@FieldType(Input, "bodies")), arena.allocator(), &batch.program.functions);

        const planned = rule.executeCanonical(arena.allocator(), .{
            .count = count,
            .identities = zx.columns.pointer(@FieldType(Input, "identities"), &identities),
            .functions = zx.columns.pointer(@FieldType(Input, "functions"), &functions),
            .versions = zx.columns.pointer(@FieldType(Input, "versions"), &versions),
            .bodies = ptrOrVal(@FieldType(Input, "bodies"), &bodies),
            .store_mode = @fromBackingInt(@backingInt(batch.program.store_mode)),
        }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        for (planned, files, entries) |row, *file, *entry| {
            const identity = try Identity.pack(allocator, row.identity, row.prefix, row.digest);
            var scratch = std.heap.ArenaAllocator.init(default_backing);

            defer scratch.deinit();

            var local = batch.*;

            local.program.exports = &.{};

            if (row.body) |view| try frontend.applyFunctionBody(scratch.allocator(), &local.program, view);

            local.program.file_name = identity.module;

            try local.analysis.value.reentry(scratch.allocator(), local.backing, local.program);

            const imports = if (local.program.expressions.kinds.len == 0 and local.program.contracts.expressions.len == 0) &.{} else try references.imports(allocator, local.backing, local.program.expressions, local.program.contracts, local.names.functions, &.{});
            file.* = .{ .name = identity.module, .source = try local.emit(allocator, .entry), .imports = imports };
            entry.* = .{ .identity = identity.identity, .schema_version = row.schema_version, .module_name = identity.module, .type_name = local.names.types[@backingInt(local.program.output_type)] };
        }

        return .{ .files = files, .entries = entries };
    }
};

pub const Gateway = struct {
    const generating = @import("genz");
    const File = modules.File;
    pub const Options = struct { routes: []const Route, listen: []const u8, max_header_bytes: u32, max_body_bytes: u32 };
    pub const Route = generating.gateway.Route;
    const RouteError = std.mem.Allocator.Error || error{MissingGatewayService};

    /// Gateway analysis and library linking both publish services in input order.
    pub fn bindRoutes(allocator: std.mem.Allocator, definition: anytype, exports: []const Export) RouteError![]const Route {
        const route_rule = zx.facade.OperationWith(@import("generated_compiler_facade"), "GatewayRoutePublish", "gateway_route_publish", .{ .wrap_out = true });
        const rows = definition.routes;
        const Method = @typeInfo(@FieldType(std.meta.Child(@TypeOf(rows)), "method")).optional.child;

        const names = comptime block: {
            const fields = std.meta.fieldNames(Method);
            var result: [fields.len][]const u8 = undefined;

            for (fields) |name| result[@backingInt(@field(Method, name))] = name;

            break :block result;
        };

        var scratch = std.heap.ArenaAllocator.init(default_backing);

        defer scratch.deinit();

        const columns = memory.borrowReadFields(.{ .paths = "path", .services = "service_index" }, rows);
        const methods = memory.borrowOptionalU8Column("method", rows);
        const route_names = memory.borrowTextColumn("service", rows);
        const export_names = memory.borrowTextColumn("name", exports);
        const Input = route_rule.ValueInput;
        const Services = zx.facade.DerefOne(@FieldType(Input, "services"));

        var data: zx.facade.DerefOne(@FieldType(Input, "routes")) = undefined;

        columns.fill(&data);

        data.methods = zx.columns.pointer(@FieldType(@TypeOf(data), "methods"), &methods);
        data.method_names = &names;

        const services_val: Services = .{ .routes = zx.columns.pointer(@FieldType(Services, "routes"), &route_names), .first_routes = definition.service_routes, .exports = zx.columns.pointer(@FieldType(Services, "exports"), &export_names), .export_count = exports.len };

        const published = (route_rule.executeCanonical(scratch.allocator(), .{
            .services = ptrOrVal(@FieldType(Input, "services"), &services_val),
            .routes = ptrOrVal(@FieldType(Input, "routes"), &data),
        }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        }) orelse return error.MissingGatewayService;

        return zx.columns.bridge([]const Route, allocator, published);
    }
    pub fn create(result: *const Library, bundle: *Bundle, options: Gateway.Options) !modules.Bundle {
        const generated = try assemble(&bundle.arena, bundle, result, options);

        bundle.* = undefined;

        return generated;
    }
    pub fn empty(allocator: std.mem.Allocator, options: Gateway.Options) !modules.Bundle {
        var arena = std.heap.ArenaAllocator.init(allocator);

        errdefer arena.deinit();

        return assemble(&arena, null, null, options);
    }

    const rule = zx.facade.Operation(@import("generated_execution_compiler_facade"), "GatewayBundle", "gateway_bundle");
    const Request = rule.ValueInput;
    const LibraryField = @typeInfo(@FieldType(Request, "library")).optional.child;
    const Bindings = zx.facade.DerefOne(LibraryField);
    const BindingError = name_generator.Error || error{ UnsupportedHostReference, InvalidModule, ConflictingStore, MissingInitializer, InvalidInitializer };
    fn assemble(arena: *std.heap.ArenaAllocator, bundle: ?*const Bundle, library: ?*const Library, options: Gateway.Options) BindingError!modules.Bundle {
        var scratch = std.heap.ArenaAllocator.init(default_backing);

        defer scratch.deinit();

        const owned = arena.allocator();
        const existing = if (bundle) |value| value.modules else &.{};
        const facades = if (bundle) |value| value.public_modules else &.{};
        const ExistingField = @typeInfo(@FieldType(Request, "existing")).optional.child;
        const FacadesField = @typeInfo(@FieldType(Request, "facades")).optional.child;
        const Columns = zx.facade.DerefOne(ExistingField);
        const existing_cols = memory.borrowReadFields(.{ .names = "name", .sources = "source", .imports = "imports" }, existing).bind(Columns);
        const public_names = memory.borrowNestedColumn([]const u8, &.{ "file", "name" }, facades);
        const public_sources = memory.borrowNestedColumn([]const u8, &.{ "file", "source" }, facades);
        const public_imports = memory.borrowNestedColumn([]const []const u8, &.{ "file", "imports" }, facades);

        const facade_cols: Columns = .{
            .count = facades.len,
            .names = zx.columns.pointer(@FieldType(Columns, "names"), &public_names),
            .sources = zx.columns.pointer(@FieldType(Columns, "sources"), &public_sources),
            .imports = zx.columns.pointer(@FieldType(Columns, "imports"), &public_imports),
        };

        const RoutesField = @FieldType(Request, "routes");

        var input: Request = .{
            .library = null,
            .facade_count = facades.len,
            .routes = if (comptime @typeInfo(std.meta.Elem(RoutesField)) == .pointer) try zx.columns.pointers(RoutesField, scratch.allocator(), options.routes) else try zx.columns.bridge(RoutesField, scratch.allocator(), options.routes),
            .listen = options.listen,
            .max_header_bytes = options.max_header_bytes,
            .max_body_bytes = options.max_body_bytes,
            .existing = ptrOrVal(ExistingField, &existing_cols),
            .facades = ptrOrVal(FacadesField, &facade_cols),
        };

        const emitted = if (library) |value| try bindAndRender(owned, arena.child_allocator, bundle.?, value, &input) else try render(owned, &input);

        switch (emitted.status) {
            .Valid => {},
            inline else => |status| return @field(BindingError, @tagName(status)),
        }

        if (emitted.invalid_route) @panic("invalid Gateway method group");

        const published = emitted.published orelse return error.OutOfMemory;
        const files = try owned.alloc(File, published.modules.len);

        for (published.modules, files) |item, *slot| slot.* = .{ .name = item.name, .source = item.source, .imports = item.imports };

        return .{
            .arena = arena.*,
            .entry = .{ .name = published.entry.name, .source = published.entry.source, .imports = published.entry.imports },
            .modules = files,
            .types = if (bundle) |value| value.types else "",
            .type_names = if (bundle) |value| value.type_names else &.{},
            .native_modules = if (bundle) |value| value.native_modules else .{},
            .store_initializers = if (bundle) |value| value.store_initializers else &.{},
        };
    }
    fn bindAndRender(owned: std.mem.Allocator, backing: std.mem.Allocator, bundle: *const Bundle, library: *const Library, input: *Request) BindingError!rule.ValueOutput {
        if (library.exports.len != bundle.public_modules.len) return error.InvalidModule;

        const independent = true;
        const identities = try name_generator.create(owned, backing, library.program, library.nominal_types);
        const Members = zx.facade.DerefOne(@FieldType(Bindings, "members"));
        const initializers = modules.borrowInitializers(bundle.store_initializers);
        const types = zx.ir.TypeTable.borrow(zx.facade.DerefOne(@FieldType(Bindings, "types")), library.program.types);
        var scratch = std.heap.ArenaAllocator.init(backing);

        defer scratch.deinit();

        const functions = try zx.columns.borrowAlloc(zx.facade.DerefOne(@FieldType(Bindings, "functions")), scratch.allocator(), &library.program.functions);
        const export_names = memory.borrowTextColumn("name", library.exports);
        const facade_names = memory.borrowTextColumn("name", bundle.public_modules);
        const facade_file_names = memory.borrowNestedColumn([]const u8, &.{ "file", "name" }, bundle.public_modules);
        const facade_functions = memory.borrowOptionalU32Column("function", library.exports);
        const facade_io = memory.borrowReadColumn(IoRequirement, "io_requirement", bundle.public_modules);
        const facade_process = memory.borrowReadColumn(bool, "requires_process", bundle.public_modules);

        const members: Members = .{
            .export_names = zx.columns.pointer(@FieldType(Members, "export_names"), &export_names),
            .names = zx.columns.pointer(@FieldType(Members, "names"), &facade_names),
            .file_names = zx.columns.pointer(@FieldType(Members, "file_names"), &facade_file_names),
            .functions = zx.columns.pointer(@FieldType(Members, "functions"), &facade_functions),
            .io_requirement = zx.columns.pointer(@FieldType(Members, "io_requirement"), &facade_io),
            .requires_process = zx.columns.pointer(@FieldType(Members, "requires_process"), &facade_process),
            .count = library.exports.len,
        };

        const init_bound = initializers.bind(zx.facade.DerefOne(@FieldType(Bindings, "initializers")));

        const binding: Bindings = .{
            .types = ptrOrVal(@FieldType(Bindings, "types"), &types),
            .type_names = identities.types,
            .functions = ptrOrVal(@FieldType(Bindings, "functions"), &functions),
            .members = ptrOrVal(@FieldType(Bindings, "members"), &members),
            .initializers = ptrOrVal(@FieldType(Bindings, "initializers"), &init_bound),
            .independent = independent,
        };

        input.library = ptrOrVal(LibraryField, &binding);

        return render(owned, input);
    }
    fn render(owned: std.mem.Allocator, input: *const Request) std.mem.Allocator.Error!rule.ValueOutput {
        return rule.executeCanonical(owned, input.*) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => @panic("invalid Gateway entry AST"),
        };
    }
};

pub const store_initializers = struct {
    const names = @import("genz").zx.names;
    const selector = zx.facade.Operation(@import("generated_compiler_facade"), "StoreInitializerSelection", "store_initializer_selection");
    const workflow = zx.facade.Operation(@import("generated_execution_compiler_facade"), "ApplicationInitializerWorkflow", "application_initializer_workflow");
    const Selection = selector.ValueInput;
    const StepInput = workflow.ValueInput;
    const Candidate = zx.facade.DerefOne(std.meta.Elem(@FieldType(StepInput, "candidates")));
    const ValidationStorage = frontend.ir_validation_input.Storage(zx.facade.DerefOne(@FieldType(Candidate, "validation")));
    pub const Initializer = frontend.project.SourceStoreInitializer;
    pub const Options = struct {
        analysis: *const frontend.AnalysisResult,
        initializers: []const Initializer = &.{},
        borrowed_initializers: []const Initializer.Borrowed = &.{},
        cache: ?*Cache = null,
    };

    pub const Error = modules.Error || error{ InvalidInitializer, DuplicateInitializer, MissingInitializer };

    pub fn append(bundle: *modules.Bundle, options: store_initializers.Options) store_initializers.Error!void {
        if (options.analysis.value != .ir or bundle.store_initializers.len != 0) return error.InvalidInitializer;

        const application = &options.analysis.value.ir;
        const backing = bundle.arena.child_allocator;
        const owned = bundle.arena.allocator();
        var scratch_arena = std.heap.ArenaAllocator.init(backing);

        defer scratch_arena.deinit();

        const scratch = scratch_arena.allocator();
        const expected = try names.createTypes(owned, backing, application, options.analysis.nominal_types);
        const paths = application.stores.paths;
        const path_keys = memory.borrowTextSlice(paths);
        const linked_inits = options.analysis.store_initializers;
        const init_keys = memory.borrowTextColumn("identity", linked_inits);
        const init_fns = memory.borrowReadColumn(zx.ir.FunctionId, "function", linked_inits);
        const SourcesVal = zx.facade.DerefOne(@FieldType(Selection, "sources"));
        const CandidatesVal = zx.facade.DerefOne(@FieldType(Selection, "candidates"));
        const sources_val: SourcesVal = .{ .owned = options.initializers.len, .borrowed = options.borrowed_initializers.len, .files = bundle.modules.len, .maximum = std.math.maxInt(usize) };
        const candidates_val: CandidatesVal = .{ .keys = zx.columns.pointer(@FieldType(CandidatesVal, "keys"), &init_keys), .count = linked_inits.len, .functions = zx.columns.pointer(@FieldType(CandidatesVal, "functions"), &init_fns), .function_count = application.functions.count(), .externals = application.functions.externals };

        const selected = selector.executeCanonical(scratch, .{
            .sources = ptrOrVal(@FieldType(Selection, "sources"), &sources_val),
            .paths = paths,
            .path_keys = zx.columns.pointer(@FieldType(Selection, "path_keys"), &path_keys),
            .candidates = ptrOrVal(@FieldType(Selection, "candidates"), &candidates_val),
        }) catch |err| return failure(err);

        switch (selected.status) {
            .Ready => {},
            .Invalid => return error.InvalidInitializer,
            .Overflow => return error.OutOfMemory,
        }

        const count: usize = @intCast(selected.count);
        const sources = try scratch.alloc(Initializer.Borrowed, count);
        const linked_progs = try scratch.alloc(zx.ir.Program, selected.indices.len);
        const candidates = try scratch.alloc(Candidate, count);
        const validations = try scratch.alloc(ValidationStorage, count);

        for (options.initializers, 0..) |*init, i| sources[i] = init.borrow();

        @memcpy(sources[options.initializers.len..][0..options.borrowed_initializers.len], options.borrowed_initializers);

        for (selected.indices, linked_progs, sources[options.initializers.len + options.borrowed_initializers.len ..]) |idx, *prog, *dst| {
            const initial = linked_inits[@intCast(idx)];

            prog.* = model.program(application.types, application.functions, .{});

            try model.applyEntry(scratch, prog, initial.function, false);

            prog.functions = .{};
            dst.* = .{ .identity = initial.identity, .schema_version = initial.schema_version, .program = prog };
        }

        for (sources, validations, candidates) |src, *val, *cand| {
            try val.init(scratch, src.program, .{});

            cand.* = .{ .identity = src.identity, .type_id = @backingInt(src.program.output_type), .names = try names.typeNamesIn(scratch, src.program, options.analysis.nominal_types), .validation = ptrOrVal(@FieldType(Candidate, "validation"), &val.input) };
        }

        const CandidatesField = @FieldType(StepInput, "candidates");

        const status = workflow.executeCanonical(scratch, .{
            .expected = expected,
            .paths = paths,
            .types = application.stores.types,
            .candidates = if (comptime @typeInfo(std.meta.Elem(CandidatesField)) == .pointer) try zx.columns.pointers(CandidatesField, scratch, candidates) else candidates,
        }) catch |err| return failure(err);

        switch (status) {
            .Ready => {},
            .Overflow => return error.OutOfMemory,
            inline else => |code| return @field(store_initializers.Error, @tagName(code)),
        }

        const files = try owned.alloc(modules.File, @intCast(selected.file_count));
        const entries = try owned.alloc(modules.StoreInitializer, count);

        @memcpy(files[0..bundle.modules.len], bundle.modules);

        for (sources, 0..) |src, row| {
            const published = try InitializerPublication.emit(owned, backing, src.identity, src.schema_version, src.program, .{ .types = expected, .functions = &.{} }, options.cache);

            files[bundle.modules.len + row] = published.file;
            entries[row] = published.entry;
        }

        bundle.modules = files;
        bundle.store_initializers = entries;
    }

    fn failure(err: anyerror) store_initializers.Error {
        return switch (err) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
            error.InvalidInitializer, error.InvalidAnalysis, error.ConflictingFunction, error.InvalidNames, error.InvalidFunction, error.MissingNominalOrigin, error.InvalidNominalOrigin => @errorCast(err),
            else => unreachable,
        };
    }
};
