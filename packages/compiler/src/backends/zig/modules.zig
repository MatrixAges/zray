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
    requirements: ?state.Requirements = null,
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

        const identities = try names.createWith(owned, allocator, program, analysis.nominal_types, .{ .io = facts.value.io, .process = facts.value.process });

        break :batch Batch.fromAnalysis(allocator, program, identities, cache, facts);
    };

    defer batch.deinit();

    const identities = batch.names;
    const graph = try references.plan(allocator, allocator, program.functions, &.{&program}, &.{});

    defer allocator.free(graph.needed);

    const thread_needed = try references.thread(allocator, allocator, program, &.{&program}, identities.functions, graph.needed, batch.analysis.value.value.values);

    defer allocator.free(thread_needed);

    batch.thread_needed = thread_needed;

    const entry = File{ .name = "application", .source = try batch.emit(owned, .entry), .imports = try references.imports(owned, allocator, program.expressions, program.contracts, identities.functions, &.{}) };
    const native_modules = try nativeModules(owned, program);
    const units = try publishFunctionUnits(batch.backing, graph, &.{}, batch.analysis.value.value.values);

    defer batch.backing.free(units);

    const root_sources = [_][]const u8{entry.source};
    const modules = try functionFilesFrom(owned, &batch, units, native_modules.import_names, &root_sources, &.{});
    const type_source = try batch.emit(owned, .types);
    const type_names = try typeNamesAnalyzed(owned, batch.backing, program, identities, batch.analysis.value.value.state);
    const signature: Signature = .{ .types = try @import("frontend").type_table.copy(owned, program.types), .input = program.input_type, .output = program.output_type };
    const flags = batch.analysis.value.entry_flags;

    return .{
        .requirements = .{ .io = flags.io, .process = flags.process },
        .arena = arena,
        .entry = entry,
        .types = type_source,
        .modules = modules,
        .type_names = type_names,
        .native_modules = native_modules,
        .signature = signature,
    };
}

pub fn emitBacked(output: std.mem.Allocator, backing: std.mem.Allocator, program: @import("zx").ir.Program, identities: generating.Names, unit: fingerprint.Unit, cache: ?*Cache) Error![]const u8 {
    var scratch = std.heap.ArenaAllocator.init(backing);

    defer scratch.deinit();

    var batch = try Batch.create(backing, try @import("genz").zx.prepareWithWorkspace(scratch.allocator(), backing, program), identities, cache);

    defer batch.deinit();

    return batch.emit(output, unit);
}

