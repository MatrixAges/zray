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
    fn fromOptional(value: ?bool) IoRequirement {
        return if (value) |enabled| if (enabled) .enabled else .disabled else .unknown;
    }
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
    if (frontend.checks_internal_ir) {
        try validation.validate(allocator, library.graph());
    } else {
        try validation.validateHeader(&library.program, library.exports.len);
    }

    var arena = std.heap.ArenaAllocator.init(output);

    errdefer arena.deinit();

    var publication_arena = std.heap.ArenaAllocator.init(default_backing);

    defer publication_arena.deinit();

    const owned = arena.allocator();
    const workspace = publication_arena.allocator();
    const program = try @import("genz").zx.prepareWithWorkspace(workspace, allocator, library.program);
    const publication = try planPublication(workspace, library.exports, program.functions.count(), program.type_only);
    const manifest_digest = manifestDigest(library);
    const keeps_memo = if (cache) |store| store.keeps_memo else false;
    var loaded = if (keeps_memo) null else try Cache.loadMemoFor(cache, default_backing, manifest_digest);

    defer if (loaded) |*value| value.deinit();

    if (keeps_memo) cache.?.setManifestDigest(manifest_digest);

    const memo = if (loaded) |*value| value else if (keeps_memo) try cache.?.keepMemo() else null;
    const Analysis = @import("genz").zx.modules.Analysis;

    var batch = initialized: {
        var analysis = if (concurrent_analysis)
            try Analysis.createRememberedConcurrent(allocator, program, publication.roots, memo)
        else
            try Analysis.createRemembered(allocator, program, publication.roots, memo);

        errdefer analysis.deinit();

        // Use the capabilities already discovered by the analysis.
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
    const public_modules = entries.modules;
    const public_batches = entries.batches;
    const graph = try references.plan(workspace, allocator, program.functions, entries.roots, publication.member_ids);
    const units = try modules.publishFunctionUnits(workspace, graph, publication.regular, batch.analysis.value.value.values);
    const type_ast = if (file_imports) try @import("genz").zx.modules.typeDeclarations(workspace, batch.backing, program, identities, batch.analysis.value) else null;
    const type_decls = if (type_ast) |*a| try @import("output.zig").tree.extractRawSource(owned, a) else null;
    const type_source = if (type_ast) |a| try owned.dupe(u8, a.text) else try batch.emit(owned, .types);

    for (public_modules, public_batches) |*facade, *entry_batch| {
        facade.file.source = try entry_batch.emit(owned, .entry);
    }

    const initializers = try InitializerPublication.publishBacked(owned, &batch, library.store_initializers);
    var support: std.ArrayList(modules.File) = .fromOwnedSlice(initializers.files);
    var state: modules.state.Bindings = .{ .allocator = owned, .temporary = workspace, .initializers = initializers.entries, .cache = cache };

    if (file_imports) for (public_modules, entries.roots[0..public_modules.len]) |*facade, root| {
        if (root.stores.count() == 0) continue;

        // Internal orchestration can retain values borrowed from its host.
        const companion = try modules.state.bind(&state, root, identities, .{ .io = facade.io_requirement == .enabled, .process = facade.requires_process }, facade.file.name, false);

        facade.state_companion = companion.name;

        try support.append(owned, companion);
    };

    const native_modules = try modules.nativeModules(owned, program);
    const files = try modules.functionFilesFrom(owned, &batch, units, native_modules.import_names, support.items);
    const sig_ast = if (options.signatures) try @import("genz").zx.modules.functionSignatureDeclarations(workspace, batch.backing, program, identities, batch.analysis.value, units) else null;
    const sig_decls = if (sig_ast) |*a| try @import("output.zig").tree.extractRawSource(owned, a) else null;

    return .{
        .arena = arena,
        .public_modules = public_modules,
        .types = type_source,
        .type_declarations = type_decls,
        .signatures = if (sig_ast) |a| try owned.dupe(u8, a.text) else null,
        .signature_declarations = sig_decls,
        .modules = files,
        .type_names = if (options.type_names) try modules.typeNamesAnalyzed(owned, batch.backing, program, identities, batch.analysis.value.value.state) else &.{},
        .native_modules = native_modules,
        .store_initializers = initializers.entries,
    };
}

