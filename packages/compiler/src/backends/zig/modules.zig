const std = @import("std");
const default_backing = if (@import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator;
const zx = @import("zx");
const Modules = @This();
const Analysis = @import("frontend").AnalysisResult;
const generating = @import("genz").zx.modules;
const names = @import("genz").zx.names;
const references = @import("genz").zx.references;
const Cache = @import("cache.zig");
const fingerprint = Cache.Fingerprint;
pub const Error = names.Error || generating.Error || error{ InvalidAnalysis, ConflictingFunction };

pub const File = struct {
    imports: []const []const u8,
    name: []const u8,
    source: []const u8,
    variants: []const []const u8 = &.{},
    inline_names: []const []const u8 = &.{},
    pub fn jsonStringify(self: @This(), writer: anytype) !void {
        try writer.write(.{ .name = self.name, .source = self.source, .imports = self.imports });
    }
};

pub const StoreInitializer = struct { identity: []const u8, schema_version: u32, module_name: []const u8, type_name: []const u8 };
const initializer_fields = .{ .keys = "identity", .modules = "module_name", .types = "type_name" };

pub fn borrowInitializers(rows: []const StoreInitializer) @import("zx").memory.ReadFields(initializer_fields) {
    return @import("zx").memory.borrowReadFields(initializer_fields, rows);
}

pub const Signature = struct { types: @import("zx").ir.TypeTable, input: @import("zx").ir.TypeId, output: @import("zx").ir.TypeId };

pub const Bundle = struct {
    arena: std.heap.ArenaAllocator,
    entry: File,
    types: []const u8,
    modules: []const File,
    type_names: []const []const u8 = &.{},
    native_modules: @import("zx").ir.NativeModuleTable = .{},
    store_initializers: []const StoreInitializer = &.{},
    state_module: ?[]const u8 = null,
    requirements: ?@import("genz").zx.state.Requirements = null,
    runner: ?[]const u8 = null,
    signature: ?Signature = null,
    pub fn deinit(self: *Bundle) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

pub fn createCached(allocator: std.mem.Allocator, analysis: *const Analysis, cache: ?*Cache) Error!Bundle {
    if (analysis.value != .ir) return error.InvalidAnalysis;

    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const owned = arena.allocator();
    var prepared_arena = std.heap.ArenaAllocator.init(allocator);

    defer prepared_arena.deinit();

    const program = try @import("genz").zx.prepareWithWorkspace(prepared_arena.allocator(), allocator, analysis.value.ir);

    var batch = batch: {
        var facts = try generating.Analysis.create(allocator, program);

        errdefer facts.deinit();

        const identities = try names.createWith(owned, allocator, program, analysis.nominal_types, .{
            .io = facts.value.io,
            .process = facts.value.process,
        });

        break :batch Batch.fromAnalysis(allocator, program, identities, cache, facts);
    };

    defer batch.deinit();

    const identities = batch.names;
    const graph = try references.plan(allocator, allocator, program.functions, &.{&program}, &.{});

    defer allocator.free(graph.needed);

    const entry = File{ .name = "application", .source = try batch.emit(owned, .entry), .imports = try references.imports(owned, allocator, program.expressions, program.contracts, identities.functions, &.{}) };
    const native_modules = try nativeModules(owned, program);
    const modules = try functionFilesPlanned(owned, &batch, graph, native_modules.import_names);
    const type_source = try batch.emit(owned, .types);
    const type_names = try typeNamesAnalyzed(owned, batch.backing, program, identities, batch.analysis.value.value.state);

    const signature = Signature{
        .types = try @import("frontend").type_table.copy(owned, program.types),
        .input = program.input_type,
        .output = program.output_type,
    };

    const flags = batch.analysis.value.entry_flags;

    return .{ .requirements = .{ .io = flags.io, .process = flags.process }, .arena = arena, .entry = entry, .types = type_source, .modules = modules, .type_names = type_names, .native_modules = native_modules, .signature = signature };
}

pub fn emitBacked(output: std.mem.Allocator, backing: std.mem.Allocator, program: @import("zx").ir.Program, identities: generating.Names, unit: fingerprint.Unit, cache: ?*Cache) Error![]const u8 {
    var scratch = std.heap.ArenaAllocator.init(backing);

    defer scratch.deinit();

    const prepared = try @import("genz").zx.prepareWithWorkspace(scratch.allocator(), backing, program);
    var batch = try Batch.create(backing, prepared, identities, cache);

    defer batch.deinit();

    return batch.emit(output, unit);
}

pub fn emitPrepared(allocator: std.mem.Allocator, program: @import("zx").ir.Program, identities: generating.Names, unit: fingerprint.Unit, cache: ?*Cache) Error![]const u8 {
    var batch = try Batch.create(allocator, program, identities, cache);

    defer batch.deinit();

    return batch.emit(allocator, unit);
}

fn functionFilesPlanned(owned: std.mem.Allocator, batch: *const Batch, graph: references.Reachability, native_names: []const []const u8) Error![]const File {
    const units = try publishFunctionUnits(batch.backing, graph, &.{}, batch.analysis.value.value.values);

    defer batch.backing.free(units);

    return functionFilesFrom(owned, batch, units, native_names, &.{});
}

pub fn functionFilesFrom(owned: std.mem.Allocator, batch: *const Batch, units: []const generating.FunctionUnit, native_names: []const []const u8, initializers: []const File) Error![]const File {
    if (units.len == 0) return initializers;

    const sources = try Sources.createJobs(owned, .{ .batch = batch, .functions = units });
    const registration = zx.facade.Operation(@import("generated_compiler_facade"), "FunctionFilesRegister", "function_files_register");
    const functions = &batch.program.functions;
    const function_names = batch.names.functions;
    var scratch = std.heap.ArenaAllocator.init(default_backing);

    defer scratch.deinit();

    const Input = std.meta.Child(registration.Input);
    const Functions = std.meta.Child(@FieldType(Input, "functions"));
    const ids = zx.memory.borrowReadColumn(zx.ir.FunctionId, "id", units);
    const init_columns = zx.memory.borrowReadFields(.{ .names = "name", .sources = "source", .imports = "imports" }, initializers);

    const input: Input = .{
        .registry = &.{ .keys = function_names, .ids = @ptrCast(&ids), .sources = sources },
        .functions = &.{
            .expressions = zx.columns.slice(@FieldType(Functions, "expressions"), functions.expressions),
            .contracts = zx.columns.slice(@FieldType(Functions, "contracts"), functions.contracts),
        },
        .names = function_names,
        .initializers = &init_columns.bind(std.meta.Child(@FieldType(Input, "initializers"))),
        .native_ids = functions.native_modules,
        .native_names = native_names,
    };

    const result = registration.executeIn(scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    if (!result.valid) return error.ConflictingFunction;

    const output = try owned.alloc(File, result.files.len);
    const meta_op = zx.facade.Operation(@import("generated_compiler_facade"), "FunctionUnitMeta", "function_unit_meta");
    const MetaIn = std.meta.Child(meta_op.Input);
    const MetaFns = std.meta.Child(@FieldType(MetaIn, "functions"));
    const types = zx.ir.TypeTable.borrow(std.meta.Child(@FieldType(MetaIn, "types")), batch.program.types);
    const regular = zx.memory.borrowReadColumn(bool, "regular", units);
    const file_names = try scratch.allocator().alloc([]const u8, result.files.len);

    for (result.files, file_names) |item, *name| name.* = item.name;

    const a = batch.analysis.value;

    const meta = zx.columns.invoke(meta_op.executeIn, scratch.allocator(), &MetaIn{
        .types = &types,
        .functions = &.{
            .stores = zx.columns.slice(@FieldType(MetaFns, "stores"), functions.stores),
            .expressions = zx.columns.slice(@FieldType(MetaFns, "expressions"), functions.expressions),
            .contracts = zx.columns.slice(@FieldType(MetaFns, "contracts"), functions.contracts),
            .control = zx.columns.slice(@FieldType(MetaFns, "control"), functions.control),
            .roots = functions.roots,
            .input_types = functions.input_types,
            .output_types = functions.output_types,
            .native_modules = functions.native_modules,
        },
        .analysis = &.{ .values = a.value.values, .local = a.value.local, .pure = a.value.pure, .io = a.io, .process = a.process, .tasks = a.tasks },
        .names = function_names,
        .unit_ids = zx.columns.pointer(@FieldType(MetaIn, "unit_ids"), @as(*const @TypeOf(ids), &ids)),
        .unit_regular = zx.columns.pointer(@FieldType(MetaIn, "unit_regular"), @as(*const @TypeOf(regular), &regular)),
        .unit_count = units.len,
        .file_names = file_names,
        .initializers = initializers.len,
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    const variant_lists = [_][]const []const u8{ &.{}, &.{"call"}, &.{"callValue"}, &.{ "call", "callValue" } };

    for (result.files, meta, 0..) |item, m, i| {
        const variants = variant_lists[m.variant];

        output[i] = .{
            .name = item.name,
            .source = item.source,
            .imports = if (item.imports.len == 0) &.{} else try owned.dupe([]const u8, item.imports),
            .variants = variants,
            .inline_names = if (m.inlined) variants else &.{},
        };
    }

    return output;
}

pub fn typeNamesAnalyzed(owned: std.mem.Allocator, workspace: std.mem.Allocator, program: @import("zx").ir.Program, identities: generating.Names, state_plan: @import("genz").zx.state_value.Analysis) std.mem.Allocator.Error![]const []const u8 {
    return generating.typeNames(owned, workspace, program, identities.types, state_plan);
}

pub fn nativeModules(owned: std.mem.Allocator, program: @import("zx").ir.Program) std.mem.Allocator.Error!@import("zx").ir.NativeModuleTable {
    const modules = program.native_modules;
    const count = modules.count();

    if (count == 0) return .{};

    const write = zx.facade.Operation(@import("generated_compiler_facade"), "NativeCatalogWrite", "native_catalog_write");
    const Names = std.meta.Child(write.Input);
    const source: Names = .{ .identities = modules.identities, .import_names = modules.import_names, .specifiers = modules.specifiers };

    const result = zx.columns.invoke(write.executeIn, owned, &source) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    return zx.columns.view(zx.ir.NativeModuleTable, result);
}

pub fn publishFunctionUnits(allocator: std.mem.Allocator, graph: references.Reachability, regular: []const u8, values: []const bool) std.mem.Allocator.Error![]generating.FunctionUnit {
    const Function = generating.FunctionUnit;
    const needed = graph.needed;
    var buffer: [2048]u8 align(@alignOf(u64)) = undefined;
    var backing = std.heap.BufferFirstAllocator.init(&buffer, allocator);
    var scratch = std.heap.ArenaAllocator.init(backing.allocator());

    defer scratch.deinit();

    const plan = zx.facade.Operation(@import("generated_compiler_facade"), "FunctionUnitPlan", "function_unit_plan");
    const Input = std.meta.Child(plan.Input);
    const input: Input = .{ .count = graph.count, .needed = needed, .regular = regular, .values = values };

    const planned = zx.columns.invoke(plan.executeIn, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    const units = try allocator.alloc(Function, planned.len);

    for (planned, units) |item, *unit| {
        unit.* = .{ .id = @fromBackingInt(item.id), .regular = item.regular };
    }

    return units;
}

pub const Batch = struct {
    const ir = @import("zx").ir;
    backing: std.mem.Allocator,
    program: ir.Program,
    names: generating.Names,
    analysis: generating.Analysis.Owned,
    cache: ?*Cache,
    borrow_cached: bool = false,
    public_members: []const generating.PublicMember = &.{},
    pub fn create(backing: std.mem.Allocator, program: ir.Program, identities: generating.Names, cache: ?*Cache) std.mem.Allocator.Error!Batch {
        return fromAnalysis(backing, program, identities, cache, try generating.Analysis.create(backing, program));
    }
    /// A batch over facts already computed for `program`, which it takes ownership of.
    pub fn fromAnalysis(backing: std.mem.Allocator, program: ir.Program, identities: generating.Names, cache: ?*Cache, analysis: generating.Analysis.Owned) Batch {
        return .{ .backing = backing, .program = program, .names = identities, .analysis = analysis, .cache = cache };
    }

    pub fn deinit(self: *Batch) void {
        self.analysis.deinit();

        self.* = undefined;
    }

    pub const Lookup = struct { name: []const u8, key: [32]u8, source: ?[]const u8 };

    pub fn emit(self: *const Batch, owned: std.mem.Allocator, unit: generating.Unit) generating.Error![]const u8 {
        if (self.cache == null) return self.generate(owned, default_backing, unit, null);

        var scratch = std.heap.ArenaAllocator.init(default_backing);

        defer scratch.deinit();

        const found = try self.lookup(scratch.allocator(), unit);

        if (found.source) |source| return owned.dupe(u8, source);

        const source = try self.generate(owned, default_backing, unit, null);

        errdefer owned.free(source);

        try self.remember(found, source);

        return source;
    }

    /// Cache identity and cached source of one unit; names and keys live in `scratch`.
    pub fn lookup(self: *const Batch, scratch: std.mem.Allocator, unit: generating.Unit) generating.Error!Lookup {
        var found = try self.identify(scratch, unit);
        found.source = if (self.cache) |store| try store.get(found.name, found.key) else null;

        return found;
    }
    /// The cache name and key of a unit; pure, so threads may identify units of one batch together.
    pub fn identify(self: *const Batch, scratch: std.mem.Allocator, unit: generating.Unit) generating.Error!Lookup {
        const identity = try fingerprint.identify(scratch, self.program, self.names, unit, self.analysis.value, self.public_members);

        return .{ .name = identity.name.?, .key = identity.digest, .source = null };
    }

    pub fn identifyWithScratch(self: *const Batch, owned: std.mem.Allocator, scratch: std.mem.Allocator, unit: generating.Unit) generating.Error!Lookup {
        const identity = try fingerprint.identifyWithScratch(owned, scratch, self.program, self.names, unit, self.analysis.value, self.public_members);

        return .{ .name = identity.name.?, .key = identity.digest, .source = null };
    }
    /// Pure generation of one unit; threads may share a batch when each passes its own `owned` and a thread-safe `backing`.
    pub fn generate(self: *const Batch, owned: std.mem.Allocator, backing: std.mem.Allocator, unit: generating.Unit, scratch: ?*generating.TypeScratch) generating.Error![]u8 {
        if (unit == .entry and self.public_members.len != 0) return generating.publicEntry(owned, backing, self.program, self.names, self.analysis.value, self.public_members);

        return generating.analyzedWithScratch(owned, backing, self.program, self.names, unit, self.analysis.value, scratch);
    }
    pub fn remember(self: *const Batch, found: Lookup, source: []const u8) std.mem.Allocator.Error!void {
        const store = self.cache orelse return;
        store.generated += 1;

        try store.put(found.name, found.key, source);
    }
};

pub const Sources = struct {
    /// One unit to generate and the batch whose program and facts it comes from.
    const Job = struct { batch: *const Batch, unit: generating.Unit };

    /// Public entries, the shared types file, then reachable functions.
    pub const Jobs = struct {
        batch: *const Batch,
        entries: []const Batch = &.{},
        types: bool = false,
        functions: []const generating.FunctionUnit,
        fn count(self: Jobs) usize {
            return self.entries.len + @intFromBool(self.types) + self.functions.len;
        }
        fn at(self: Jobs, position: usize) Job {
            if (position < self.entries.len) return .{ .batch = &self.entries[position], .unit = .entry };

            const offset = position - self.entries.len;

            if (self.types and offset == 0) return .{ .batch = self.batch, .unit = .types };

            const function = self.functions[offset - @intFromBool(self.types)];

            return .{ .batch = self.batch, .unit = function.unit() };
        }
    };
    fn runWorker(task: anytype, context: anytype, count: usize, pending: ?[]const u64, comptime chunk: usize) void {
        while (task.failure.load(.monotonic) == 0) {
            const first = task.next.fetchAdd(chunk, .monotonic);

            if (first >= count) return;

            for (first..first + @min(chunk, count - first)) |row| {
                const job = task.jobs.at(if (pending) |positions| positions[row] else row);

                context.step(row, job) catch |err| {
                    _ = task.failure.cmpxchgStrong(0, @intFromError(err), .monotonic, .monotonic);

                    return;
                };
            }
        }
    }

    /// Identifies every unit and fetches its cached source.
    const Search = struct {
        jobs: *const Jobs,
        lookups: []Batch.Lookup,
        fetched: []Cache.Fetched,
        next: std.atomic.Value(usize) = .init(0),
        failure: std.atomic.Value(u32) = .init(0),
        fn run(self: *Search, arena: *zx.Arena) void {
            var scratch = zx.Arena.init(default_backing);

            defer scratch.deinit();

            var context = SearchWorker{ .task = self, .allocator = arena.allocator(), .scratch = &scratch };

            runWorker(self, &context, self.lookups.len, null, 8);
        }
    };
    const SearchWorker = struct {
        task: *Search,
        allocator: std.mem.Allocator,
        scratch: *zx.Arena,
        fn step(self: *SearchWorker, row: usize, job: Job) generating.Error!void {
            const cache = job.batch.cache orelse return;
            const scratch = self.scratch.allocator();

            defer self.scratch.reset(256 << 10);

            const found = try job.batch.identifyWithScratch(self.allocator, scratch, job.unit);

            self.task.lookups[row] = found;
            self.task.fetched[row] = try cache.fetchWithScratch(found.name, found.key, .shared, scratch);
        }
    };

    /// Generates every unit no cached source covers.
    const Work = struct {
        jobs: *const Jobs,
        pending: ?[]const u64,
        results: []Publication.Result,
        next: std.atomic.Value(usize) = .init(0),
        failure: std.atomic.Value(u32) = .init(0),
        fn run(self: *Work, arena: *zx.Arena) void {
            var context = RenderWorker{
                .task = self,
                .output = arena.allocator(),
                .scratch = .init(default_backing),
                .types = .init(default_backing),
            };

            defer context.scratch.deinit();
            defer context.types.deinit();
            runWorker(self, &context, self.results.len, self.pending, 1);
        }
    };
    const RenderWorker = struct {
        task: *Work,
        output: std.mem.Allocator,
        scratch: zx.Arena,
        types: generating.TypeScratch,
        fn step(self: *RenderWorker, row: usize, job: Job) generating.Error!void {
            const scratch = self.scratch.allocator();
            const backing = if (job.unit == .types) default_backing else scratch;
            const cache_owned = job.batch.cache != null;
            const source = try job.batch.generate(if (cache_owned) std.heap.smp_allocator else self.output, backing, job.unit, &self.types);

            self.task.results[row] = if (cache_owned) .{ .source = source, .owned = source } else .{ .source = source };

            self.scratch.reset(256 << 10);
        }
    };
    /// Sources of `jobs` in order: cached units are copied into one buffer, the rest are generated; the search, the copies
    /// and the generation run on all cores.
    pub fn createJobs(owned: std.mem.Allocator, jobs: Jobs) generating.Error![][]const u8 {
        var scratch = std.heap.ArenaAllocator.init(default_backing);

        defer scratch.deinit();

        const temporary = scratch.allocator();
        const count = jobs.count();
        const sources = try owned.alloc([]const u8, count);

        if (count == 0) return sources;

        const arenas = try temporary.alloc(zx.Arena, @min(count, zx.parallel.width(), 16));

        for (arenas) |*arena| arena.* = .init(default_backing);

        defer for (arenas) |*arena| arena.deinit();

        var frame: Frame = .{
            .owned = owned,
            .temporary = temporary,
            .jobs = &jobs,
            .arenas = arenas,
            .sources = sources,
        };

        errdefer frame.release();

        var buffer: [1024]u8 = undefined;
        var buffered = std.heap.BufferFirstAllocator.init(&buffer, temporary);
        var pending: ?[]const u64 = null;

        if (jobs.batch.cache != null) {
            try frame.fetch();

            const cached = &frame.cached.?;
            const cache_sources = zx.memory.borrowReadColumn(?[]u8, "source", cached.fetched);
            const kinds = zx.memory.borrowReadColumn(Cache.Fetched.Kind, "kind", cached.fetched);

            const disk: Workflow.Disk = .{
                .kinds = zx.columns.pointer(@FieldType(Workflow.Disk, "kinds"), @as(*const @TypeOf(kinds), &kinds)),
                .stored = @backingInt(Cache.Fetched.Kind.stored),
                .invalid = @backingInt(Cache.Fetched.Kind.invalid),
                .failed = @backingInt(Cache.Fetched.Kind.failed),
                .writer_active = cached.cache.writer != null,
            };

            const lookup: Workflow.Lookup = .{
                .count = cached.fetched.len,
                .limit = std.math.maxInt(usize),
                .sources = zx.columns.pointer(@FieldType(Workflow.Lookup, "sources"), @as(*const @TypeOf(cache_sources), &cache_sources)),
                .disk = if (cached.cache.storage != null) &disk else null,
            };

            const res = Workflow.entry.executeIn(buffered.allocator(), &.{
                .lookup = &lookup,
                .publication = null,
            }) catch |err| return generationError(err);

            const hit = res.cached.?;

            if (hit.reused.sources.len != 0) try frame.copy(hit.reused.*);
            try frame.record(hit.record);

            pending = hit.pending;
        }

        if (pending == null or pending.?.len != 0) {
            const gen_count = if (pending) |positions| positions.len else count;

            try frame.generate(gen_count, pending);

            if (pending) |positions| {
                try frame.commit(positions);
            } else {
                const pub_sources = zx.memory.borrowReadColumn(?[]const u8, "source", frame.results);

                const publication: Workflow.Published = .{
                    .items = zx.columns.pointer(@FieldType(Workflow.Published, "items"), @as(*const zx.memory.ReadColumn, &pub_sources)),
                    .count = frame.results.len,
                    .limit = std.math.maxInt(usize),
                    .positions = null,
                    .reused = null,
                };

                const res = Workflow.entry.executeIn(buffered.allocator(), &.{
                    .lookup = null,
                    .publication = &publication,
                }) catch |err| return generationError(err);

                try frame.copy(res.packing.?.*);
            }
        }

        return sources;
    }
    const CacheWork = struct {
        cache: *Cache,
        lookups: []const Batch.Lookup,
        fetched: []Cache.Fetched,
        fn record(self: *const CacheWork, first: usize, end: usize) std.mem.Allocator.Error!void {
            for (self.lookups[first..end], self.fetched[first..end]) |found, *fetched| {
                _ = try self.cache.record(found.name, found.key, fetched);
            }
        }
    };
    const Frame = struct {
        owned: std.mem.Allocator,
        temporary: std.mem.Allocator,
        jobs: *const Jobs,
        arenas: []zx.Arena,
        sources: [][]const u8,
        cached: ?CacheWork = null,
        results: []Publication.Result = &.{},
        fn release(self: *const Frame) void {
            if (self.cached) |*cached| {
                for (cached.fetched) |fetched| cached.cache.releaseFetched(fetched);

                for (self.results) |result| {
                    if (result.owned) |source| std.heap.smp_allocator.free(source);
                }
            }
        }
        fn fetch(self: *Frame) generating.Error!void {
            const count = self.sources.len;
            const cache = self.jobs.batch.cache.?;

            var search: Search = .{
                .jobs = self.jobs,
                .lookups = try self.temporary.alloc(Batch.Lookup, count),
                .fetched = try self.temporary.alloc(Cache.Fetched, count),
            };

            @memset(search.fetched, .{});

            self.cached = .{ .cache = cache, .lookups = search.lookups, .fetched = search.fetched };

            try spread(Search, &search, self.arenas[0..@min(self.arenas.len, count)]);
        }
        fn record(self: *const Frame, plan: anytype) std.mem.Allocator.Error!void {
            const cached = &self.cached.?;
            const end: usize = @intCast(plan.end);
            const stored = plan.stored orelse return cached.record(0, end);
            var reverse = std.mem.reverseIterator(stored[0..end]);

            while (reverse.next()) |row| {
                const index: usize = @intCast(row);

                cached.record(index, index + 1) catch |err| {
                    cached.record(0, index) catch {};

                    return err;
                };
            }

            const totals = plan.accounting.?;
            cached.cache.reused += @intCast(totals.held);
            cached.cache.discarded += @intCast(totals.discarded);
            cached.cache.io_errors += @intCast(totals.failures);

            if (totals.last_failure) |index| cached.cache.last_io_error = cached.fetched[@intCast(index)].failure.?;
        }
        fn generate(self: *Frame, count: usize, pending: ?[]const u64) generating.Error!void {
            const results = try self.temporary.alloc(Publication.Result, count);

            if (pending != null) @memset(results, .{ .source = null });

            self.results = results;

            var work: Work = .{ .jobs = self.jobs, .pending = pending, .results = results };

            return spread(Work, &work, self.arenas[0..@min(self.arenas.len, count)]);
        }
        fn copy(self: *const Frame, packed_result: Workflow.Packed) std.mem.Allocator.Error!void {
            const data = try std.mem.concat(self.owned, u8, packed_result.chunks);

            for (packed_result.sources) |source| self.sources[@intCast(source.position)] = data[@intCast(source.start)..@intCast(source.end)];
        }
        fn commit(self: *const Frame, positions: []const u64) std.mem.Allocator.Error!void {
            const cached = &self.cached.?;
            const cache = cached.cache;
            const borrow = self.jobs.batch.borrow_cached;
            // Each stable cache row points to its most recent result, using one-based indices.
            const heads: []usize = if (borrow) try self.temporary.alloc(usize, cache.entries.values.items.len + positions.len) else &.{};

            @memset(heads, 0);

            for (positions, self.results, 0..) |row, *result, i| {
                const found = cached.lookups[@intCast(row)];
                const source = result.owned.?;
                const position = cache.entries.position(found.name);
                const entry_row = position.row orelse cache.entries.values.items.len;
                const head = if (borrow) &heads[entry_row] else null;

                if (position.row != null) {
                    const existing = cache.entries.values.items[entry_row];

                    if (std.mem.eql(u8, &existing.key, &found.key) and std.mem.eql(u8, existing.source, source)) {
                        self.sources[@intCast(row)] = if (head) |link| current: {
                            result.previous = link.*;
                            link.* = i + 1;

                            break :current existing.source;
                        } else try self.owned.dupe(u8, existing.source);

                        std.heap.smp_allocator.free(source);

                        result.source = null;
                        result.owned = null;

                        continue;
                    }

                    if (head) |link| if (link.* != 0) {
                        const saved = try self.owned.dupe(u8, existing.source);
                        var earlier = link.*;

                        while (earlier != 0) {
                            const previous = earlier - 1;

                            self.sources[@intCast(positions[previous])] = saved;

                            earlier = self.results[previous].previous;
                        }
                    };
                }

                const output = if (borrow) source else try self.owned.dupe(u8, source);

                cache.generated += 1;

                try cache.putSharedAt(position, found.name, found.key, source);

                if (head) |link| {
                    link.* = i + 1;
                    result.previous = 0;
                }

                self.sources[@intCast(row)] = output;

                result.source = null;
                result.owned = null;
            }
        }
    };
    const Workflow = struct {
        const entry = zx.facade.Operation(@import("generated_execution_compiler_facade"), "RunFunctionSources", "run_function_sources");
        const Input = std.meta.Child(entry.Input);
        const Output = std.meta.Child(entry.Output);
        const Packed = std.meta.Child(@typeInfo(@FieldType(Output, "packing")).optional.child);
        const Published = std.meta.Child(@typeInfo(@FieldType(Input, "publication")).optional.child);
        const Lookup = std.meta.Child(@typeInfo(@FieldType(Input, "lookup")).optional.child);
        const Disk = std.meta.Child(@typeInfo(@FieldType(Lookup, "disk")).optional.child);
    };

    fn generationError(err: anyerror) generating.Error {
        return switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            error.InvalidNames => error.InvalidNames,
            error.InvalidFunction => error.InvalidFunction,
            else => unreachable,
        };
    }

    /// Runs `task` on this thread and the shared workers, one arena per participant, and reports the first failure.
    fn spread(comptime Task: type, task: *Task, arenas: []zx.Arena) generating.Error!void {
        if (arenas.len == 0) return;

        const Shared = struct {
            task: *Task,
            arenas: []zx.Arena,
            fn run(self: *@This(), participant: usize) void {
                self.task.run(&self.arenas[participant]);
            }
        };

        var shared = Shared{ .task = task, .arenas = arenas };

        zx.parallel.spread(Shared, &shared, Shared.run, arenas.len);

        const code = task.failure.load(.monotonic);

        if (code != 0) return @errorCast(@errorFromInt(@as(u16, @intCast(code))));
    }
    const Publication = struct {
        pub const Result = struct { source: ?[]const u8, owned: ?[]u8 = null, previous: usize = 0 };
    };
};

pub const state = struct {
    const frontend = @import("frontend");
    const state_codegen = @import("genz").zx.state;
    pub const Options = struct { analysis: *const frontend.AnalysisResult, cache: ?*Cache = null };
    pub const Error = names.Error || error{ InvalidAnalysis, MissingInitializer, InvalidInitializer, DuplicateState };

    pub fn append(bundle: *Modules.Bundle, options: Options) state.Error!void {
        var scratch = std.heap.ArenaAllocator.init(bundle.arena.child_allocator);

        defer scratch.deinit();

        const temporary = scratch.allocator();

        if (!try available(temporary, bundle, options.analysis)) return;

        const program = options.analysis.value.ir;
        const allocator = bundle.arena.allocator();
        const shared = try names.create(allocator, bundle.arena.child_allocator, program, options.analysis.nominal_types);
        var bindings: Bindings = .{ .allocator = allocator, .temporary = temporary, .initializers = bundle.store_initializers, .cache = options.cache };
        const independent = try frontend.storesOwnValues(bundle.arena.child_allocator, program);

        try Publication.appendFile(bundle, try bind(&bindings, &program, shared, bundle.requirements, null, independent));
    }
    pub const Bindings = struct {
        allocator: std.mem.Allocator,
        temporary: std.mem.Allocator,
        initializers: []const StoreInitializer,
        cache: ?*Cache,
        buckets: []const u64 = &.{},
    };
    pub fn bind(bindings: *Bindings, program: *const zx.ir.Program, shared: generating.Names, requirements: ?state_codegen.Requirements, application: ?[]const u8, independent: bool) state.Error!File {
        const entry = Publication.entry;
        const Input = std.meta.Child(entry.Input);
        const Request = std.meta.Child(@FieldType(Input, "bindings"));
        const Stores = std.meta.Child(@FieldType(Request, "stores"));
        const Initializers = std.meta.Child(@FieldType(Request, "initializers"));
        const stores = zx.columns.borrow(Stores, &program.stores);
        const initializers = borrowInitializers(bindings.initializers);
        const capabilities = requirements orelse state_codegen.Requirements{};

        const input: Input = .{
            .bindings = &.{
                .stores = &stores,
                .type_names = shared.types,
                .initializers = &initializers.bind(Initializers),
                .has_requirements = requirements != null,
                .buckets = bindings.buckets,
                .application = application,
            },
            .writable = program.stores.writable,
            .independent = independent,
            .io = capabilities.io,
            .process = capabilities.process,
            .cached = bindings.cache != null,
        };

        const plan = entry.executeIn(bindings.allocator, &input) catch |err| return failure(err);

        switch (plan.status) {
            .Ready => {},
            .MissingInitializer => return error.MissingInitializer,
            .InvalidInitializer => return error.InvalidInitializer,
            .InvalidAnalysis => return error.InvalidAnalysis,
            else => unreachable,
        }

        bindings.buckets = plan.buckets;

        const file = plan.file.?;
        const allocator = bindings.allocator;

        const source = if (file.cache_key) |key|
            if (try bindings.cache.?.get(file.name, key[0..32].*)) |hit|
                try allocator.dupe(u8, hit)
            else blk: {
                const rendered = try renderState(allocator, file.render.?);

                bindings.cache.?.generated += 1;

                try bindings.cache.?.put(file.name, key[0..32].*, rendered);

                break :blk rendered;
            }

        else
            try renderState(allocator, file.render.?);

        return .{ .name = file.name, .source = source, .imports = file.imports };
    }
    fn renderState(allocator: std.mem.Allocator, render: anytype) std.mem.Allocator.Error![]const u8 {
        const capabilities: state_codegen.Requirements = .{ .io = render.io, .process = render.process };
        var columns = state_codegen.ObjectColumns.fromBindings(render.imports, render.writable, render.independent);

        columns.application = render.application;

        return state_codegen.renderColumns(allocator, columns, capabilities, true);
    }
    fn available(allocator: std.mem.Allocator, bundle: *const Modules.Bundle, analysis: *const frontend.AnalysisResult) state.Error!bool {
        const entry = zx.facade.Operation(@import("generated_compiler_facade"), "StateAvailable", "state_available");
        const valid_ir = analysis.value == .ir;
        const count = if (valid_ir) analysis.value.ir.stores.count() else 0;
        const Input = std.meta.Child(entry.Input);
        var scratch = std.heap.ArenaAllocator.init(allocator);

        defer scratch.deinit();

        const Row = std.meta.Child(std.meta.Elem(@FieldType(Input, "modules")));
        const rows = try scratch.allocator().alloc(Row, bundle.modules.len);

        for (bundle.modules, rows) |item, *slot| slot.* = .{ .name = item.name, .source = item.source, .imports = item.imports };

        const input: Input = .{ .valid_ir = valid_ir, .store_count = count, .modules = try zx.columns.pointers(@FieldType(Input, "modules"), scratch.allocator(), rows) };
        const status = entry.executeIn(scratch.allocator(), &input) catch |err| return failure(err);

        return switch (status) {
            .Ready => true,
            .NoChange => false,
            .InvalidAnalysis => error.InvalidAnalysis,
            .DuplicateState => error.DuplicateState,
            else => unreachable,
        };
    }

    fn failure(err: anyerror) std.mem.Allocator.Error {
        return switch (err) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
            else => unreachable,
        };
    }
    const Publication = struct {
        const entry = zx.facade.Operation(@import("generated_execution_compiler_facade"), "PublishState", "publish_state");

        fn appendFile(bundle: *Modules.Bundle, file: Modules.File) std.mem.Allocator.Error!void {
            const old = bundle.modules;
            const files = try bundle.arena.allocator().alloc(Modules.File, old.len + 1);

            @memcpy(files[0..old.len], old);

            files[old.len] = file;
            bundle.modules = files;
            bundle.state_module = file.name;
        }
    };
};

pub const Backend = struct {
    pub const file_ledger = @import("output.zig");
    const modules = Modules;
    const library = @import("library.zig");
    pub const LibraryBundle = library.Bundle;
    pub const LibraryOptions = library.Options;
    pub const ModuleBundle = modules.Bundle;
    pub const ModuleFile = modules.File;
    pub const GenerationCache = Cache;
    pub const host = @import("genz").host;
    pub const constant_namespace = @import("genz").zx.constant_namespace;
    pub const abi_view = @import("genz").zx.modules.abi_view;
    pub const gateway = library.Gateway;
    pub const partition = file_ledger.Partition;
    pub const store_initializers = library.store_initializers;
    pub const state = Modules.state;
    /// The vectorized substring search generated-code scans share.
    pub const search = struct {
        pub fn find(haystack: []const u8, start: usize, needle: []const u8) ?usize {
            return std.mem.indexOfPos(u8, haystack, start, needle);
        }
    };

    pub fn emitLibrary(allocator: std.mem.Allocator, result: *const @import("../../library/root.zig").Result) (library.Error || error{ InvalidIr, UnverifiedContracts })!LibraryBundle {
        return emitLibraryCached(allocator, result, null);
    }

    pub fn emitLibraryCached(allocator: std.mem.Allocator, result: *const @import("../../library/root.zig").Result, cache: ?*GenerationCache) (library.Error || error{ InvalidIr, UnverifiedContracts })!LibraryBundle {
        try trusted(allocator, result.program);

        return library.createCached(allocator, result, cache);
    }
    /// Analysis and memo allocators must be threadsafe, and no other call may use the memo until this returns.
    pub fn emitLibraryFilesCachedConcurrentWith(allocator: std.mem.Allocator, output: std.mem.Allocator, result: *const @import("../../library/root.zig").Result, cache: ?*GenerationCache, options: LibraryOptions) (library.Error || error{ InvalidIr, UnverifiedContracts })!LibraryBundle {
        try trusted(allocator, result.program);

        return library.createFilesCachedConcurrentWith(allocator, output, result, cache, options);
    }

    pub fn emitModules(allocator: std.mem.Allocator, analysis: *const @import("frontend").AnalysisResult) (modules.Error || error{ InvalidIr, UnverifiedContracts })!ModuleBundle {
        return emitModulesCached(allocator, analysis, null);
    }

    pub fn emitModulesCached(allocator: std.mem.Allocator, analysis: *const @import("frontend").AnalysisResult, cache: ?*GenerationCache) (modules.Error || error{ InvalidIr, UnverifiedContracts })!ModuleBundle {
        if (analysis.value != .ir) return error.InvalidAnalysis;
        try trusted(allocator, analysis.value.ir);

        return modules.createCached(allocator, analysis, cache);
    }
    pub fn emit(allocator: std.mem.Allocator, program: zx.ir.Program) (std.mem.Allocator.Error || error{ InvalidIr, UnverifiedContracts, NativeRequiresBundle })![]u8 {
        return emitWithConcurrency(allocator, program, false);
    }
    /// `allocator` and its parents must be threadsafe.
    pub fn emitConcurrent(allocator: std.mem.Allocator, program: zx.ir.Program) (std.mem.Allocator.Error || error{ InvalidIr, UnverifiedContracts, NativeRequiresBundle })![]u8 {
        return emitWithConcurrency(allocator, program, true);
    }
    fn emitWithConcurrency(allocator: std.mem.Allocator, program: zx.ir.Program, comptime concurrent: bool) (std.mem.Allocator.Error || error{ InvalidIr, UnverifiedContracts, NativeRequiresBundle })![]u8 {
        try validate(allocator, program);
        if (program.native_modules.count() != 0) return error.NativeRequiresBundle;

        return if (concurrent) @import("genz").zx.emitConcurrent(allocator, program) else @import("genz").zx.emit(allocator, program);
    }

    pub const Bundle = @import("genz").zx.Bundle;

    pub fn emitBundle(allocator: std.mem.Allocator, program: zx.ir.Program) (std.mem.Allocator.Error || error{ InvalidIr, UnverifiedContracts })!Backend.Bundle {
        try validate(allocator, program);

        return @import("genz").zx.bundle(allocator, program);
    }
    fn validate(allocator: std.mem.Allocator, program: zx.ir.Program) (std.mem.Allocator.Error || error{ InvalidIr, UnverifiedContracts })!void {
        if (try @import("frontend").validateIr(allocator, program) != null) return error.InvalidIr;

        return verified(program);
    }

    /// Libraries and analysis results were validated where they entered the process, so only debug builds fully re-check their IR.
    fn trusted(allocator: std.mem.Allocator, program: zx.ir.Program) (std.mem.Allocator.Error || error{ InvalidIr, UnverifiedContracts })!void {
        if (program.version != zx.ir_version) return error.InvalidIr;
        if (@import("frontend").checks_internal_ir) return validate(allocator, program);

        return verified(program);
    }
    fn verified(program: zx.ir.Program) error{UnverifiedContracts}!void {
        if (@import("../../verification/root.zig").hasContracts(&program)) return error.UnverifiedContracts;
    }
};
