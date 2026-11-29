const std = @import("std");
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
pub const Error = modules.Error || error{InvalidLibrary} || error{InvalidModule};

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
    allocator_entry: bool = false,
    pending_entry: bool = false,
    constant_only: bool = false,
    io_requirement: IoRequirement = .unknown,
    requires_process: bool = false,
};

pub const Options = struct { signatures: bool = false };

pub const Bundle = struct {
    arena: std.heap.ArenaAllocator,
    public_modules: []const PublicModule,
    types: []const u8,
    signatures: ?[]const u8 = null,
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
pub fn createFilesCached(allocator: std.mem.Allocator, output: std.mem.Allocator, library: *const model.Result, cache: ?*Cache) Error!Bundle {
    return create(allocator, output, library, cache, true, false, .{});
}

pub fn createFilesCachedConcurrent(allocator: std.mem.Allocator, output: std.mem.Allocator, library: *const model.Result, cache: ?*Cache) Error!Bundle {
    return createFilesCachedConcurrentWith(allocator, output, library, cache, .{});
}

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

    var publication_arena = std.heap.ArenaAllocator.init(allocator);

    defer publication_arena.deinit();

    const owned = arena.allocator();
    const workspace = publication_arena.allocator();
    const program = try @import("genz").zx.prepareWithWorkspace(owned, allocator, library.program);
    const publication = try planPublication(workspace, library.exports, program.functions.count());
    const keeps_memo = if (cache) |store| store.keeps_memo else false;
    var loaded = if (keeps_memo) null else try Cache.loadMemo(cache, allocator);

    defer if (loaded) |*value| value.deinit();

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

    const identities = batch.names;

    defer batch.deinit();

    if (loaded) |*value| try Cache.saveMemo(cache, allocator, value);

    var prepared_library = library.*;
    prepared_library.program = program;

    const entries = try publishEntries(owned, workspace, &prepared_library, &batch, publication, file_imports);
    const public_modules = entries.modules;
    const public_batches = entries.batches;
    const graph = try references.plan(workspace, allocator, program.functions, entries.roots, publication.member_ids);
    const units = try modules.publishFunctionUnits(workspace, graph, publication.regular);
    const generated = try @import("modules.zig").Sources.createJobs(owned, .{ .batch = &batch, .entries = public_batches, .types = true, .functions = units });

    try completePublication(workspace, library.exports, program.type_only, public_modules, generated[0..public_batches.len]);

    const type_source = generated[public_batches.len];
    const initializers = try InitializerPublication.publishBacked(owned, allocator, library, identities, cache);
    const native_modules = try modules.nativeModules(owned, program);
    const files = try modules.functionFilesFrom(owned, &batch, units, generated[public_batches.len + 1 ..], generated[0..public_batches.len], native_modules.import_names, initializers.files);
    const type_names = try modules.typeNamesAnalyzed(owned, batch.backing, program, identities, batch.analysis.value.value.state);

    return .{
        .arena = arena,
        .public_modules = public_modules,
        .types = type_source,
        .signatures = if (options.signatures) try @import("genz").zx.modules.functionSignatures(owned, batch.backing, program, identities, batch.analysis.value, units) else null,
        .modules = files,
        .type_names = type_names,
        .native_modules = native_modules,
        .store_initializers = initializers.entries,
    };
}

pub const PublicationPlan = struct {
    roots: []FunctionId,
    member_ids: []FunctionId,
    members: []PublicMember,
    ends: []u64,
    regular: []const u8,
};