pub fn functionFilesFrom(owned: std.mem.Allocator, batch: *const Batch, units: []generating.FunctionUnit, native_names: []const []const u8, root_sources: []const []const u8, initializers: []const File) Error![]const File {
    if (units.len == 0) return initializers;

    const sources = sources: {
        var calls_scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);

        defer calls_scratch.deinit();

        break :sources try Sources.completeRegularCalls(owned, calls_scratch.allocator(), batch, units, root_sources, initializers);
    };

    var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer scratch.deinit();

    const registration = zx.facade.Operation(@import("generated_compiler_facade"), "FunctionFilesRegister", "function_files_register");
    const functions = &batch.program.functions;
    const function_names = batch.names.functions;
    const Input = registration.ValueInput;
    const Registry = @FieldType(Input, "registry");
    const Functions = @FieldType(Input, "functions");
    const MetaIn = @typeInfo(@FieldType(Input, "meta")).optional.child;
    const MetaFns = @FieldType(MetaIn, "functions");
    const ids = zx.memory.borrowReadColumn(zx.ir.FunctionId, "id", units);
    const regular = zx.memory.borrowReadColumn(bool, "regular", units);
    const init_columns = zx.memory.borrowReadFields(.{ .names = "name", .sources = "source", .imports = "imports" }, initializers);
    const types = zx.ir.TypeTable.borrow(@FieldType(MetaIn, "types"), batch.program.types);
    const a = batch.analysis.value;

    const result = registration.executeCanonical(scratch.allocator(), .{
        .registry = .{ .keys = function_names, .ids = zx.columns.pointer(@FieldType(Registry, "ids"), &ids), .sources = sources },
        .functions = .{
            .expressions = zx.columns.slice(@FieldType(Functions, "expressions"), functions.expressions),
            .contracts = zx.columns.slice(@FieldType(Functions, "contracts"), functions.contracts),
        },
        .names = function_names,
        .initializers = init_columns.bind(@FieldType(Input, "initializers")),
        .externals = functions.externals,
        .external_modules = functions.external.modules,
        .native_names = native_names,
        .meta = .{
            .types = types,
            .functions = .{
                .stores = zx.columns.slice(@FieldType(MetaFns, "stores"), functions.stores),
                .expressions = zx.columns.slice(@FieldType(MetaFns, "expressions"), functions.expressions),
                .contracts = zx.columns.slice(@FieldType(MetaFns, "contracts"), functions.contracts),
                .control = zx.columns.slice(@FieldType(MetaFns, "control"), functions.control),
                .roots = functions.roots,
                .input_types = functions.input_types,
                .output_types = functions.output_types,
                .externals = functions.externals,
            },
            .analysis = .{ .values = a.value.values, .local = a.value.local, .pure = a.value.pure, .io = a.io, .process = a.process, .tasks = a.tasks, .thread = batch.thread_needed },
            .unit_regular = zx.columns.pointer(@FieldType(MetaIn, "unit_regular"), @as(*const @TypeOf(regular), &regular)),
            .unit_count = units.len,
        },
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    if (!result.valid) return error.ConflictingFunction;

    const published = result.published.?;
    const output = try owned.alloc(File, published.len);

    for (published, output) |item, *slot| {
        const variants = if (item.variants.len == 0) &.{} else try owned.dupe([]const u8, item.variants);

        slot.* = .{ .name = item.name, .source = item.source, .imports = if (item.imports.len == 0) &.{} else try owned.dupe([]const u8, item.imports), .variants = variants, .inline_names = if (item.inline_names.len == 0) &.{} else variants };
    }

    return output;
}

pub fn typeNamesAnalyzed(owned: std.mem.Allocator, workspace: std.mem.Allocator, program: @import("zx").ir.Program, identities: generating.Names, state_plan: @import("genz").zx.state_value.Analysis) std.mem.Allocator.Error![]const []const u8 {
    return generating.typeNames(owned, workspace, program, identities.types, state_plan);
}

pub fn nativeModules(owned: std.mem.Allocator, program: @import("zx").ir.Program) std.mem.Allocator.Error!@import("zx").ir.NativeModuleTable {
    const modules = program.native_modules;

    if (modules.count() == 0) return .{};

    const write = zx.facade.Operation(@import("generated_compiler_facade"), "NativeCatalogWrite", "native_catalog_write");
    const source: write.ValueInput = .{ .identities = modules.identities, .import_names = modules.import_names, .specifiers = modules.specifiers };

    const result = zx.columns.invoke(write.executeCanonical, owned, &source) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    return zx.columns.view(zx.ir.NativeModuleTable, result);
}

pub fn publishFunctionUnits(allocator: std.mem.Allocator, graph: references.Reachability, regular: []const u8, values: []const bool) std.mem.Allocator.Error![]generating.FunctionUnit {
    var buffer: [2048]u8 align(@alignOf(u64)) = undefined;
    var backing = std.heap.BufferFirstAllocator.init(&buffer, allocator);
    var scratch = std.heap.ArenaAllocator.init(backing.allocator());

    defer scratch.deinit();

    const plan = zx.facade.Operation(@import("generated_compiler_facade"), "FunctionUnitPlan", "function_unit_plan");
    const input: plan.ValueInput = .{ .count = graph.count, .needed = graph.needed, .regular = regular, .values = values };

    const planned = zx.columns.invoke(plan.executeCanonical, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    return zx.columns.bridge([]generating.FunctionUnit, allocator, planned);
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
    thread_needed: []const bool = &.{},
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
        return self.emitWithScratch(owned, default_backing, null, unit);
    }
    pub fn emitWithScratch(self: *const Batch, owned: std.mem.Allocator, backing: std.mem.Allocator, type_scratch: ?*generating.TypeScratch, unit: generating.Unit) generating.Error![]const u8 {
        if (self.cache == null) return self.generate(owned, backing, unit, type_scratch);

        var scratch = std.heap.ArenaAllocator.init(backing);

        defer scratch.deinit();

        const found = try self.lookup(scratch.allocator(), unit);

        if (found.source) |source| return owned.dupe(u8, source);

        const source = try self.generate(owned, backing, unit, type_scratch);

        errdefer owned.free(source);

        if (self.cache) |store| {
            store.generated += 1;

            try store.put(found.name, found.key, source);
        }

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
        const identity = try fingerprint.identify(scratch, self.program, self.names, unit, self.analysis.value, self.public_members, self.needsThread(unit));

        return .{ .name = identity.name.?, .key = identity.digest, .source = null };
    }

    pub fn identifyWithScratch(self: *const Batch, owned: std.mem.Allocator, scratch: std.mem.Allocator, unit: generating.Unit) generating.Error!Lookup {
        const identity = try fingerprint.identifyWithScratch(owned, scratch, self.program, self.names, unit, self.analysis.value, self.public_members, self.needsThread(unit));

        return .{ .name = identity.name.?, .key = identity.digest, .source = null };
    }
    /// Pure generation of one unit; threads may share a batch when each passes its own `owned` and a thread-safe `backing`.
    pub fn generate(self: *const Batch, owned: std.mem.Allocator, backing: std.mem.Allocator, unit: generating.Unit, scratch: ?*generating.TypeScratch) generating.Error![]u8 {
        if (unit == .entry and self.public_members.len != 0) return generating.publicEntry(owned, backing, self.program, self.names, self.analysis.value, self.public_members);

        return generating.analyzedWithThread(owned, backing, self.program, self.names, unit, self.analysis.value, scratch, self.thread_needed);
    }
    fn needsThread(self: *const Batch, unit: generating.Unit) ?bool {
        return switch (unit) {
            .function, .regular => |id| generating.threadNeededFor(self.program, self.analysis.value, id, self.thread_needed),
            .entry, .types => null,
        };
    }
};

pub const Sources = struct {
    /// One unit to generate and the batch whose program and facts it comes from.
    const Job = struct { batch: *const Batch, unit: generating.Unit };

    /// Public entries, the shared types file, then reachable functions.
    pub const Jobs = struct {
        batch: *const Batch,
        functions: []const generating.FunctionUnit,
        positions: ?[]const usize = null,
        force_regular: bool = false,
        fn count(self: Jobs) usize {
            return if (self.positions) |pos| pos.len else self.functions.len;
        }
        fn at(self: Jobs, position: usize) Job {
            const index = if (self.positions) |pos| pos[position] else position;
            var fn_unit = self.functions[index];

            if (self.force_regular) fn_unit.regular = true;

            return .{ .batch = self.batch, .unit = fn_unit.unit() };
        }
    };
    fn runWorker(task: anytype, context: anytype, count: usize, offset: usize, pending: ?[]const u64, comptime chunk: usize) void {
        while (task.failure.load(.monotonic) == 0) {
            const first = task.next.fetchAdd(chunk, .monotonic);

            if (first >= count) return;

            for (first..first + @min(chunk, count - first)) |row| {
                const job = task.jobs.at(if (pending) |positions| positions[row] else offset + row);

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
        fn run(self: *Search, _: usize, arena: *zx.Arena) void {
            var scratch = zx.Arena.init(std.heap.page_allocator);

            defer scratch.deinit();

            var context = SearchWorker{ .task = self, .allocator = arena.allocator(), .scratch = &scratch };

            runWorker(self, &context, self.lookups.len, 0, null, 8);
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
        offset: usize = 0,
        pending: ?[]const u64,
        results: []Publication.Result,
        scratches: ?[]zx.Arena = null,
        type_scratches: []generating.TypeScratch,
        next: std.atomic.Value(usize) = .init(0),
        failure: std.atomic.Value(u32) = .init(0),
        fn run(self: *Work, participant: usize, arena: *zx.Arena) void {
            const scratch = if (self.scratches) |list| &list[participant] else arena;

            var context = RenderWorker{
                .task = self,
                .output = arena.allocator(),
                .scratch = scratch,
                .types = &self.type_scratches[participant],
            };

            runWorker(self, &context, self.results.len, self.offset, self.pending, 1);
        }
    };
    const RenderWorker = struct {
        task: *Work,
        output: std.mem.Allocator,
        scratch: *zx.Arena,
        types: *generating.TypeScratch,
        fn step(self: *RenderWorker, row: usize, job: Job) generating.Error!void {
            const direct_smp = job.batch.cache != null and !job.batch.cache.?.pack_sources;

            defer self.scratch.reset(128 << 10);

            const source = try job.batch.generate(if (direct_smp) std.heap.smp_allocator else self.output, self.scratch.allocator(), job.unit, self.types);

            self.task.results[row] = if (direct_smp) .{ .source = source, .owned = source } else .{ .source = source };
        }
    };

    const Workers = struct {
        arenas: []zx.Arena,
        scratches: ?[]zx.Arena,
        type_scratches: []generating.TypeScratch,
        fn init(allocator: std.mem.Allocator, count: usize, direct_smp: bool) std.mem.Allocator.Error!@This() {
            const worker_count = @min(count, zx.parallel.width(), 16);
            const arenas = try allocator.alloc(zx.Arena, worker_count);

            errdefer allocator.free(arenas);

            for (arenas) |*arena| arena.* = .init(std.heap.page_allocator);

            // Non-packing cached runs emit directly into smp_allocator, so `arenas` serves as worker scratch.
            const scratches: ?[]zx.Arena = if (!direct_smp) blk: {
                const list = try allocator.alloc(zx.Arena, arenas.len);

                for (list) |*item| item.* = .init(std.heap.page_allocator);

                break :blk list;
            } else null;

            errdefer if (scratches) |list| allocator.free(list);

            const type_scratches = try allocator.alloc(generating.TypeScratch, arenas.len);

            for (type_scratches) |*item| item.* = .init(std.heap.page_allocator);

            return .{ .arenas = arenas, .scratches = scratches, .type_scratches = type_scratches };
        }
        fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
            for (self.type_scratches) |*item| item.deinit();

            allocator.free(self.type_scratches);

            if (self.scratches) |list| {
                for (list) |*item| item.deinit();

                allocator.free(list);
            }

            for (self.arenas) |*arena| arena.deinit();

            allocator.free(self.arenas);
        }
    };
    /// Sources of `jobs` in order: cached units are copied into one buffer, the rest are generated; the search, the copies
    /// and the generation run on all cores.
    pub fn createJobs(owned: std.mem.Allocator, jobs: Jobs) generating.Error![][]const u8 {
        const count = jobs.count();

        if (count == 0) return owned.alloc([]const u8, 0);

        var workers = try Workers.init(std.heap.page_allocator, count, jobs.batch.cache != null and !jobs.batch.cache.?.pack_sources);

        defer workers.deinit(std.heap.page_allocator);

        return createJobsWith(owned, jobs, &workers);
    }
    fn createJobsWith(owned: std.mem.Allocator, jobs: Jobs, workers: *Workers) generating.Error![][]const u8 {
        var scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);

        defer scratch.deinit();

        const temporary = scratch.allocator();
        const count = jobs.count();
        const sources = try owned.alloc([]const u8, count);

        if (count == 0) return sources;

        const worker_count = @min(count, workers.arenas.len);
        const arenas = workers.arenas[0..worker_count];
        const scratches: ?[]zx.Arena = if (workers.scratches) |list| list[0..worker_count] else null;
        const type_scratches = workers.type_scratches[0..worker_count];

        defer for (arenas) |*arena| arena.reset(128 << 10);

        var frame: Frame = .{ .owned = owned, .temporary = temporary, .jobs = &jobs, .arenas = arenas, .scratches = scratches, .type_scratches = type_scratches, .sources = sources };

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

            const hit = (Workflow.entry.executeCanonical(buffered.allocator(), .{
                .lookup = .{
                    .count = cached.fetched.len,
                    .limit = std.math.maxInt(usize),
                    .sources = zx.columns.pointer(@FieldType(Workflow.Lookup, "sources"), @as(*const @TypeOf(cache_sources), &cache_sources)),
                    .disk = if (cached.cache.storage != null) disk else null,
                },
                .publication = null,
                .commit = null,
            }) catch |err| return generationError(err)).cached.?;

            if (hit.reused.sources.len != 0) try frame.copy(hit.reused);
            try frame.record(hit.record);

            pending = hit.pending;
        }

        if (pending) |positions| {
            if (positions.len != 0) {
                const cached = &frame.cached.?;

                for (positions) |pos| {
                    const slot = &cached.lookups[@intCast(pos)];

                    slot.name = try temporary.dupe(u8, slot.name);
                }

                for (arenas) |*arena| arena.reset(128 << 10);

                const batch_size: usize = 128;
                const batch_results = try temporary.alloc(Publication.Result, @min(positions.len, batch_size));
                var start: usize = 0;

                while (start < positions.len) : (start += batch_size) {
                    const chunk = positions[start..@min(positions.len, start + batch_size)];
                    const slice = batch_results[0..chunk.len];

                    @memset(slice, .{ .source = null });

                    try frame.generatePendingBatch(chunk, slice);
                    try frame.commit(chunk);
                    for (arenas) |*arena| arena.reset(128 << 10);
                }
            }
        } else {
            const batch_size: usize = 128;
            const batch_results = try temporary.alloc(Publication.Result, @min(count, batch_size));
            var start: usize = 0;

            while (start < count) : (start += batch_size) {
                const batch_len = @min(batch_size, count - start);
                const slice = batch_results[0..batch_len];

                try frame.generateBatch(start, slice);

                var total: usize = 0;

                for (slice) |item| total += item.source.?.len;

                const data = try owned.alloc(u8, total);
                var cursor: usize = 0;

                for (slice, 0..) |item, offset_i| {
                    const text = item.source.?;

                    @memcpy(data[cursor..][0..text.len], text);

                    sources[start + offset_i] = data[cursor..][0..text.len];
                    cursor += text.len;
                }

                for (arenas) |*arena| arena.reset(128 << 10);
            }
        }

        return sources;
    }
    const CacheWork = struct {
        cache: *Cache,
        lookups: []Batch.Lookup,
        fetched: []Cache.Fetched,
        fn record(self: *const CacheWork, first: usize, end: usize) std.mem.Allocator.Error!void {
            for (self.lookups[first..end], self.fetched[first..end]) |found, *fetched| _ = try self.cache.record(found.name, found.key, fetched);
        }
    };
    const Frame = struct {
        owned: std.mem.Allocator,
        temporary: std.mem.Allocator,
        jobs: *const Jobs,
        arenas: []zx.Arena,
        scratches: ?[]zx.Arena,
        type_scratches: []generating.TypeScratch,
        sources: [][]const u8,
        cached: ?CacheWork = null,
        results: []Publication.Result = &.{},
        fn release(self: *const Frame) void {
            if (self.cached) |*cached| {
                for (cached.fetched) |fetched| cached.cache.releaseFetched(fetched);
                for (self.results) |result| if (result.owned) |source| std.heap.smp_allocator.free(source);
            }
        }
        fn fetch(self: *Frame) generating.Error!void {
            const count = self.sources.len;
            var search: Search = .{ .jobs = self.jobs, .lookups = try self.temporary.alloc(Batch.Lookup, count), .fetched = try self.temporary.alloc(Cache.Fetched, count) };

            @memset(search.fetched, .{});

            self.cached = .{ .cache = self.jobs.batch.cache.?, .lookups = search.lookups, .fetched = search.fetched };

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

        fn generatePendingBatch(self: *Frame, pending: []const u64, results: []Publication.Result) generating.Error!void {
            self.results = results;

            var work: Work = .{ .jobs = self.jobs, .offset = 0, .pending = pending, .results = results, .scratches = self.scratches, .type_scratches = self.type_scratches };

            return spread(Work, &work, self.arenas[0..@min(self.arenas.len, pending.len)]);
        }
        fn generateBatch(self: *Frame, offset: usize, results: []Publication.Result) generating.Error!void {
            self.results = results;

            var work: Work = .{ .jobs = self.jobs, .offset = offset, .pending = null, .results = results, .scratches = self.scratches, .type_scratches = self.type_scratches };

            return spread(Work, &work, self.arenas[0..@min(self.arenas.len, results.len)]);
        }
        fn copy(self: *const Frame, packed_result: Workflow.Packed) std.mem.Allocator.Error!void {
            const data = try std.mem.concat(self.owned, u8, packed_result.chunks);

            for (packed_result.sources) |source| self.sources[@intCast(source.position)] = data[@intCast(source.start)..@intCast(source.end)];
        }
        fn commit(self: *const Frame, positions: []const u64) std.mem.Allocator.Error!void {
            const cached = &self.cached.?;
            const cache = cached.cache;
            const borrow = self.jobs.batch.borrow_cached;
            const lookup_names = zx.memory.borrowTextColumn("name", cached.lookups);
            const lookup_keys = zx.memory.borrowReadColumn([32]u8, "key", cached.lookups);
            const generated_sources = zx.memory.borrowReadColumn(?[]const u8, "source", self.results);
            const existing_keys = zx.memory.borrowReadColumn([32]u8, "key", cache.entries.values.items);
            const existing_sources = zx.memory.borrowReadColumn([]u8, "source", cache.entries.values.items);
            const CommitInput = @typeInfo(@FieldType(Workflow.Input, "commit")).optional.child;
            var commit_scratch = std.heap.ArenaAllocator.init(std.heap.page_allocator);

            defer commit_scratch.deinit();

            const plan = (Workflow.entry.executeCanonical(commit_scratch.allocator(), .{
                .lookup = null,
                .publication = null,
                .commit = .{
                    .positions = positions,
                    .borrow = borrow,
                    .lookup_names = zx.columns.pointer(@FieldType(CommitInput, "lookup_names"), &lookup_names),
                    .lookup_keys = zx.columns.pointer(@FieldType(CommitInput, "lookup_keys"), &lookup_keys),
                    .generated_sources = zx.columns.pointer(@FieldType(CommitInput, "generated_sources"), &generated_sources),
                    .cache_keys = cache.entries.keys.items,
                    .cache_buckets = cache.entries.buckets,
                    .existing_keys = zx.columns.pointer(@FieldType(CommitInput, "existing_keys"), &existing_keys),
                    .existing_sources = zx.columns.pointer(@FieldType(CommitInput, "existing_sources"), &existing_sources),
                },
            }) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else unreachable).committed.?;

            if (cache.pack_sources) {
                var total_new: usize = 0;

                for (self.results, plan.steps) |*result, step| {
                    if (!step.reuse) total_new += result.source.?.len;
                }

                const slab: []u8 = if (total_new != 0) try cache.allocSlab(total_new) else &.{};
                var cursor: usize = 0;

                for (positions, self.results, plan.steps) |row, *result, step| {
                    if (step.reuse) {
                        const found = cached.lookups[@intCast(row)];
                        const source = cache.entries.getPtr(found.name).?.source;

                        self.sources[@intCast(row)] = if (borrow) source else try self.owned.dupe(u8, source);
                    } else {
                        if (step.save_rows.len != 0) {
                            const saved = try self.owned.dupe(u8, step.save_source);

                            for (step.save_rows) |target| self.sources[@intCast(target)] = saved;
                        }

                        const found = cached.lookups[@intCast(row)];
                        const src = result.source.?;
                        const dst = slab[cursor..][0..src.len];

                        @memcpy(dst, src);

                        cursor += src.len;

                        const output = if (borrow) dst else try self.owned.dupe(u8, dst);

                        try cache.putSlabAt(cache.entries.position(found.name), found.name, found.key, dst);

                        self.sources[@intCast(row)] = output;
                    }

                    result.source = null;
                    result.owned = null;
                }
            } else {
                for (positions, self.results, plan.steps) |row, *result, step| {
                    const source = result.owned.?;

                    if (step.reuse) {
                        self.sources[@intCast(row)] = if (borrow) step.source else try self.owned.dupe(u8, step.source);
                        std.heap.smp_allocator.free(source);
                    } else {
                        if (step.save_rows.len != 0) {
                            const saved = try self.owned.dupe(u8, step.save_source);

                            for (step.save_rows) |target| self.sources[@intCast(target)] = saved;
                        }

                        const found = cached.lookups[@intCast(row)];
                        const output = if (borrow) source else try self.owned.dupe(u8, source);

                        try cache.putSharedAt(cache.entries.position(found.name), found.name, found.key, source);

                        self.sources[@intCast(row)] = output;
                    }

                    result.source = null;
                    result.owned = null;
                }
            }

            cache.generated += @intCast(plan.generated);
        }
    };
    const Workflow = struct {
        const entry = zx.facade.Operation(@import("generated_execution_compiler_facade"), "RunFunctionSources", "run_function_sources");
        const Input = entry.ValueInput;
        const Output = entry.ValueOutput;
        const Packed = @typeInfo(@FieldType(Output, "packing")).optional.child;
        const Published = @typeInfo(@FieldType(Input, "publication")).optional.child;
        const Lookup = @typeInfo(@FieldType(Input, "lookup")).optional.child;
        const Disk = @typeInfo(@FieldType(Lookup, "disk")).optional.child;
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
                self.task.run(participant, &self.arenas[participant]);
            }
        };

        var shared = Shared{ .task = task, .arenas = arenas };

        zx.parallel.spread(Shared, &shared, Shared.run, arenas.len);

        const code = task.failure.load(.monotonic);

        if (code != 0) return @errorCast(@errorFromInt(@as(u16, @intCast(code))));
    }

    fn scanSourceCallsWith(
        source: []const u8,
        name_to_group: *const std.StringHashMapUnmanaged(usize),
        context: anytype,
        comptime onMatch: fn (@TypeOf(context), usize) std.mem.Allocator.Error!void,
    ) std.mem.Allocator.Error!void {
        const needle = "\")).call(";
        var cursor: usize = 0;

        while (std.mem.indexOfPos(u8, source, cursor, needle)) |quote_end| {
            const search_start = if (quote_end > 256) quote_end - 256 else 0;

            if (std.mem.lastIndexOfScalar(u8, source[search_start..quote_end], '"')) |rel_quote| {
                const name = source[search_start + rel_quote + 1 .. quote_end];
                const stem = if (std.mem.endsWith(u8, name, ".zig")) name[0 .. name.len - 4] else name;

                if (name_to_group.get(name) orelse name_to_group.get(stem)) |group| {
                    try onMatch(context, group);
                }
            }

            cursor = quote_end + needle.len;
        }
    }
    fn scanSourceCalls(source: []const u8, name_to_group: *const std.StringHashMapUnmanaged(usize), group_regular: []bool, pending_groups: *std.ArrayList(usize), allocator: std.mem.Allocator) std.mem.Allocator.Error!void {
        const SerialMatch = struct {
            group_regular: []bool,
            pending_groups: *std.ArrayList(usize),
            allocator: std.mem.Allocator,
            fn record(self: @This(), group: usize) std.mem.Allocator.Error!void {
                if (!self.group_regular[group]) {
                    self.group_regular[group] = true;

                    try self.pending_groups.append(self.allocator, group);
                }
            }
        };

        return scanSourceCallsWith(source, name_to_group, SerialMatch{
            .group_regular = group_regular,
            .pending_groups = pending_groups,
            .allocator = allocator,
        }, SerialMatch.record);
    }

    fn scanSources(
        sources: []const []const u8,
        name_to_group: *const std.StringHashMapUnmanaged(usize),
        group_has_call: []bool,
        pending_groups: *std.ArrayList(usize),
        worker_count: usize,
        allocator: std.mem.Allocator,
    ) std.mem.Allocator.Error!void {
        if (sources.len < 64 or worker_count <= 1 or group_has_call.len == 0) {
            for (sources) |src| try scanSourceCalls(src, name_to_group, group_has_call, pending_groups, allocator);

            return;
        }

        const found_groups = try allocator.alloc(std.atomic.Value(u8), group_has_call.len);

        for (found_groups) |*flag| flag.* = .init(0);

        const FlagMatch = struct {
            group_has_call: []const bool,
            found_groups: []std.atomic.Value(u8),
            fn record(self: @This(), group: usize) std.mem.Allocator.Error!void {
                if (!self.group_has_call[group] and self.found_groups[group].load(.monotonic) == 0) {
                    self.found_groups[group].store(1, .release);
                }
            }
        };
        const ScanTask = struct {
            sources: []const []const u8,
            name_to_group: *const std.StringHashMapUnmanaged(usize),
            group_has_call: []const bool,
            found_groups: []std.atomic.Value(u8),
            next: std.atomic.Value(usize) = .init(0),
            fn run(self: *@This(), _: usize) void {
                const chunk = 16;

                const match = FlagMatch{
                    .group_has_call = self.group_has_call,
                    .found_groups = self.found_groups,
                };

                while (true) {
                    const first = self.next.fetchAdd(chunk, .monotonic);

                    if (first >= self.sources.len) return;

                    const end = @min(first + chunk, self.sources.len);

                    for (self.sources[first..end]) |src| {
                        scanSourceCallsWith(src, self.name_to_group, match, FlagMatch.record) catch unreachable;
                    }
                }
            }
        };

        var task = ScanTask{
            .sources = sources,
            .name_to_group = name_to_group,
            .group_has_call = group_has_call,
            .found_groups = found_groups,
        };

        zx.parallel.spread(ScanTask, &task, ScanTask.run, worker_count);

        for (found_groups, 0..) |*flag, group| {
            if (flag.load(.acquire) != 0 and !group_has_call[group]) {
                group_has_call[group] = true;

                try pending_groups.append(allocator, group);
            }
        }
    }
    pub fn completeRegularCalls(owned: std.mem.Allocator, temporary: std.mem.Allocator, batch: *const Batch, units: []generating.FunctionUnit, root_sources: []const []const u8, initializers: []const File) generating.Error![][]const u8 {
        const none = std.math.maxInt(usize);
        const values = batch.analysis.value.value.values;
        var name_to_group: std.StringHashMapUnmanaged(usize) = .{};
        var group_heads: std.ArrayList(usize) = .empty;
        var group_force_regular_list: std.ArrayList(bool) = .empty;
        var group_has_call_list: std.ArrayList(bool) = .empty;
        const next_row = try temporary.alloc(usize, units.len);
        const unit_group = try temporary.alloc(usize, units.len);

        @memset(next_row, none);

        for (units, 0..) |unit, row| {
            const name = batch.names.functions[@backingInt(unit.id)];
            const has_call = unit.regular or !values[@backingInt(unit.id)];
            const gop = try name_to_group.getOrPut(temporary, name);

            if (!gop.found_existing) {
                const group = group_heads.items.len;
                gop.value_ptr.* = group;

                try group_heads.append(temporary, none);
                try group_force_regular_list.append(temporary, unit.regular);
                try group_has_call_list.append(temporary, has_call);
            } else {
                if (unit.regular) group_force_regular_list.items[gop.value_ptr.*] = true;
                if (has_call) group_has_call_list.items[gop.value_ptr.*] = true;
            }

            const group = gop.value_ptr.*;

            unit_group[row] = group;
            next_row[row] = group_heads.items[group];
            group_heads.items[group] = row;
        }

        const group_force_regular = group_force_regular_list.items;
        const group_has_call = group_has_call_list.items;

        for (units, unit_group) |*unit, group| {
            if (group_force_regular[group] and values[@backingInt(unit.id)]) unit.regular = true;
        }

        if (units.len == 0) return owned.alloc([]const u8, 0);

        var workers = try Workers.init(temporary, units.len, batch.cache != null and !batch.cache.?.pack_sources);

        defer workers.deinit(temporary);

        const sources = try createJobsWith(owned, .{ .batch = batch, .functions = units }, &workers);
        var pending_groups: std.ArrayList(usize) = .empty;

        for (root_sources) |src| try scanSourceCalls(src, &name_to_group, group_has_call, &pending_groups, temporary);
        for (initializers) |file| try scanSourceCalls(file.source, &name_to_group, group_has_call, &pending_groups, temporary);
        try scanSources(sources, &name_to_group, group_has_call, &pending_groups, workers.arenas.len, temporary);
        if (pending_groups.items.len == 0) return sources;

        const upgrading = try temporary.alloc(bool, units.len);

        @memset(upgrading, false);

        var ready_positions: std.ArrayList(usize) = .empty;

        while (pending_groups.items.len != 0) {
            ready_positions.clearRetainingCapacity();

            for (pending_groups.items) |group| {
                var row = group_heads.items[group];

                while (row != none) : (row = next_row[row]) {
                    if (values[@backingInt(units[row].id)]) units[row].regular = true;

                    upgrading[row] = true;

                    try ready_positions.append(temporary, row);
                }
            }

            pending_groups.clearRetainingCapacity();

            if (batch.cache) |cache| {
                for (ready_positions.items) |pos| {
                    const name = batch.names.functions[@backingInt(units[pos].id)];

                    if (cache.entries.getPtr(name)) |existing| {
                        for (sources, 0..) |*slot, idx| {
                            if (!upgrading[idx] and slot.*.ptr == existing.source.ptr) slot.* = try owned.dupe(u8, existing.source);
                        }
                    }
                }
            }

            const regenerated = try createJobsWith(owned, .{ .batch = batch, .functions = units, .positions = ready_positions.items, .force_regular = true }, &workers);

            for (ready_positions.items, regenerated) |pos, src| {
                sources[pos] = src;
                upgrading[pos] = false;
            }

            try scanSources(regenerated, &name_to_group, group_has_call, &pending_groups, workers.arenas.len, temporary);
        }

        return sources;
    }
    const Publication = struct {
        pub const Result = struct { source: ?[]const u8, owned: ?[]u8 = null };
    };
};