fn manifestDigest(library: *const model.Result) [32]u8 {
    var hasher = zx.Sha256.init(.{});

    hasher.update("zxc.uniqueness.memo\x00");
    hasher.update(library.program.file_name);
    hasher.update(&.{0});

    for (library.exports) |item| {
        hasher.update(item.name);
        hasher.update(&.{0});
        hasher.update(item.path);
        hasher.update(&.{0});
    }

    if (library.exports.len == 0) {
        for (library.program.functions.files) |file| {
            hasher.update(file);
            hasher.update(&.{0});
        }
    }

    var digest: [32]u8 = undefined;

    hasher.final(&digest);

    return digest;
}

pub const PublicationPlan = struct {
    roots: []const FunctionId,
    member_ids: []const FunctionId,
    members: []PublicMember,
    ends: []const u64,
    regular: []const u8,
    constant_only: []const bool = &.{},
};

fn planPublication(workspace: std.mem.Allocator, exports: []const Export, function_count: usize, type_only: bool) std.mem.Allocator.Error!PublicationPlan {
    const ids = memory.borrowListColumn(?u32, "members", "id", exports);
    const rule = zx.facade.Operation(@import("generated_compiler_facade"), "LibraryPublication", "library_publication");
    const Input = std.meta.Child(rule.Input);
    const Source = std.meta.Child(@FieldType(Input, "source"));
    const defaults = memory.borrowOptionalU32Column("function", exports);
    const names = memory.borrowListColumn([]const u8, "members", "name", exports);
    const types = memory.borrowListColumn([]const u8, "types", "name", exports);
    const constants = memory.borrowListColumn([]const u8, "constants", "name", exports);

    const input: Input = .{
        .function_count = function_count,
        .types = zx.columns.pointer(@FieldType(Input, "types"), &types),
        .constants = zx.columns.pointer(@FieldType(Input, "constants"), &constants),
        .type_only = type_only,
        .source = &Source{
            .count = exports.len,
            .defaults = zx.columns.pointer(@FieldType(Source, "defaults"), &defaults),
            .member_ids = zx.columns.pointer(@FieldType(Source, "member_ids"), &ids),
            .member_names = zx.columns.pointer(@FieldType(Source, "member_names"), &names),
        },
    };

    const collected = rule.executeIn(workspace, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    const members = try workspace.alloc(PublicMember, collected.member_ids.len);

    for (members, collected.member_ids, collected.member_names) |*member, id, name| {
        member.* = .{ .function = @fromBackingInt(id), .name = name };
    }

    return .{
        .roots = @ptrCast(collected.roots),
        .member_ids = @ptrCast(collected.member_ids),
        .members = members,
        .ends = collected.ends,
        .regular = collected.regular,
        .constant_only = collected.constant_only,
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

const Published = struct {
    modules: []PublicModule,
    batches: []Batch,
    roots: []*const zx.ir.Program,
};

const Entries = struct {
    owned: std.mem.Allocator,
    workspace: std.mem.Allocator,
    batch: *const Batch,
    plan: PublicationPlan,
    published: Published,
};

fn publishEntries(owned: std.mem.Allocator, workspace: std.mem.Allocator, library: *const Library, batch: *const Batch, plan: PublicationPlan, file_imports: bool) Error!Published {
    const count = library.exports.len;

    const frame: Entries = .{
        .owned = owned,
        .workspace = workspace,
        .batch = batch,
        .plan = plan,
        .published = .{
            .modules = try owned.alloc(PublicModule, count),
            .batches = try workspace.alloc(Batch, count),
            .roots = try workspace.alloc(*const zx.ir.Program, count + library.store_initializers.len),
        },
    };

    {
        const rule = zx.facade.Operation(@import("generated_execution_compiler_facade"), "LibraryPublishEntries", "library_publish_entries");
        const Input = std.meta.Child(rule.Input);
        const names = memory.borrowTextColumn("name", library.exports);
        const defaults = memory.borrowOptionalU32Column("function", library.exports);
        const functions = zx.columns.borrow(std.meta.Child(@FieldType(Input, "functions")), &library.program.functions);

        const entries = rule.executeIn(workspace, &.{
            .ends = plan.ends,
            .constant_only = plan.constant_only,
            .names = @ptrCast(&names),
            .defaults = @ptrCast(&defaults),
            .functions = &functions,
            .file_imports = file_imports,
        }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        for (entries, 0..) |entry, index| {
            var view = try library.moduleMetadata(index);
            const body_changed = entry.selected != null or entry.forwarded != null;

            if (entry.selected) |body| frontend.applyFunctionBody(&view, body);
            if (entry.forwarded) |body| try frontend.applyForwardedBody(workspace, &view, body);

            const identity = try InitializerPublication.Identity.pack(owned, entry.name, entry.prefix, entry.digest);

            try publishEntry(&frame, index, @intCast(entry.first), @intCast(entry.end), entry.constant_only, identity, view, body_changed);
        }
    }

    // Initializers are entry bodies too. Only their callees need standalone files.
    const initializers = try workspace.alloc(zx.ir.Program, library.store_initializers.len);

    for (initializers, library.store_initializers, frame.published.roots[count..]) |*root, initializer, *slot| {
        const id = @backingInt(initializer.function);
        root.* = library.program;
        root.expressions = library.program.functions.expressions[id].*;
        root.contracts = library.program.functions.contracts[id].*;
        slot.* = root;
    }

    return frame.published;
}

fn publishEntry(frame: *const Entries, index: usize, first: usize, end: usize, constant_only: bool, identity: InitializerPublication.Identity, view: zx.ir.Program, body_changed: bool) std.mem.Allocator.Error!void {
    const batch = &frame.published.batches[index];
    batch.* = frame.batch.*;
    batch.program = view;
    batch.public_members = frame.plan.members[first..end];

    if (body_changed or !view.type_only) try batch.analysis.value.reentry(frame.workspace, batch.backing, view);

    const program = &batch.program;

    const imports = if (first == end and program.expressions.kinds.len == 0 and program.contracts.expressions.len == 0)
        &.{}

    else
        try references.imports(frame.owned, batch.backing, program.expressions, program.contracts, batch.names.functions, frame.plan.member_ids[first..end]);

    const analysis = &batch.analysis.value;
    const has_entry = !program.type_only;

    frame.published.modules[index] = .{
        .name = identity.identity,
        .value_entry = has_entry and analysis.hasValueEntry(),
        .state_entry = has_entry and analysis.hasStateEntry(program.*),
        .allocator_entry = has_entry and analysis.hasAllocatorEntry(),
        .pending_entry = has_entry and program.stores.count() > 0,
        .constant_only = constant_only,
        .io_requirement = .fromOptional(analysis.entry_flags.io),
        .requires_process = analysis.entry_flags.process,
        .file = .{ .name = identity.module, .source = &.{}, .imports = imports },
    };

    frame.published.roots[index] = program;
}

pub const InitializerPublication = struct {
    const ir = zx.ir;
    const Names = @import("genz").zx.modules.Names;

    file: modules.File,
    entry: modules.StoreInitializer,
    pub fn emit(output: std.mem.Allocator, backing: std.mem.Allocator, identity: []const u8, version: u32, program: *const ir.Program, names: Names, cache: ?*Cache) modules.Error!@This() {
        return emitPrepared(output, backing, try Identity.create(output, .Store, identity), version, program, names, cache);
    }
    pub fn emitPrepared(output: std.mem.Allocator, backing: std.mem.Allocator, published: Identity, version: u32, program: *const ir.Program, names: Names, cache: ?*Cache) modules.Error!@This() {
        var view = program.*;
        view.file_name = published.module;
        const source = try modules.emitBacked(output, backing, view, names, .entry, cache);

        return result(published, version, source, &.{}, names.types[@backingInt(view.output_type)]);
    }
    fn result(published: Identity, version: u32, source: []const u8, imports: []const []const u8, type_name: []const u8) @This() {
        return .{
            .file = .{ .name = published.module, .source = source, .imports = imports },
            .entry = .{ .identity = published.identity, .schema_version = version, .module_name = published.module, .type_name = type_name },
        };
    }
    pub const Identity = struct {
        const entry = zx.facade.Operation(@import("generated_compiler_facade"), "PublicationName", "publication_name");
        const Kind = @FieldType(std.meta.Child(entry.Input), "kind");
        const Self = @This();
        identity: []const u8,
        module: []const u8,
        pub fn create(allocator: std.mem.Allocator, comptime kind: Kind, name: []const u8) std.mem.Allocator.Error!Self {
            const width = zx.Sha256.digest_length;
            var bytes: [width + width * 2 + facade_scratch.compiler + facade_scratch.bytes(std.meta.Child(entry.Output))]u8 = undefined;
            var scratch = std.heap.FixedBufferAllocator.init(&bytes);
            const input: std.meta.Child(entry.Input) = .{ .kind = kind, .identity = name };

            const parts = zx.columns.invoke(entry.executeIn, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory => return error.OutOfMemory,
                else => unreachable,
            };

            return pack(allocator, name, parts.prefix, parts.digest);
        }
        pub fn pack(allocator: std.mem.Allocator, name: []const u8, prefix: []const u8, digest: []const u8) std.mem.Allocator.Error!Self {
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

        {
            const rule = zx.facade.Operation(@import("generated_execution_compiler_facade"), "LibraryInitializerWorkflow", "library_initializer_workflow");
            const Input = std.meta.Child(rule.Input);
            const identities = zx.memory.borrowTextColumn("identity", initializers);
            const functions = zx.memory.borrowReadColumn(zx.ir.FunctionId, "function", initializers);
            const versions = zx.memory.borrowReadColumn(u32, "schema_version", initializers);
            var arena = std.heap.ArenaAllocator.init(default_backing);

            defer arena.deinit();

            const bodies = zx.columns.borrow(std.meta.Child(@FieldType(Input, "bodies")), &batch.program.functions);

            const planned = rule.executeIn(arena.allocator(), &.{
                .count = count,
                .identities = @ptrCast(&identities),
                .functions = @ptrCast(&functions),
                .versions = @ptrCast(&versions),
                .bodies = &bodies,
                .store_mode = @fromBackingInt(@backingInt(batch.program.store_mode)),
            }) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
                else => unreachable,
            };

            for (planned, files, entries) |row, *file, *entry| {
                const identity = try Identity.pack(allocator, row.identity, row.prefix, row.digest);
                const published = try emitFromBatch(allocator, batch, identity, row.schema_version, row.body);
                file.* = published.file;
                entry.* = published.entry;
            }
        }

        return .{ .files = files, .entries = entries };
    }
    fn emitFromBatch(allocator: std.mem.Allocator, parent: *const Batch, identity: Identity, version: u32, body: anytype) modules.Error!@This() {
        var scratch = std.heap.ArenaAllocator.init(default_backing);

        defer scratch.deinit();

        var batch = parent.*;
        batch.program.file_name = identity.module;
        batch.program.exports = &.{};

        {
            if (body) |view| frontend.applyFunctionBody(&batch.program, view);

            batch.program.file_name = identity.module;
        }

        try batch.analysis.value.reentry(scratch.allocator(), batch.backing, batch.program);

        const source = try batch.emit(allocator, .entry);
        const imports = if (batch.program.expressions.kinds.len == 0 and batch.program.contracts.expressions.len == 0) &.{} else try references.imports(allocator, batch.backing, batch.program.expressions, batch.program.contracts, batch.names.functions, &.{});

        return result(identity, version, source, imports, batch.names.types[@backingInt(batch.program.output_type)]);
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
        const Input = std.meta.Child(route_rule.Input);
        var data: std.meta.Child(@FieldType(Input, "routes")) = undefined;

        columns.fill(&data);

        data.methods = @ptrCast(&methods);
        data.method_names = &names;

        const input: Input = .{
            .services = &.{
                .routes = @ptrCast(&route_names),
                .first_routes = definition.service_routes,
                .exports = @ptrCast(&export_names),
                .export_count = exports.len,
            },
            .routes = &data,
        };

        const published = (route_rule.executeIn(scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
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
    const Request = std.meta.Child(rule.Input);
    const Bindings = std.meta.Child(@typeInfo(@FieldType(Request, "library")).optional.child);
    const BindingError = name_generator.Error || error{ UnsupportedHostReference, InvalidModule, ConflictingStore, MissingInitializer, InvalidInitializer };
    fn assemble(arena: *std.heap.ArenaAllocator, bundle: ?*const Bundle, library: ?*const Library, options: Gateway.Options) BindingError!modules.Bundle {
        var scratch = std.heap.ArenaAllocator.init(default_backing);

        defer scratch.deinit();

        const temporary = scratch.allocator();
        const owned = arena.allocator();
        const existing = if (bundle) |value| value.modules else &.{};
        const facades = if (bundle) |value| value.public_modules else &.{};

        var input: Request = .{
            .library = null,
            .facade_count = facades.len,
            .routes = try zx.columns.pointers(@FieldType(Request, "routes"), temporary, options.routes),
            .listen = options.listen,
            .max_header_bytes = options.max_header_bytes,
            .max_body_bytes = options.max_body_bytes,
            .views = null,
        };

        const emitted = if (library) |value|
            try bindAndRender(temporary, owned, arena.child_allocator, bundle.?, value, &input)
        else
            try render(temporary, &input);

        switch (emitted.status) {
            .Valid => {},
            inline else => |status| return @field(BindingError, @tagName(status)),
        }

        if (emitted.invalid_route) @panic("invalid Gateway method group");

        const publication = zx.facade.Operation(@import("generated_execution_compiler_facade"), "PublishGatewayFiles", "publish_gateway_files");
        const layout = emitted.files orelse return error.OutOfMemory;
        const Publication = std.meta.Child(publication.Input);
        const Columns = std.meta.Child(@FieldType(Publication, "existing"));
        const fields = .{ .names = "name", .sources = "source", .imports = "imports" };
        const installed = memory.borrowReadFields(fields, existing);
        const public_names = memory.borrowNestedColumn([]const u8, &.{ "file", "name" }, facades);
        const public_sources = memory.borrowNestedColumn([]const u8, &.{ "file", "source" }, facades);
        const public_imports = memory.borrowNestedColumn([]const []const u8, &.{ "file", "imports" }, facades);

        const published = publication.executeIn(owned, &.{
            .existing = &installed.bind(Columns),
            .facades = &.{
                .count = facades.len,
                .names = zx.columns.pointer(@FieldType(Columns, "names"), &public_names),
                .sources = zx.columns.pointer(@FieldType(Columns, "sources"), &public_sources),
                .imports = zx.columns.pointer(@FieldType(Columns, "imports"), &public_imports),
            },
            .rendered = layout,
        }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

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
    fn bindAndRender(temporary: std.mem.Allocator, owned: std.mem.Allocator, backing: std.mem.Allocator, bundle: *const Bundle, library: *const Library, input: *Request) BindingError!rule.Output {
        if (library.exports.len != bundle.public_modules.len) return error.InvalidModule;

        const independent = try frontend.storesOwnValues(backing, library.program);
        const identities = try name_generator.create(owned, backing, library.program, library.nominal_types);
        const Members = std.meta.Child(@FieldType(Bindings, "members"));
        const Types = std.meta.Child(@FieldType(Bindings, "types"));
        const Functions = std.meta.Child(@FieldType(Bindings, "functions"));
        const Initializers = std.meta.Child(@FieldType(Bindings, "initializers"));
        const initializers = modules.borrowInitializers(bundle.store_initializers);
        const types = zx.ir.TypeTable.borrow(Types, library.program.types);
        const functions = zx.columns.borrow(Functions, &library.program.functions);
        const export_names = memory.borrowTextColumn("name", library.exports);
        const facade_names = memory.borrowTextColumn("name", bundle.public_modules);
        const facade_file_names = memory.borrowNestedColumn([]const u8, &.{ "file", "name" }, bundle.public_modules);
        const facade_functions = memory.borrowOptionalU32Column("function", library.exports);
        const facade_io = memory.borrowReadColumn(IoRequirement, "io_requirement", bundle.public_modules);
        const facade_process = memory.borrowReadColumn(bool, "requires_process", bundle.public_modules);

        const members: Members = .{
            .export_names = @ptrCast(&export_names),
            .names = @ptrCast(&facade_names),
            .file_names = zx.columns.pointer(@FieldType(Members, "file_names"), &facade_file_names),
            .functions = @ptrCast(&facade_functions),
            .io_requirement = @ptrCast(&facade_io),
            .requires_process = @ptrCast(&facade_process),
            .count = library.exports.len,
        };

        const binding: Bindings = .{
            .types = &types,
            .type_names = identities.types,
            .functions = &functions,
            .members = &members,
            .initializers = &initializers.bind(Initializers),
            .independent = independent,
        };

        input.library = &binding;

        return render(temporary, input);
    }

    fn render(temporary: std.mem.Allocator, input: *const Request) std.mem.Allocator.Error!rule.Output {
        const first = rule.executeIn(temporary, input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => @panic("invalid Gateway entry AST"),
        };

        const columns = first.requested orelse return first;
        const state = generating.zx.state;
        const ViewsType = std.meta.Child(@typeInfo(@FieldType(Request, "views")).optional.child);
        const Objects = std.meta.Child(@FieldType(ViewsType, "objects"));
        var objects = state.ObjectColumns.fromBindings(columns.modules, columns.writable, columns.independent);
        const view = objects.bind(Objects);
        const views_val: ViewsType = .{ .objects = &view, .state = null };
        var next_input = input.*;

        next_input.views = &views_val;

        return rule.executeIn(temporary, &next_input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => @panic("invalid Gateway entry AST"),
        };
    }
};

pub const store_initializers = struct {
    const names = @import("genz").zx.names;
    const workflow = zx.facade.Operation(@import("generated_execution_compiler_facade"), "ApplicationInitializerWorkflow", "application_initializer_workflow");
    const StepInput = std.meta.Child(workflow.Input);
    const Input = std.meta.Child(@FieldType(StepInput, "input"));
    const Plan = std.meta.Child(@FieldType(Input, "plan"));
    const Candidate = std.meta.Child(@typeInfo(@FieldType(StepInput, "candidate")).optional.child);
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
        var scratch = std.heap.ArenaAllocator.init(bundle.arena.child_allocator);
        var buffer: [4096]u8 = undefined;
        var buffered = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        var frame: Application = .{
            .options = options,
            .application = application,
            .owned = bundle.arena.allocator(),
            .scratch = scratch.allocator(),
            .name_workspace = .init(bundle.arena.child_allocator),
            .existing = bundle.modules,
        };

        defer frame.name_workspace.deinit();

        try frame.prepare();

        const input: Input = .{
            .plan = &frame.plan,
            .paths = application.stores.paths,
            .types = application.stores.types,
        };

        var cursor: @FieldType(StepInput, "cursor") = null;

        while (true) {
            const step_input: StepInput = .{
                .input = &input,
                .cursor = cursor,
                .candidate = if (frame.candidate) |*value| value else null,
            };

            const step = workflow.executeIn(buffered.allocator(), &step_input) catch |err| return failure(err);

            if (step.emit_row) |row| try frame.emit(@intCast(row), frame.current);
            try check(step.status);

            const request = step.request orelse break;

            frame.current = frame.source(request, &frame.linked_source);
            frame.entries[@intCast(step.cursor.?.row)].identity = frame.current.identity;
            frame.candidate = try frame.describe(frame.current);
            cursor = step.cursor;
        }

        bundle.modules = frame.files;
        bundle.store_initializers = frame.entries;
    }

    const Application = struct {
        options: store_initializers.Options,
        application: *const zx.ir.Program,
        owned: std.mem.Allocator,
        scratch: std.mem.Allocator,
        name_workspace: std.heap.ArenaAllocator,
        existing: []const modules.File,
        files: []modules.File = undefined,
        entries: []modules.StoreInitializer = undefined,
        keys: zx.memory.TextColumn = undefined,
        plan: Plan = undefined,
        candidate: ?Candidate = null,
        linked_source: Initializer = undefined,
        current: Initializer.Borrowed = undefined,
        fn prepare(self: *@This()) (names.Error || error{InvalidInitializer})!void {
            const options = self.options;
            const backing = self.name_workspace.child_allocator;
            const expected = try names.createTypes(self.owned, backing, self.application, options.analysis.nominal_types);
            const selection = try selectInitializers(self.scratch, self.application, options.analysis.store_initializers, options.initializers.len, options.borrowed_initializers.len, self.existing.len);
            const count: usize = @intCast(selection.count);
            self.files = try self.owned.alloc(modules.File, @intCast(selection.file_count));
            self.entries = try self.owned.alloc(modules.StoreInitializer, count);

            // Only published rows can be read by a later lookup.
            self.keys = zx.memory.borrowTextColumn("identity", @as([]const modules.StoreInitializer, self.entries));

            @memcpy(self.files[0..self.existing.len], self.existing);

            self.plan = .{
                .count = count,
                .owned = options.initializers.len,
                .source_end = selection.source_end,
                .linked = selection.indices,
                .expected = expected,
                .keys = @ptrCast(&self.keys),
            };
        }
        fn source(self: *const Application, request: anytype, linked_source: *Initializer) Initializer.Borrowed {
            const index: usize = @intCast(request.index);

            return switch (request.origin) {
                .Owned => self.options.initializers[index].borrow(),
                .Borrowed => self.options.borrowed_initializers[index],
                .Linked => selected: {
                    linked_source.* = linked(self.application, self.options.analysis.store_initializers[index]);

                    break :selected linked_source.borrow();
                },
            };
        }
        fn describe(self: *Application, current: Initializer.Borrowed) names.Error!?Candidate {
            if (!try validateInitializer(self.name_workspace.child_allocator, current.program)) return null;

            const actual = try names.typeNamesIn(self.name_workspace.allocator(), current.program, self.options.analysis.nominal_types);

            return .{ .identity = current.identity, .type_id = @backingInt(current.program.output_type), .names = actual };
        }
        fn emit(self: *Application, row: usize, current: Initializer.Borrowed) modules.Error!void {
            _ = self.name_workspace.reset(.retain_capacity);
            const published = try InitializerPublication.emit(self.owned, self.name_workspace.child_allocator, current.identity, current.schema_version, current.program, .{ .types = self.plan.expected, .functions = &.{} }, self.options.cache);
            self.files[self.existing.len + row] = published.file;
            self.entries[row] = published.entry;
        }
    };

    fn check(status: anytype) store_initializers.Error!void {
        return switch (status) {
            .DuplicateInitializer => error.DuplicateInitializer,
            .MissingInitializer => error.MissingInitializer,
            .InvalidInitializer => error.InvalidInitializer,
            .Ready => {},
        };
    }

    fn failure(err: anyerror) store_initializers.Error {
        return switch (err) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
            error.InvalidInitializer => error.InvalidInitializer,
            error.InvalidAnalysis => error.InvalidAnalysis,
            error.ConflictingFunction => error.ConflictingFunction,
            error.InvalidNames => error.InvalidNames,
            error.InvalidFunction => error.InvalidFunction,
            error.MissingNominalOrigin => error.MissingNominalOrigin,
            error.InvalidNominalOrigin => error.InvalidNominalOrigin,
            else => unreachable,
        };
    }
    fn linked(application: *const zx.ir.Program, initial: frontend.project.compiled.StoreInitializer) Initializer {
        var program = model.program(application.types, application.functions, .{});

        model.applyEntry(&program, initial.function, false);

        program.functions = .{};

        return .{ .identity = initial.identity, .schema_version = initial.schema_version, .program = program };
    }

    const SelectionResult = zx.facade.Operation(@import("generated_compiler_facade"), "StoreInitializerSelection", "store_initializer_selection").Output;

    fn selectInitializers(scratch: std.mem.Allocator, application: *const zx.ir.Program, initializers: []const frontend.project.compiled.StoreInitializer, owned: usize, borrowed: usize, files: usize) (std.mem.Allocator.Error || error{InvalidInitializer})!SelectionResult {
        const selection = zx.facade.Operation(@import("generated_compiler_facade"), "StoreInitializerSelection", "store_initializer_selection");
        const paths = application.stores.paths;
        const path_keys = memory.borrowTextSlice(paths);
        const keys = memory.borrowTextColumn("identity", initializers);
        const functions = memory.borrowReadColumn(zx.ir.FunctionId, "function", initializers);

        const input: std.meta.Child(selection.Input) = .{
            .sources = &.{ .owned = owned, .borrowed = borrowed, .files = files, .maximum = std.math.maxInt(usize) },
            .paths = paths,
            .path_keys = zx.columns.pointer(@FieldType(std.meta.Child(selection.Input), "path_keys"), &path_keys),
            .candidates = &.{ .keys = @ptrCast(&keys), .count = initializers.len, .functions = @ptrCast(&functions), .function_count = application.functions.count(), .native_modules = application.functions.native_modules },
        };

        const result = selection.executeIn(scratch, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => return error.InvalidInitializer,
        };

        return switch (result.status) {
            .Invalid => error.InvalidInitializer,
            .Overflow => error.OutOfMemory,
            .Ready => result,
        };
    }
    fn validateInitializer(workspace: std.mem.Allocator, program: *const zx.ir.Program) std.mem.Allocator.Error!bool {
        _ = workspace;

        const entry = zx.facade.Operation(@import("generated_compiler_facade"), "StoreInitializerValidation", "store_initializer_validation");
        const Storage = frontend.ir_validation_input.Storage(std.meta.Child(entry.Input));
        var arena = std.heap.ArenaAllocator.init(default_backing);

        defer arena.deinit();

        var storage: Storage = undefined;

        storage.init(program, .{});

        return entry.execute(&arena, &storage.input) catch |err| switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => return false,
        };
    }
};