fn planPublication(workspace: std.mem.Allocator, exports: []const Export, function_count: usize) std.mem.Allocator.Error!PublicationPlan {
    const ids = memory.borrowListColumn(?u32, "members", "id", exports);

    if (comptime !@import("parser_options").generated_parser) {
        const sizes = try seedCapacity(exports);
        const regular = try workspace.alloc(u8, if (sizes.members == 0) 0 else function_count);

        @memset(regular, 0);

        return @import("library_publication_seed.zig").collect(exports, .{
            .roots = try workspace.alloc(FunctionId, sizes.roots),
            .member_ids = try workspace.alloc(FunctionId, sizes.members),
            .members = try workspace.alloc(PublicMember, sizes.members),
            .ends = try workspace.alloc(u64, exports.len),
            .regular = regular,
        }, regular);
    }

    const rule = @import("generated_library_publication");
    const Input = std.meta.Child(rule.Input);
    const Source = std.meta.Child(@FieldType(Input, "source"));
    const defaults = memory.borrowOptionalU32Column("function", exports);
    const names = memory.borrowListColumn([]const u8, "members", "name", exports);

    const input: Input = .{
        .function_count = function_count,
        .source = &Source{
            .count = exports.len,
            .defaults = @ptrCast(&defaults),
            .member_ids = @ptrCast(&ids),
            .member_names = @ptrCast(&names),
        },
    };

    const collected = rule.executeIn(workspace, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    const members = try workspace.alloc(PublicMember, collected.members.len);
    const ids_typed: []const FunctionId = @ptrCast(collected.member_ids);

    for (collected.members, ids_typed, members) |item, id, *slot| {
        slot.* = .{ .name = item.name, .function = id };
    }

    return .{
        .roots = try workspace.dupe(FunctionId, @ptrCast(collected.roots)),
        .member_ids = try workspace.dupe(FunctionId, ids_typed),
        .members = members,
        .ends = try workspace.dupe(u64, collected.ends),
        .regular = collected.regular,
    };
}

const Capacity = struct { roots: usize, members: usize };

fn seedCapacity(exports: []const Export) std.mem.Allocator.Error!Capacity {
    var members: usize = 0;

    for (exports) |*exported| members = std.math.add(usize, members, exported.members.len) catch return error.OutOfMemory;

    return .{ .roots = std.math.add(usize, members, exports.len) catch return error.OutOfMemory, .members = members };
}

fn completePublication(allocator: std.mem.Allocator, exports: []const Export, type_only: bool, facades: []PublicModule, sources: []const []const u8) std.mem.Allocator.Error!void {
    for (facades, sources) |*module, source| module.file.source = source;

    if (comptime !@import("parser_options").generated_parser) {
        for (exports, facades) |*exported, *module| {
            module.constant_only = type_only and exported.function == null and exported.constants.len != 0 and exported.types.len == 0 and exported.members.len == 0;
        }

        return;
    }

    const rule = @import("generated_library_publication_complete");
    const members = memory.borrowListColumn(?u32, "members", "id", exports);
    const types = memory.borrowListColumn([]const u8, "types", "name", exports);
    const constants = memory.borrowListColumn([]const u8, "constants", "name", exports);
    const defaults = memory.borrowOptionalU32Column("function", exports);

    const input: std.meta.Child(rule.Input) = .{
        .count = exports.len,
        .member_ids = @ptrCast(&members),
        .types = @ptrCast(&types),
        .constants = @ptrCast(&constants),
        .defaults = @ptrCast(&defaults),
        .type_only = type_only,
    };

    const flags = rule.executeIn(allocator, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    for (facades, flags) |*module, flag| module.constant_only = flag;
}

fn functionFileNames(allocator: std.mem.Allocator, names: []const []const u8) std.mem.Allocator.Error![]const []const u8 {
    if (names.len == 0) return &.{};

    if (comptime !@import("parser_options").generated_parser) {
        const target = try allocator.alloc([]const u8, names.len);

        errdefer allocator.free(target);

        for (names, target) |name, *path| path.* = try std.fmt.allocPrint(allocator, "{s}.zig", .{name});

        return target;
    }

    const publish = @import("generated_library_function_file_names");

    return publish.executeValue(allocator, names) catch |err| switch (@as(anyerror, err)) {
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
    library: *const Library,
    batch: *const Batch,
    plan: PublicationPlan,
    file_imports: bool,
    published: Published,
};

const EntryPublication = struct {
    const rule = @import("generated_library_publish_entries");
    const Store = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));
    entries: *const Entries,
    store_0: *Store,
    pub fn commit(self: *EntryPublication, pending: rule.zx_pending) Error!void {
        const operation = pending.store_0 orelse return;
        const index: usize = @intCast(operation.index);
        const first: usize = @intCast(operation.first);
        const end: usize = @intCast(operation.end);

        switch (operation.step) {
            .Analyze => try analyzeEntry(self.entries, index, first, end),
            .Publish => try publishEntry(self.entries, index, first, end),
        }

        self.store_0.* = operation;
    }
};

fn publishEntries(owned: std.mem.Allocator, workspace: std.mem.Allocator, library: *const Library, batch: *const Batch, plan: PublicationPlan, file_imports: bool) Error!Published {
    const count = library.exports.len;

    const frame: Entries = .{
        .owned = owned,
        .library = library,
        .batch = batch,
        .plan = plan,
        .file_imports = file_imports,
        .published = .{
            .modules = try owned.alloc(PublicModule, count),
            .batches = try workspace.alloc(Batch, count),
            .roots = try workspace.alloc(*const zx.ir.Program, count),
        },
    };

    if (comptime @import("parser_options").generated_parser) {
        var operation: EntryPublication.Store = &.{ .step = .Analyze, .index = 0, .first = 0, .end = 0 };
        var effects: EntryPublication = .{ .entries = &frame, .store_0 = &operation };

        EntryPublication.rule.executeIn(workspace, plan.ends, &effects) catch |err| switch (@as(anyerror, err)) {
            error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => return @errorCast(err),
        };
    } else {
        var first: usize = 0;

        for (plan.ends, 0..) |end, index| {
            try analyzeEntry(&frame, index, first, @intCast(end));
            try publishEntry(&frame, index, first, @intCast(end));

            first = @intCast(end);
        }
    }

    return frame.published;
}

fn analyzeEntry(frame: *const Entries, index: usize, first: usize, end: usize) Error!void {
    const view = if (frame.file_imports)
        try functionEntry(frame.owned, frame.library, index)
    else
        try frame.library.module(index);

    const batch = &frame.published.batches[index];
    batch.* = frame.batch.*;
    batch.program = view;
    batch.public_members = frame.plan.members[first..end];

    try batch.analysis.value.reentry(frame.owned, batch.backing, view);
}

fn publishEntry(frame: *const Entries, index: usize, first: usize, end: usize) std.mem.Allocator.Error!void {
    const batch = &frame.published.batches[index];
    const program = &batch.program;
    const imports = try references.imports(frame.owned, batch.backing, program.expressions, program.contracts, batch.names.functions, frame.plan.member_ids[first..end]);
    const identity = try InitializerPublication.Identity.create(frame.owned, .Public, frame.library.exports[index].name);
    const analysis = &batch.analysis.value;

    frame.published.modules[index] = .{
        .name = identity.identity,
        .value_entry = analysis.hasValueEntry(),
        .state_entry = analysis.hasStateEntry(program.*),
        .allocator_entry = analysis.hasAllocatorEntry(),
        .pending_entry = program.stores.count() > 0,
        .io_requirement = .fromOptional(analysis.entry_flags.io),
        .requires_process = analysis.entry_flags.process,
        .file = .{ .name = identity.module, .source = &.{}, .imports = imports },
    };

    frame.published.roots[index] = program;
}

fn functionEntry(allocator: std.mem.Allocator, library: *const Library, index: usize) (std.mem.Allocator.Error || error{InvalidModule})!zx.ir.Program {
    if (comptime !@import("parser_options").generated_parser) return @import("library_entry_seed.zig").create(allocator, library, index);

    var program = try library.module(index);
    const entry = @import("generated_library_entry");
    const Input = std.meta.Child(entry.Input);

    const input: Input = .{
        .function_id = if (library.exports[index].function) |id| @backingInt(id) else null,
        .input_type = @backingInt(program.input_type),
        .output_type = @backingInt(program.output_type),
        .store_count = program.stores.count(),
    };

    const result = zx.columns.invoke(entry.executeValue, allocator, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    const wrapper = result orelse return program;

    try @import("frontend").applyForwardedBody(allocator, @ptrCast(&program), wrapper);

    return program;
}

pub const InitializerPublication = struct {
    const ir = zx.ir;
    const Names = @import("genz").zx.modules.Names;
    const generated_parser = @import("parser_options").generated_parser;

    file: modules.File,
    entry: modules.StoreInitializer,
    pub fn emit(output: std.mem.Allocator, backing: std.mem.Allocator, identity: []const u8, version: u32, program: *const ir.Program, names: Names, cache: ?*Cache) modules.Error!@This() {
        return emitPrepared(output, backing, try Identity.create(output, .Store, identity), version, program, names, cache);
    }
    pub fn emitPrepared(output: std.mem.Allocator, backing: std.mem.Allocator, published: Identity, version: u32, program: *const ir.Program, names: Names, cache: ?*Cache) modules.Error!@This() {
        var view = program.*;
        view.file_name = published.module;
        const source = try modules.emitBacked(output, backing, view, names, .entry, cache);

        return .{
            .file = .{ .name = published.module, .source = source, .imports = &.{} },
            .entry = .{ .identity = published.identity, .schema_version = version, .module_name = published.module, .type_name = names.types[@backingInt(view.output_type)] },
        };
    }
    pub const Identity = struct {
        const generated = @import("parser_options").generated_parser;
        const entry = if (generated) @import("generated_publication_name") else void;
        const Kind = if (generated) @FieldType(std.meta.Child(entry.Input), "kind") else enum { Public, Store };
        const Self = @This();
        identity: []const u8,
        module: []const u8,
        pub fn create(allocator: std.mem.Allocator, comptime kind: Kind, name: []const u8) std.mem.Allocator.Error!Self {
            const width = zx.Sha256.digest_length;
            var bytes: [width + width * 2]u8 = undefined;

            if (generated) {
                var scratch = std.heap.FixedBufferAllocator.init(&bytes);
                const input: std.meta.Child(entry.Input) = .{ .kind = kind, .identity = name };

                const parts = zx.columns.invoke(entry.executeValue, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => unreachable,
                };

                return pack(allocator, name, parts.prefix, parts.digest);
            }

            zx.Sha256.hash(name, bytes[0..width], .{});

            const hex = std.fmt.bytesToHex(bytes[0..width].*, .lower);

            return pack(allocator, name, if (kind == .Public) "public_" else "zxc_store_initial_", &hex);
        }
        pub fn pack(allocator: std.mem.Allocator, name: []const u8, prefix: []const u8, digest: []const u8) std.mem.Allocator.Error!Self {
            const data = try std.mem.concat(allocator, u8, &.{ prefix, digest, name });
            const end = data.len - name.len;

            return .{ .module = data[0..end], .identity = data[end..] };
        }
    };
    pub const Result = struct { files: []const modules.File, entries: []const modules.StoreInitializer };

    const LibraryPublication = struct {
        const rule = @import("generated_library_initializer_workflow");
        const Store = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

        allocator: std.mem.Allocator,
        backing: std.mem.Allocator,
        library: *const Library,
        names: Names,
        cache: ?*Cache,
        files: []modules.File,
        entries: []modules.StoreInitializer,
        store_0: *Store,
        pub fn commit(self: *LibraryPublication, pending: rule.zx_pending) modules.Error!void {
            const initializer = pending.store_0 orelse return;
            const identity = try Identity.pack(self.allocator, initializer.identity, initializer.prefix, initializer.digest);
            const program = initializerProgram(self.library, @fromBackingInt(initializer.function));
            const published = try emitPrepared(self.allocator, self.backing, identity, initializer.schema_version, &program, self.names, self.cache);
            const row: usize = @intCast(initializer.row);

            self.files[row] = published.file;
            self.entries[row] = published.entry;
            self.store_0.* = initializer;
        }
    };
    pub fn publishBacked(allocator: std.mem.Allocator, backing: std.mem.Allocator, library: *const Library, names: Names, cache: ?*Cache) modules.Error!Result {
        const count = library.store_initializers.len;
        const files = try allocator.alloc(modules.File, count);
        const entries = try allocator.alloc(modules.StoreInitializer, count);

        if (comptime generated_parser) {
            const rule = LibraryPublication.rule;
            const initializers = library.store_initializers;
            const identities = zx.memory.borrowTextColumn("identity", initializers);
            const functions = zx.memory.borrowReadColumn(zx.ir.FunctionId, "function", initializers);
            const versions = zx.memory.borrowReadColumn(u32, "schema_version", initializers);
            var arena = std.heap.ArenaAllocator.init(backing);

            defer arena.deinit();

            var operation: LibraryPublication.Store = &.{ .row = 0, .function = 0, .identity = "", .schema_version = 0, .prefix = "", .digest = "" };

            var effects: LibraryPublication = .{
                .allocator = allocator,
                .backing = backing,
                .library = library,
                .names = names,
                .cache = cache,
                .files = files,
                .entries = entries,
                .store_0 = &operation,
            };

            const input: std.meta.Child(rule.Input) = .{
                .count = count,
                .identities = @ptrCast(&identities),
                .functions = @ptrCast(&functions),
                .versions = @ptrCast(&versions),
            };

            rule.executeIn(arena.allocator(), &input, &effects) catch |err| switch (@as(anyerror, err)) {
                error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
                else => return @errorCast(err),
            };
        } else {
            for (library.store_initializers, files, entries) |row, *file, *entry| {
                const program = initializerProgram(library, row.function);
                const published = try emit(allocator, backing, row.identity, row.schema_version, &program, names, cache);

                file.* = published.file;
                entry.* = published.entry;
            }
        }

        return .{ .files = files, .entries = entries };
    }
    fn initializerProgram(library: *const Library, function: zx.ir.FunctionId) zx.ir.Program {
        var program = library.program;

        model.applyEntry(&program, function, true);

        program.exports = &.{};

        return program;
    }
};

pub const Gateway = struct {
    const generating = @import("genz");
    const File = modules.File;
    const InitializerView = modules.InitializerView;
    pub const Options = struct { routes: []const Route, listen: []const u8, max_header_bytes: u32, max_body_bytes: u32 };
    pub const Route = generating.gateway.Route;
    const RouteError = std.mem.Allocator.Error || error{MissingGatewayService};

    /// Gateway analysis and library linking both publish services in input order.
    pub fn bindRoutes(allocator: std.mem.Allocator, definition: anytype, exports: []const Export) RouteError![]const Route {
        const rule = @import("generated_gateway_route_publish");
        const rows = definition.routes;
        const Method = @typeInfo(@FieldType(std.meta.Child(@TypeOf(rows)), "method")).optional.child;

        const names = comptime block: {
            const fields = std.meta.fieldNames(Method);
            var result: [fields.len][]const u8 = undefined;

            for (fields) |name| result[@backingInt(@field(Method, name))] = name;

            break :block result;
        };

        var scratch = std.heap.ArenaAllocator.init(allocator);

        defer scratch.deinit();

        const columns = memory.borrowReadFields(.{ .paths = "path", .services = "service_index" }, rows);
        const methods = memory.borrowOptionalU8Column("method", rows);
        const route_names = memory.borrowTextColumn("service", rows);
        const export_names = memory.borrowTextColumn("name", exports);
        const Input = std.meta.Child(rule.Input);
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

        const published = (rule.executeIn(scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        }) orelse return error.MissingGatewayService;

        const routes = try allocator.alloc(Route, published.len);

        for (published, routes) |item, *route| {
            route.* = .{ .path = item.path, .method = item.method, .service = @intCast(item.service) };
        }

        return routes;
    }
    pub fn create(result: *const Library, bundle: *Bundle, options: Gateway.Options) !modules.Bundle {
        var frame: Workflow = .{
            .allocator = bundle.arena.allocator(),
            .options = options,
            .library = result,
            .bundle = bundle,
        };

        try frame.build();

        const generated = modules.Bundle{
            .arena = bundle.arena,
            .entry = frame.entry,
            .types = bundle.types,
            .modules = frame.files.items,
            .type_names = bundle.type_names,
            .native_modules = bundle.native_modules,
            .store_initializers = bundle.store_initializers,
        };

        bundle.* = undefined;

        return generated;
    }
    pub fn empty(allocator: std.mem.Allocator, options: Gateway.Options) !modules.Bundle {
        var arena = std.heap.ArenaAllocator.init(allocator);

        errdefer arena.deinit();

        var frame: Workflow = .{ .allocator = arena.allocator(), .options = options };

        try frame.build();

        return .{ .arena = arena, .entry = frame.entry, .types = "", .modules = frame.files.items };
    }
    const Workflow = struct {
        const Self = @This();
        allocator: std.mem.Allocator,
        options: Gateway.Options,
        library: ?*const Library = null,
        bundle: ?*const Bundle = null,
        mapped: BindingResult = .{},
        files: std.ArrayList(File) = .empty,
        state_imports: []const []const u8 = undefined,
        entry: File = undefined,
        pub fn build(self: *Self) !void {
            const bundle = self.bundle;

            const input: std.meta.Child(entrypoint.Input) = .{
                .has_library = bundle != null,
                .modules = if (bundle) |value| value.modules.len else 0,
                .public_modules = if (bundle) |value| value.public_modules.len else 0,
                .exports = if (self.library) |value| value.exports.len else 0,
            };

            var scratch = std.heap.ArenaAllocator.init(self.allocator);

            defer scratch.deinit();

            var operation: Store = &.{ .step = .ReserveFiles, .capacity = null };
            var host_context: Host = .{ .workflow = self, .store_0 = &operation };

            const valid = entrypoint.executeIn(scratch.allocator(), &input, &host_context) catch |err| switch (@as(anyerror, err)) {
                error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
                else => return err,
            };

            if (!valid) return error.InvalidModule;
        }

        const entrypoint = @import("generated_gateway_bundle");
        const Store = std.meta.Child(@FieldType(entrypoint.zx_pending, "store_0"));

        const Host = struct {
            workflow: *Workflow,
            store_0: *Store,
            pub fn commit(self: *Host, pending: entrypoint.zx_pending) anyerror!void {
                const operation = pending.store_0 orelse return;
                const workflow = self.workflow;
                const bundle = workflow.bundle;

                switch (operation.step) {
                    .BindState => workflow.mapped = try bindState(workflow.allocator, workflow.library.?, bundle.?.*),
                    .ReserveFiles => try workflow.reserveFiles(operation.capacity.?),
                    .AppendModules => workflow.files.appendSliceAssumeCapacity(bundle.?.modules),
                    .AppendFacades => for (bundle.?.public_modules) |module| workflow.files.appendAssumeCapacity(module.file),
                    .PublishContract => try workflow.publishContract(),
                    .PublishState => try workflow.publishState(),
                    .PublishApplication => try workflow.publishApplication(),
                }

                self.store_0.* = operation;
            }
        };
        fn reserveFiles(self: *Self, count: u64) std.mem.Allocator.Error!void {
            const capacity = std.math.cast(usize, count) orelse return error.OutOfMemory;

            try self.files.ensureTotalCapacityPrecise(self.allocator, capacity);
        }
        fn publishContract(self: *Self) std.mem.Allocator.Error!void {
            const prefix = "application=gateway_storage_contract";

            const state_imports = if (self.mapped.object_columns != null)
                try prefixedImportColumns(self.allocator, prefix, self.mapped.object_columns.?.modules, self.mapped.object_columns.?.count)
            else
                try prefixedImports(self.allocator, prefix, "module_name", self.mapped.objects);

            const initial_imports = state_imports[1..];
            const source = try generating.gateway.storage.render(self.allocator, initial_imports);

            self.state_imports = state_imports;

            self.files.appendAssumeCapacity(.{ .name = "gateway_storage_contract", .source = source, .imports = initial_imports });
        }
        fn publishState(self: *Self) std.mem.Allocator.Error!void {
            const state = generating.zx.state;

            const source = if (state.generated and self.mapped.object_columns != null)
                try state.renderColumns(self.allocator, self.mapped.object_columns.?, .{}, false)
            else
                try state.renderStorage(self.allocator, self.mapped.objects);

            self.files.appendAssumeCapacity(.{ .name = "zxc_gateway_state", .source = source, .imports = self.state_imports });
        }
        fn publishApplication(self: *Self) std.mem.Allocator.Error!void {
            const service_files = if (self.bundle) |bundle| self.files.items[bundle.modules.len..][0..bundle.public_modules.len] else &.{};
            const imports = try prefixedImports(self.allocator, "zxc_gateway_state", "name", service_files);
            const renderer = generating.gateway.entry;

            const input: renderer.Options = .{
                .services = self.mapped.services,
                .service_modules = imports[1..],
                .routes = self.options.routes,
                .listen = self.options.listen,
                .max_header_bytes = self.options.max_header_bytes,
                .max_body_bytes = self.options.max_body_bytes,
            };

            const source = if (self.mapped.bound) |bound|
                try renderer.renderBound(self.allocator, input, bound)
            else
                try renderer.render(self.allocator, input);

            self.entry = .{ .name = "application", .imports = imports, .source = source };
        }
        fn prefixedImports(allocator: std.mem.Allocator, prefix: []const u8, comptime field: []const u8, rows: anytype) std.mem.Allocator.Error![]const []const u8 {
            return prefixedImportColumns(allocator, prefix, zx.memory.borrowTextColumn(field, rows), rows.len);
        }
        fn prefixedImportColumns(allocator: std.mem.Allocator, prefix: []const u8, module_names: zx.memory.TextColumn, count: usize) std.mem.Allocator.Error![]const []const u8 {
            const rule = @import("generated_gateway_imports");

            const input: std.meta.Child(rule.Input) = .{
                .prefix = prefix,
                .modules = @ptrCast(&module_names),
                .count = count,
            };

            return rule.executeIn(allocator, &input) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.Overflow => error.OutOfMemory,
                else => unreachable,
            };
        }
    };
    const BindingResult = struct {
        objects: []const generating.zx.state.Object = &.{},
        object_columns: ?generating.zx.state.ObjectColumns = null,
        services: []const generating.gateway.Service = &.{},
        bound: ?generating.gateway.entry.ServiceColumns = null,
    };

    const BindingError = name_generator.Error || error{ UnsupportedHostReference, InvalidModule, ConflictingStore, MissingInitializer, InvalidInitializer };

    fn bindState(allocator: std.mem.Allocator, library: *const Library, bundle: Bundle) BindingError!BindingResult {
        const independent = try @import("frontend").storesOwnValues(bundle.arena.child_allocator, library.program);
        const identities = try name_generator.create(allocator, bundle.arena.child_allocator, library.program, library.nominal_types);
        const entry = @import("generated_gateway_bindings");
        const Input = std.meta.Child(entry.Input);
        const Members = std.meta.Child(@FieldType(Input, "members"));
        const Types = std.meta.Child(@FieldType(Input, "types"));
        const Functions = std.meta.Child(@FieldType(Input, "functions"));
        const Initializers = std.meta.Child(@FieldType(Input, "initializers"));
        const initializers = InitializerView.init(bundle.store_initializers);
        const types = zx.ir.TypeTable.borrow(Types, library.program.types);
        const functions = zx.columns.borrow(Functions, &library.program.functions);
        const export_names = memory.borrowTextColumn("name", library.exports);
        const facade_names = memory.borrowTextColumn("name", bundle.public_modules);
        const facade_functions = memory.borrowOptionalU32Column("function", library.exports);
        const facade_io = memory.borrowReadColumn(@FieldType(@TypeOf(bundle.public_modules[0]), "io_requirement"), "io_requirement", bundle.public_modules);
        const facade_process = memory.borrowReadColumn(bool, "requires_process", bundle.public_modules);

        const members: Members = .{
            .export_names = @ptrCast(&export_names),
            .names = @ptrCast(&facade_names),
            .functions = @ptrCast(&facade_functions),
            .io_requirement = @ptrCast(&facade_io),
            .requires_process = @ptrCast(&facade_process),
            .count = library.exports.len,
        };

        const input: Input = .{
            .types = &types,
            .type_names = identities.types,
            .functions = &functions,
            .members = &members,
            .initializers = &initializers.input(Initializers),
            .independent = independent,
        };

        const output = entry.executeIn(allocator, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };

        switch (output.status) {
            .Valid => {},
            .InvalidModule => return error.InvalidModule,
            .UnsupportedHostReference => return error.UnsupportedHostReference,
            .ConflictingStore => return error.ConflictingStore,
            .MissingInitializer => return error.MissingInitializer,
            .InvalidInitializer => return error.InvalidInitializer,
        }

        const object_columns = if (generating.zx.state.generated)
            generating.zx.state.ObjectColumns.fromBindings(output.modules, output.writable, independent)

        else
            null;

        const objects = if (comptime generating.zx.state.generated)
            &.{}

        else
            try modules.state.createObjects(allocator, output.modules, output.writable, independent);

        return .{
            .objects = objects,
            .object_columns = object_columns,
            .bound = .{
                .indices = output.indices,
                .writable = output.access,
                .ends = output.ends,
                .requires_io = output.requires_io,
                .requires_process = output.requires_process,
                .types = library.program.types,
                .input_types = output.input_types,
                .output_types = output.output_types,
            },
        };
    }
};

pub const store_initializers = struct {
    const names = @import("genz").zx.names;
    const generated = @import("parser_options").generated_parser;
    const workflow = if (generated) @import("generated_application_initializer_workflow") else struct {};
    const Input = if (generated) std.meta.Child(workflow.Input) else void;
    const Plan = if (generated) std.meta.Child(@FieldType(Input, "plan")) else void;
    const Candidate = if (generated) std.meta.Child(@typeInfo(@FieldType(Input, "candidate")).optional.child) else void;
    pub const Initializer = frontend.project.SourceStoreInitializer;
    pub const Options = struct {
        analysis: *const frontend.AnalysisResult,
        initializers: []const Initializer = &.{},
        borrowed_initializers: []const Initializer.Borrowed = &.{},
        cache: ?*Cache = null,
    };

    pub const Error = modules.Error || error{ InvalidInitializer, DuplicateInitializer, MissingInitializer };

    pub fn append(bundle: *modules.Bundle, options: store_initializers.Options) store_initializers.Error!void {
        if (comptime !generated) return @import("store_initializers_seed.zig").append(bundle, options);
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

        const allocator = buffered.allocator();

        var input: Input = .{
            .plan = &frame.plan,
            .paths = application.stores.paths,
            .types = application.stores.types,
            .phase = .Prepare,
            .row = 0,
            .candidate = null,
            .values = &.{},
            .buckets = &.{},
        };

        const prepared = try run(allocator, &input);
        const buckets = try allocator.alloc(u64, @intCast(prepared.capacity));
        const values = try allocator.alloc(u32, frame.entries.len);

        @memset(buckets, 0);

        input.buckets = buckets;
        input.values = values;

        for (values, 0..) |*value, row| {
            input.phase = .Select;
            input.row = row;

            const selected = try run(allocator, &input);
            const request = selected.request.?;
            var linked_source: Initializer = undefined;
            const current = frame.source(request, &linked_source);
            const candidate = try frame.describe(current);
            input.phase = .Admit;
            input.candidate = if (candidate) |*item| item else null;

            const admitted = try run(allocator, &input);

            try check(admitted.status);

            input.candidate = null;

            try frame.emit(row, current);

            value.* = candidate.?.type_id;

            if (admitted.slot) |slot| buckets[slot] = row + 1;
        }

        input.phase = .Coverage;

        try check((try run(allocator, &input)).status);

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

    fn run(allocator: std.mem.Allocator, input: *const Input) store_initializers.Error!std.meta.Child(workflow.Output) {
        const output = workflow.executeIn(allocator, input) catch |err| return failure(err);

        return output.*;
    }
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
        const function = application.functions.at(@backingInt(initial.function));

        return .{
            .identity = initial.identity,
            .schema_version = initial.schema_version,
            .program = .{
                .file_name = function.file_name,
                .types = application.types,
                .input_type = function.input_type,
                .output_type = function.output_type,
                .output_ownership = function.output_ownership,
                .symbols = function.symbols,
                .expressions = function.expressions,
                .body = function.body,
                .contracts = function.contracts,
                .stores = function.stores,
                .store_mode = function.store_mode,
            },
        };
    }

    const SelectionResult = @import("generated_store_initializer_selection").Output;

    fn selectInitializers(scratch: std.mem.Allocator, application: *const zx.ir.Program, initializers: []const frontend.project.compiled.StoreInitializer, owned: usize, borrowed: usize, files: usize) (std.mem.Allocator.Error || error{InvalidInitializer})!SelectionResult {
        const selection = @import("generated_store_initializer_selection");
        const strategy = @import("generated_store_selection_strategy");
        const paths = application.stores.paths;
        const counts: std.meta.Child(strategy.Input) = .{ .paths = paths.len, .initializers = initializers.len };
        const size = zx.columns.invoke(strategy.executeValue, scratch, &counts) catch unreachable;
        const path_keys = memory.borrowTextSlice(paths);
        const keys = memory.borrowTextColumn("identity", initializers);
        const functions = memory.borrowReadColumn(zx.ir.FunctionId, "function", initializers);

        const input: std.meta.Child(selection.Input) = .{
            .sources = &.{ .owned = owned, .borrowed = borrowed, .files = files, .maximum = std.math.maxInt(usize) },
            .indexed = size.indexed,
            .candidates = &.{ .keys = @ptrCast(&keys), .count = initializers.len, .functions = @ptrCast(&functions), .function_count = application.functions.count(), .native_modules = application.functions.native_modules },
            .search = &.{
                .keys = @ptrCast(if (size.mode == .Candidates) &keys else &path_keys),
                .paths = paths,
                .mode = size.mode,
            },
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
        const entry = @import("generated_store_initializer_validation");
        const Storage = frontend.ir_validation_input.Storage(std.meta.Child(entry.Input));
        var fixed = std.heap.FixedBufferAllocator.init(&.{});
        const eligible = @import("generated_store_initializer_eligible");

        const header = .{
            .type_only = program.type_only,
            .function_count = @as(u64, program.functions.count()),
            .native_count = @as(u64, program.native_modules.count()),
            .forbid_native = false,
            .store_count = @as(u64, program.stores.count()),
            .contract_count = @as(u64, program.contracts.count()),
        };

        const allowed = zx.columns.invoke(eligible.executeValue, fixed.allocator(), &header) catch unreachable;

        if (!allowed) return false;

        var arena = std.heap.ArenaAllocator.init(workspace);

        defer arena.deinit();

        var storage: Storage = undefined;

        storage.init(program, .{});

        return entry.execute(&arena, &storage.input) catch |err| switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => return false,
        };
    }
};