pub const state = struct {
    const frontend = @import("frontend");
    pub const Requirements = struct { io: bool = false, process: bool = false };
    pub const Options = struct { analysis: *const frontend.AnalysisResult, cache: ?*Cache = null };
    pub const Error = names.Error || error{ InvalidAnalysis, MissingInitializer, InvalidInitializer, DuplicateState };

    pub fn append(bundle: *Modules.Bundle, options: Options) state.Error!void {
        const valid_ir = options.analysis.value == .ir;
        const count = if (valid_ir) options.analysis.value.ir.stores.count() else 0;

        if (!valid_ir) return error.InvalidAnalysis;
        if (count == 0) return;

        const module_names = zx.memory.borrowTextColumn("name", bundle.modules);
        const availability: Availability = .{ .valid_ir = valid_ir, .store_count = count, .names = zx.columns.pointer(@FieldType(Availability, "names"), &module_names), .count = bundle.modules.len };
        var scratch = std.heap.ArenaAllocator.init(bundle.arena.child_allocator);

        defer scratch.deinit();

        const program = options.analysis.value.ir;
        const allocator = bundle.arena.allocator();
        const shared = try names.create(allocator, bundle.arena.child_allocator, program, options.analysis.nominal_types);
        var bindings: Bindings = .{ .allocator = allocator, .temporary = scratch.allocator(), .initializers = bundle.store_initializers, .cache = options.cache };
        const independent = true;

        if (try bindWith(&bindings, &program, shared, bundle.requirements, null, independent, &availability)) |file| {
            const old = bundle.modules;
            const files = try allocator.alloc(Modules.File, old.len + 1);

            @memcpy(files[0..old.len], old);

            files[old.len] = file;
            bundle.modules = files;
            bundle.state_module = file.name;
        }
    }

    const entry = zx.facade.Operation(@import("generated_execution_compiler_facade"), "PublishState", "publish_state");
    const Availability = @typeInfo(@FieldType(entry.ValueInput, "availability")).optional.child;
    pub const Bindings = struct { allocator: std.mem.Allocator, temporary: std.mem.Allocator, initializers: []const StoreInitializer, cache: ?*Cache, buckets: []const u64 = &.{} };

    pub fn bind(bindings: *Bindings, program: *const zx.ir.Program, shared: generating.Names, requirements: ?Requirements, application: ?[]const u8, independent: bool) state.Error!File {
        return (try bindWith(bindings, program, shared, requirements, application, independent, null)).?;
    }

    fn bindWith(bindings: *Bindings, program: *const zx.ir.Program, shared: generating.Names, requirements: ?Requirements, application: ?[]const u8, independent: bool, availability: ?*const Availability) state.Error!?File {
        const Input = entry.ValueInput;
        const Request = @typeInfo(@FieldType(Input, "bindings")).optional.child;
        const stores = zx.columns.borrow(@FieldType(Request, "stores"), &program.stores);
        const initializers = borrowInitializers(bindings.initializers);
        const capabilities = requirements orelse Requirements{};

        const plan = entry.executeCanonical(bindings.temporary, .{
            .availability = if (availability) |a| a.* else null,
            .bindings = .{
                .stores = stores,
                .type_names = shared.types,
                .initializers = initializers.bind(@FieldType(Request, "initializers")),
                .has_requirements = requirements != null,
                .buckets = bindings.buckets,
                .application = application,
            },
            .render_only = null,
            .writable = program.stores.writable,
            .independent = independent,
            .io = capabilities.io,
            .process = capabilities.process,
            .cached = bindings.cache != null,
        }) catch |err| return failure(err);

        switch (plan.status) {
            .Ready => {},
            .NoChange => return null,
            inline else => |status| return @field(state.Error, @tagName(status)),
        }

        bindings.buckets = plan.buckets;

        const file = plan.file.?;
        const allocator = bindings.allocator;
        const owned_name = try allocator.dupe(u8, file.name);

        const owned_imports = if (file.imports.len == 0) &.{} else blk: {
            const list = try allocator.alloc([]const u8, file.imports.len);

            for (file.imports, list) |imp, *slot| slot.* = try allocator.dupe(u8, imp);

            break :blk list;
        };

        const source = if (file.cache_key) |key|
            if (try bindings.cache.?.get(file.name, key[0..32].*)) |hit| try allocator.dupe(u8, hit) else blk: {
                var render_scratch = std.heap.ArenaAllocator.init(default_backing);

                defer render_scratch.deinit();

                const rendered = (entry.executeCanonical(render_scratch.allocator(), .{ .availability = null, .bindings = null, .render_only = file.render.?, .writable = &.{}, .independent = false, .io = false, .process = false, .cached = false }) catch |err| return failure(err)).file.?.source orelse return error.OutOfMemory;
                const owned_source = try allocator.dupe(u8, rendered);

                bindings.cache.?.generated += 1;

                try bindings.cache.?.put(file.name, key[0..32].*, owned_source);

                break :blk owned_source;
            }

        else
            try allocator.dupe(u8, file.source orelse return error.OutOfMemory);

        return .{ .name = owned_name, .source = source, .imports = owned_imports };
    }
    fn failure(err: anyerror) std.mem.Allocator.Error {
        return switch (err) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
            else => unreachable,
        };
    }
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
