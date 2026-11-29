const std = @import("std");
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
    pub fn jsonStringify(self: @This(), writer: anytype) !void {
        try writer.write(.{ .name = self.name, .source = self.source, .imports = self.imports });
    }
};

pub const StoreInitializer = struct { identity: []const u8, schema_version: u32, module_name: []const u8, type_name: []const u8 };

pub const InitializerView = struct {
    const memory = @import("zx").memory;
    const Self = @This();

    keys: memory.TextColumn,
    modules: memory.TextColumn,
    types: memory.TextColumn,
    count: usize,
    pub fn init(rows: []const StoreInitializer) Self {
        return .{
            .keys = memory.borrowTextColumn("identity", rows),
            .modules = memory.borrowTextColumn("module_name", rows),
            .types = memory.borrowTextColumn("type_name", rows),
            .count = rows.len,
        };
    }

    pub fn input(self: *const Self, comptime Target: type) Target {
        return .{
            .keys = @ptrCast(&self.keys),
            .modules = @ptrCast(&self.modules),
            .types = @ptrCast(&self.types),
            .count = self.count,
        };
    }
};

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

pub fn create(allocator: std.mem.Allocator, analysis: *const Analysis) Error!Bundle {
    return createCached(allocator, analysis, null);
}

pub fn createCached(allocator: std.mem.Allocator, analysis: *const Analysis, cache: ?*Cache) Error!Bundle {
    if (analysis.value != .ir) return error.InvalidAnalysis;

    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const owned = arena.allocator();
    const program = try @import("genz").zx.prepareWithWorkspace(owned, allocator, analysis.value.ir);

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
    const modules = try functionFilesPlanned(owned, &batch, graph, &.{entry.source}, native_modules.import_names);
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

pub fn emit(allocator: std.mem.Allocator, program: @import("zx").ir.Program, identities: generating.Names, unit: fingerprint.Unit, cache: ?*Cache) Error![]const u8 {
    return emitBacked(allocator, allocator, program, identities, unit, cache);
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

/// The files of the `needed` functions; `roots` are the other generated sources that call into them.
pub fn functionFilesAnalyzed(owned: std.mem.Allocator, batch: *const Batch, needed: []const bool, roots: []const []const u8, native_names: []const []const u8) Error![]const File {
    return functionFilesPlanned(owned, batch, .{ .needed = needed, .count = std.mem.countScalar(bool, needed, true) }, roots, native_names);
}

fn functionFilesPlanned(owned: std.mem.Allocator, batch: *const Batch, graph: references.Reachability, roots: []const []const u8, native_names: []const []const u8) Error![]const File {
    const units = try publishFunctionUnits(batch.backing, graph, &.{});

    defer batch.backing.free(units);

    const sources = try Sources.createJobs(owned, .{ .batch = batch, .functions = units });

    return functionFilesFrom(owned, batch, units, sources, roots, native_names, &.{});
}

/// The files of function `units` from their generated `sources`, once the `roots` that call them are known.
pub fn functionFilesFrom(owned: std.mem.Allocator, batch: *const Batch, units: []generating.FunctionUnit, sources: [][]const u8, roots: []const []const u8, native_names: []const []const u8, initializers: []const File) Error![]const File {
    if (comptime !@import("parser_options").generated_parser) return @import("function_files_seed.zig").create(owned, batch, units, sources, roots, initializers);
    try Sources.completeRegularCalls(owned, batch, roots, initializers, units, sources);

    return registerFunctionFiles(owned, batch, units, sources, native_names, initializers);
}

fn registerFunctionFiles(owned: std.mem.Allocator, batch: *const Batch, units: []const generating.FunctionUnit, sources: []const []const u8, native_names: []const []const u8, initializers: []const File) Error![]const File {
    if (units.len == 0) return initializers;

    const zx = @import("zx");
    const registration = @import("generated_function_files_register");
    const functions = &batch.program.functions;
    const function_names = batch.names.functions;
    var scratch = std.heap.ArenaAllocator.init(batch.backing);

    defer scratch.deinit();

    const Input = std.meta.Child(registration.Input);
    const Functions = std.meta.Child(@FieldType(Input, "functions"));
    const ids = zx.memory.borrowReadColumn(zx.ir.FunctionId, "id", units);
    const initializer_names = zx.memory.borrowTextColumn("name", initializers);
    const initializer_sources = zx.memory.borrowTextColumn("source", initializers);
    const initializer_imports = zx.memory.borrowReadColumn([]const []const u8, "imports", initializers);

    const input: Input = .{
        .registry = &.{ .keys = function_names, .ids = @ptrCast(&ids), .sources = sources },
        .functions = &.{
            .expressions = zx.columns.slice(@FieldType(Functions, "expressions"), functions.expressions),
            .contracts = zx.columns.slice(@FieldType(Functions, "contracts"), functions.contracts),
        },
        .names = function_names,
        .initializers = &.{ .names = @ptrCast(&initializer_names), .sources = @ptrCast(&initializer_sources), .imports = @ptrCast(&initializer_imports), .count = initializers.len },
        .native_ids = functions.native_modules,
        .native_names = native_names,
    };

    const result = registration.executeIn(scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    if (!result.valid) return error.ConflictingFunction;

    const output = try owned.alloc(File, result.files.len);

    for (result.files, 0..) |item, i| {
        output[i] = .{
            .name = item.name,
            .source = item.source,
            .imports = if (item.imports.len == 0) &.{} else try owned.dupe([]const u8, item.imports),
        };
    }

    return output;
}

pub fn typeNames(owned: std.mem.Allocator, program: @import("zx").ir.Program, identities: generating.Names) std.mem.Allocator.Error![]const []const u8 {
    const state_plan = try @import("genz").zx.state_value.Analysis.create(owned, program);

    defer owned.free(state_plan.selected);
    defer owned.free(state_plan.borrowed);
    defer owned.free(state_plan.keys);
    defer owned.free(state_plan.queries);

    return typeNamesAnalyzed(owned, owned, program, identities, state_plan);
}

pub fn typeNamesAnalyzed(owned: std.mem.Allocator, workspace: std.mem.Allocator, program: @import("zx").ir.Program, identities: generating.Names, state_plan: @import("genz").zx.state_value.Analysis) std.mem.Allocator.Error![]const []const u8 {
    return generating.typeNames(owned, workspace, program, identities.types, state_plan);
}

pub fn nativeModules(owned: std.mem.Allocator, program: @import("zx").ir.Program) std.mem.Allocator.Error!@import("zx").ir.NativeModuleTable {
    const zx = @import("zx");
    const modules = program.native_modules;
    const count = modules.count();

    if (count == 0) return .{};
    if (comptime !@import("parser_options").generated_parser) return nativeModulesSeed(owned, modules);

    const write = @import("generated_native_catalog_write");
    const Names = std.meta.Child(write.Input);
    const source: Names = .{ .identities = modules.identities, .import_names = modules.import_names, .specifiers = modules.specifiers };
    var arena = std.heap.ArenaAllocator.init(owned);

    defer arena.deinit();

    var buffer: [4096]u8 = undefined;
    var buffered = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    const result = zx.columns.invoke(write.executeValue, buffered.allocator(), &source) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    const data = try owned.dupe(u8, result.data);

    errdefer owned.free(data);

    const identities = try owned.alloc(?[]const u8, count);

    errdefer owned.free(identities);

    const view_count = std.math.mul(usize, count, 2) catch return error.OutOfMemory;
    const views = try owned.alloc([]const u8, view_count);

    errdefer owned.free(views);

    const specifiers = views[0..count];
    const import_names = views[count..];
    var offset: usize = 0;

    for (0..count) |index| {
        const specifier_end: usize = @intCast(result.specifier_ends[index]);
        const import_end: usize = @intCast(result.import_ends[index]);
        const identity_end: ?usize = if (result.identity_ends[index]) |end| @intCast(end) else null;

        specifiers[index] = data[offset..specifier_end];
        import_names[index] = data[specifier_end..import_end];
        identities[index] = if (identity_end) |end| data[import_end..end] else null;
        offset = identity_end orelse import_end;
    }

    const empty_names = try owned.alloc([]const []const u8, count);

    errdefer owned.free(empty_names);

    const empty_ids = try owned.alloc([]const u32, count);

    @memset(empty_names, &.{});
    @memset(empty_ids, &.{});

    return .{
        .identities = identities,
        .import_names = import_names,
        .specifiers = specifiers,
        .type_ids = empty_ids,
        .type_names = empty_names,
        .type_namespaces = empty_names,
    };
}

fn nativeModulesSeed(owned: std.mem.Allocator, modules: @import("zx").ir.NativeModuleTable) std.mem.Allocator.Error!@import("zx").ir.NativeModuleTable {
    const ir = @import("zx").ir;
    var storage: ir.NativeModuleStorage = .{};

    errdefer storage.deinit(owned);

    for (0..modules.count()) |index| {
        const module = modules.at(index);

        try storage.append(owned, .{
            .specifier = try owned.dupe(u8, module.specifier),
            .identity = if (module.identity) |identity| try owned.dupe(u8, identity) else null,
            .import_name = try owned.dupe(u8, module.import_name),
        });
    }

    return storage.finish(owned);
}

pub fn publishFunctionUnits(allocator: std.mem.Allocator, graph: @import("genz").zx.references.Reachability, regular: []const u8) std.mem.Allocator.Error![]generating.FunctionUnit {
    const zx = @import("zx");
    const Function = generating.FunctionUnit;
    const needed = graph.needed;

    if (comptime !@import("parser_options").generated_parser) {
        const units = try allocator.alloc(Function, graph.count);
        var row: usize = 0;

        for (needed, 0..) |wanted, index| {
            if (!wanted) continue;

            units[row] = .{ .id = @fromBackingInt(@intCast(index)), .regular = regular.len != 0 and regular[index] != 0 };
            row += 1;
        }

        return units;
    }

    var buffer: [2048]u8 align(@alignOf(u64)) = undefined;
    var backing = std.heap.BufferFirstAllocator.init(&buffer, allocator);
    var scratch = std.heap.ArenaAllocator.init(backing.allocator());

    defer scratch.deinit();

    const plan = @import("generated_function_unit_plan");
    const Input = std.meta.Child(plan.Input);
    const input: Input = .{ .count = graph.count, .needed = needed, .regular = regular };

    const planned = zx.columns.invoke(plan.executeValue, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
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
    public_members: []const generating.PublicMember = &.{},
    pub fn create(backing: std.mem.Allocator, program: ir.Program, identities: generating.Names, cache: ?*Cache) std.mem.Allocator.Error!Batch {
        return createExported(backing, program, identities, cache, &.{});
    }
    /// A batch whose `exported` functions the host also calls directly.
    pub fn createExported(backing: std.mem.Allocator, program: ir.Program, identities: generating.Names, cache: ?*Cache, exported: []const ir.FunctionId) std.mem.Allocator.Error!Batch {
        return createRemembered(backing, program, identities, cache, exported, null);
    }
    /// A batch whose uniqueness analysis also reuses and extends the body analyses `memo` remembers.
    pub fn createRemembered(backing: std.mem.Allocator, program: ir.Program, identities: generating.Names, cache: ?*Cache, exported: []const ir.FunctionId, memo: ?*generating.Analysis.Uniqueness.Memo) std.mem.Allocator.Error!Batch {
        return .{ .backing = backing, .program = program, .names = identities, .analysis = try generating.Analysis.createRemembered(backing, program, exported, memo), .cache = cache };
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
        if (self.cache == null) return self.generate(owned, self.backing, unit, null);

        var scratch = std.heap.ArenaAllocator.init(self.backing);

        defer scratch.deinit();

        const found = try self.lookup(scratch.allocator(), unit);

        if (found.source) |source| return owned.dupe(u8, source);

        const source = try self.generate(owned, self.backing, unit, null);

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
        const name = switch (unit) {
            .function => |id| self.names.functions[@backingInt(id)],
            // Kept beside the value-only file, so a run that needs both finds each one cached.
            .regular => |id| try std.fmt.allocPrint(scratch, "{s}:call", .{self.names.functions[@backingInt(id)]}),
            .entry, .types => try std.fmt.allocPrint(scratch, "{s}:{s}", .{ @tagName(unit), self.program.file_name }),
        };

        var key = try fingerprint.createAnalyzed(scratch, self.program, self.names, unit, self.analysis.value);

        if (unit == .entry and self.public_members.len != 0) {
            if (comptime @import("parser_options").generated_parser) {
                var pending: [2048]u8 = undefined;
                var arena = std.heap.ArenaAllocator.init(scratch);

                defer arena.deinit();

                var local = std.heap.BufferFirstAllocator.init(&pending, arena.allocator());

                return .{
                    .name = name,
                    .key = try fingerprint.Source.members(local.allocator(), &key, self.public_members, self.names.functions),
                    .source = null,
                };
            }

            const Hash = @import("zx").Sha256;
            var hash = Hash.init(.{});

            hash.update(&key);

            for (self.public_members) |member| {
                const target = self.names.functions[@backingInt(member.function)];

                hash.update(std.mem.asBytes(&member.name.len));
                hash.update(member.name);
                hash.update(std.mem.asBytes(&target.len));
                hash.update(target);
            }

            hash.final(&key);
        }

        return .{ .name = name, .key = key, .source = null };
    }
    /// Pure generation of one unit; threads may share a batch when each passes its own `owned` and a thread-safe `backing`.
    pub fn generate(self: *const Batch, owned: std.mem.Allocator, backing: std.mem.Allocator, unit: generating.Unit, scratch: ?*generating.TypeScratch) generating.Error![]const u8 {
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
    const generated = @import("parser_options").generated_parser;
    const zx = @import("zx");
    /// One unit to generate and the batch whose program and facts it comes from.
    const Job = struct { batch: *const Batch, unit: generating.Unit };

    /// Public entries, the shared types file, then reachable functions. Regeneration borrows
    /// positions in the same function table, so workers can resolve a job without copying it.
    pub const Jobs = struct {
        batch: *const Batch,
        entries: []const Batch = &.{},
        types: bool = false,
        functions: []const generating.FunctionUnit,
        positions: ?[]const u64 = null,
        fn count(self: Jobs) usize {
            const functions = if (self.positions) |positions| positions.len else self.functions.len;

            return self.entries.len + @intFromBool(self.types) + functions;
        }
        fn seedAt(self: Jobs, position: usize) Job {
            if (position < self.entries.len) return .{ .batch = &self.entries[position], .unit = .entry };

            const offset = position - self.entries.len;

            if (self.types and offset == 0) return .{ .batch = self.batch, .unit = .types };

            const row = offset - @intFromBool(self.types);
            const index = if (self.positions) |positions| positions[row] else row;

            return .{ .batch = self.batch, .unit = self.functions[index].unit() };
        }
    };
    fn locate(jobs: *const Jobs, route: anytype) Job {
        const index: usize = @intCast(route.index);

        return switch (route.kind) {
            .Entry => .{ .batch = &jobs.entries[index], .unit = .entry },
            .Types => .{ .batch = jobs.batch, .unit = .types },
            .Function => .{ .batch = jobs.batch, .unit = .{ .function = @fromBackingInt(@intCast(index)) } },
            .Regular => .{ .batch = jobs.batch, .unit = .{ .regular = @fromBackingInt(@intCast(index)) } },
        };
    }
    fn runWorker(task: anytype, context: anytype, count: usize, pending: ?[]const u64) void {
        if (comptime !generated) {
            while (task.failure.load(.monotonic) == 0) {
                const row = task.next.fetchAdd(1, .monotonic);

                if (row >= count) return;

                const position = if (pending) |positions| positions[row] else row;

                context.step(row, task.jobs.seedAt(position)) catch |err| {
                    _ = task.failure.cmpxchgStrong(0, @intFromError(err), .monotonic, .monotonic);

                    return;
                };
            }

            return;
        }

        const worker = @import("generated_function_source_worker");
        const Input = std.meta.Child(worker.Input);
        const View = std.meta.Child(@FieldType(Input, "jobs"));
        const jobs = task.jobs;
        const ids = zx.memory.borrowReadColumn(zx.ir.FunctionId, "id", jobs.functions);
        const regular = zx.memory.borrowReadColumn(bool, "regular", jobs.functions);

        const functions: std.meta.Child(@FieldType(View, "functions")) = .{
            .ids = @ptrCast(&ids),
            .regular = @ptrCast(&regular),
            .count = jobs.functions.len,
        };

        const view: View = .{
            .entries = jobs.entries.len,
            .types = jobs.types,
            .functions = &functions,
            .selected = jobs.positions,
        };

        var route_buffer: [128]u8 = undefined;
        var route_scratch = std.heap.FixedBufferAllocator.init(&route_buffer);

        while (task.failure.load(.monotonic) == 0) {
            const row = task.next.fetchAdd(1, .monotonic);

            if (row >= count) return;

            const input: Input = .{
                .jobs = &view,
                .position = if (pending) |positions| positions[row] else row,
            };

            route_scratch.reset();

            const route = worker.executeIn(route_scratch.allocator(), &input) catch unreachable;

            context.step(row, locate(jobs, route)) catch |err| {
                _ = task.failure.cmpxchgStrong(0, @intFromError(err), .monotonic, .monotonic);

                return;
            };
        }
    }

    /// Identifies every unit and fetches its cached source.
    const Search = struct {
        jobs: *const Jobs,
        lookups: []Batch.Lookup,
        fetched: []Cache.Fetched,
        next: std.atomic.Value(usize) = .init(0),
        failure: std.atomic.Value(u32) = .init(0),
        fn run(self: *Search, arena: *std.heap.ArenaAllocator) void {
            var context = SearchWorker{ .task = self, .allocator = arena.allocator() };

            runWorker(self, &context, self.lookups.len, null);
        }
    };
    const SearchWorker = struct {
        task: *Search,
        allocator: std.mem.Allocator,
        fn step(self: *SearchWorker, row: usize, job: Job) generating.Error!void {
            const cache = job.batch.cache orelse return;
            const found = try job.batch.identify(self.allocator, job.unit);

            self.task.lookups[row] = found;
            self.task.fetched[row] = try cache.fetch(found.name, found.key, .shared);
        }
    };

    /// Generates every unit no cached source covers.
    const Work = struct {
        jobs: *const Jobs,
        pending: ?[]const u64,
        results: []Publication.Result,
        next: std.atomic.Value(usize) = .init(0),
        failure: std.atomic.Value(u32) = .init(0),
        fn run(self: *Work, arena: *std.heap.ArenaAllocator) void {
            var context = RenderWorker{
                .task = self,
                .output = arena.allocator(),
                .scratch = .init(std.heap.page_allocator),
                .types = .init(std.heap.page_allocator),
            };

            defer context.scratch.deinit();
            defer context.types.deinit();
            runWorker(self, &context, self.results.len, self.pending);
        }
    };
    const RenderWorker = struct {
        task: *Work,
        output: std.mem.Allocator,
        scratch: std.heap.ArenaAllocator,
        types: generating.TypeScratch,
        fn step(self: *RenderWorker, row: usize, job: Job) generating.Error!void {
            const scratch = self.scratch.allocator();
            const backing = if (generated and job.unit == .types) job.batch.backing else scratch;
            const cache_owned = generated and job.batch.cache != null;
            const source = try job.batch.generate(if (cache_owned) scratch else self.output, backing, job.unit, &self.types);

            self.task.results[row] = if (cache_owned) blk: {
                const copy = try std.heap.smp_allocator.dupe(u8, source);

                break :blk .{ .source = copy, .owned = copy };
            } else .{ .source = source };

            _ = self.scratch.reset(.{ .retain_with_limit = 32 << 20 });
        }
    };
    /// Sources of `jobs` in order: cached units are copied into one buffer, the rest are generated; the search, the copies
    /// and the generation run on all cores.
    pub fn createJobs(owned: std.mem.Allocator, jobs: Jobs) generating.Error![][]const u8 {
        var scratch = std.heap.ArenaAllocator.init(jobs.batch.backing);

        defer scratch.deinit();

        const temporary = scratch.allocator();
        const count = jobs.count();
        const sources = try owned.alloc([]const u8, count);
        const arenas = try temporary.alloc(std.heap.ArenaAllocator, zx.parallel.width());

        for (arenas) |*arena| arena.* = .init(std.heap.smp_allocator);

        defer for (arenas) |*arena| arena.deinit();

        if (comptime generated) {
            var frame: Frame = .{
                .owned = owned,
                .temporary = temporary,
                .jobs = &jobs,
                .arenas = arenas,
                .sources = sources,
            };

            errdefer frame.release();

            const input: std.meta.Child(Workflow.entry.Input) = .{ .count = count, .cached = jobs.batch.cache != null };

            var operation: Workflow.Store = &.{
                .step = .Fetch,
                .record = null,
                .reuse = &.{ .stored = &.{}, .ordered = false, .hits = 0, .pending = 0 },
            };

            var workflow: Workflow = .{ .frame = &frame, .store_0 = &operation };
            var buffer: [1024]u8 = undefined;
            var buffered = std.heap.BufferFirstAllocator.init(&buffer, temporary);

            Workflow.entry.executeIn(buffered.allocator(), &input, &workflow) catch |err| return generationError(err);

            return sources;
        }

        const cache = jobs.batch.cache orelse {
            try produceSeed(owned, temporary, &jobs, null, null, arenas, sources);

            return sources;
        };

        var search = Search{ .jobs = &jobs, .lookups = try temporary.alloc(Batch.Lookup, count), .fetched = try temporary.alloc(Cache.Fetched, count) };

        @memset(search.fetched, .{});
        errdefer for (search.fetched) |fetched| cache.releaseFetched(fetched);

        try spread(Search, &search, arenas[0..@min(arenas.len, count)]);

        const seed = @import("function_sources_seed.zig");
        const plan = try seed.create(temporary, search.fetched);

        try seed.restore(owned, search.fetched, plan, sources, arenas);
        for (search.lookups, search.fetched) |found, *fetched| _ = try cache.record(found.name, found.key, fetched);
        try produceSeed(owned, temporary, &jobs, plan.pending, search.lookups, arenas, sources);

        return sources;
    }
    fn produceSeed(owned: std.mem.Allocator, temporary: std.mem.Allocator, jobs: *const Jobs, pending: ?[]const u64, lookups: ?[]const Batch.Lookup, arenas: []std.heap.ArenaAllocator, sources: [][]const u8) generating.Error!void {
        const count = if (pending) |positions| positions.len else sources.len;
        const results = try temporary.alloc(Publication.Result, count);
        var work = Work{ .jobs = jobs, .pending = pending, .results = results };

        try spread(Work, &work, arenas[0..@min(arenas.len, count)]);

        for (results, 0..) |result, index| {
            const position = if (pending) |positions| positions[index] else index;

            sources[position] = try owned.dupe(u8, result.source.?);
        }

        if (pending) |positions| {
            for (positions) |position| try jobs.batch.remember(lookups.?[position], sources[position]);
        }
    }

    const source_plan = @import("generated_function_sources_plan");
    const SourcePlanInput = std.meta.Child(source_plan.Input);
    pub const SourcePlan = source_plan.Output;
    const Disk = std.meta.Child(@typeInfo(@FieldType(SourcePlanInput, "disk")).optional.child);

    fn planSources(allocator: std.mem.Allocator, fetched: []const Cache.Fetched, cached: *const Cache) std.mem.Allocator.Error!SourcePlan {
        const sources = zx.memory.borrowReadColumn(?[]u8, "source", fetched);
        const kinds = zx.memory.borrowReadColumn(Cache.Fetched.Kind, "kind", fetched);

        const disk: Disk = .{
            .kinds = @ptrCast(&kinds),
            .stored = @backingInt(Cache.Fetched.Kind.stored),
            .invalid = @backingInt(Cache.Fetched.Kind.invalid),
            .failed = @backingInt(Cache.Fetched.Kind.failed),
            .writer_active = cached.writer != null,
        };

        return runSourcePlan(allocator, .{
            .count = fetched.len,
            .limit = std.math.maxInt(usize),
            .sources = @ptrCast(&sources),
            .collect_lookup = true,
            .disk = if (cached.storage != null) &disk else null,
        });
    }
    pub fn runSourcePlan(allocator: std.mem.Allocator, input: SourcePlanInput) std.mem.Allocator.Error!SourcePlan {
        return source_plan.executeIn(allocator, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => unreachable,
        };
    }

    const CacheWork = struct {
        cache: *Cache,
        lookups: []const Batch.Lookup,
        fetched: []Cache.Fetched,
        plan: SourcePlan = undefined,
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
        arenas: []std.heap.ArenaAllocator,
        sources: [][]const u8,
        cached: ?CacheWork = null,
        results: []Publication.Result = &.{},
        fn release(self: *const Frame) void {
            if (self.cached) |*cached| {
                for (cached.fetched) |fetched| cached.cache.releaseFetched(fetched);

                for (self.results) |result| {
                    if (result.source) |source| std.heap.smp_allocator.free(source);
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

            self.cached.?.plan = try planSources(self.temporary, search.fetched, cache);
        }
        fn record(self: *const Frame, plan: anytype) std.mem.Allocator.Error!void {
            const cached = &self.cached.?;

            if (plan.order == .All) return cached.record(0, self.sources.len);

            var reverse = std.mem.reverseIterator(plan.stored);

            while (reverse.next()) |row| {
                const index: usize = @intCast(row);

                cached.record(index, index + 1) catch |err| {
                    cached.record(0, index) catch {};

                    return err;
                };
            }
        }
        fn account(self: *const Frame) void {
            const cached = &self.cached.?;
            const plan = cached.plan;
            const cache = cached.cache;
            cache.reused += @intCast(plan.held);
            cache.discarded += @intCast(plan.discarded);
            cache.io_errors += @intCast(plan.failures);

            if (plan.last_failure) |index| cache.last_io_error = cached.fetched[@intCast(index)].failure.?;
        }
        fn restore(self: *const Frame) std.mem.Allocator.Error!void {
            const cached = &self.cached.?;

            return Publication.restore(self.owned, cached.fetched, cached.plan, self.sources);
        }
        fn generate(self: *Frame) generating.Error!void {
            const pending = if (self.cached) |*cached| cached.plan.pending else null;
            const count = if (pending) |positions| positions.len else self.sources.len;
            const results = try self.temporary.alloc(Publication.Result, count);

            if (pending != null) @memset(results, .{ .source = null });

            self.results = results;

            var work: Work = .{ .jobs = self.jobs, .pending = pending, .results = results };

            return spread(Work, &work, self.arenas[0..@min(self.arenas.len, count)]);
        }
        fn publish(self: *const Frame) std.mem.Allocator.Error!void {
            const pending = if (self.cached) |*cached| cached.plan.pending else null;

            return Publication.publishGenerated(self.owned, self.temporary, self.results, pending, self.sources);
        }
        fn commit(self: *const Frame) std.mem.Allocator.Error!void {
            const cached = &self.cached.?;

            for (cached.plan.pending, self.results) |row, *result| {
                const found = cached.lookups[@intCast(row)];

                cached.cache.generated += 1;

                try cached.cache.putShared(found.name, found.key, result.owned.?);

                result.source = null;
                result.owned = null;
            }
        }
    };
    const Workflow = struct {
        const entry = @import("generated_run_function_sources");
        const Store = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));
        const Operation = std.meta.Child(Store);
        const Reuse = std.meta.Child(@FieldType(Operation, "reuse"));
        frame: *Frame,
        store_0: *Store,
        reuse: Reuse = undefined,
        fetched: Operation = undefined,
        pub fn commit(self: *Workflow, pending: entry.zx_pending) generating.Error!void {
            const operation = pending.store_0 orelse return;
            const frame = self.frame;

            self.store_0.* = operation;

            switch (operation.step) {
                .Fetch => {
                    try frame.fetch();

                    const plan = frame.cached.?.plan;

                    self.reuse = .{
                        .stored = plan.stored,
                        .ordered = plan.ordered,
                        .hits = plan.reused.len,
                        .pending = plan.pending.len,
                    };

                    self.fetched = .{ .step = .Fetch, .record = null, .reuse = &self.reuse };
                    self.store_0.* = &self.fetched;
                },
                .Restore => try frame.restore(),
                .Record => try frame.record(operation.record.?),
                .Account => frame.account(),
                .Generate => try frame.generate(),
                .Publish => try frame.publish(),
                .Commit => try frame.commit(),
            }
        }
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
    pub fn spread(comptime Task: type, task: *Task, arenas: []std.heap.ArenaAllocator) generating.Error!void {
        if (arenas.len == 0) return;

        const Shared = struct {
            task: *Task,
            arenas: []std.heap.ArenaAllocator,
            fn run(self: *@This(), participant: usize) void {
                self.task.run(&self.arenas[participant]);
            }
        };

        var shared = Shared{ .task = task, .arenas = arenas };

        zx.parallel.spread(Shared, &shared, Shared.run, arenas.len);

        const code = task.failure.load(.monotonic);

        if (code != 0) return @errorCast(@errorFromInt(@as(u16, @intCast(code))));
    }

    const indexing = @import("generated_regular_calls_index");
    const scanning = @import("generated_regular_calls_scan");
    const BuildInput = std.meta.Child(indexing.Input);
    const ScanInput = std.meta.Child(scanning.Input);
    const ScanSources = std.meta.Child(@FieldType(ScanInput, "sources"));
    const ScanRanges = std.meta.Child(@FieldType(ScanInput, "ranges"));
    const ScanTable = std.meta.Child(@FieldType(ScanInput, "table"));

    pub fn completeRegularCalls(owned: std.mem.Allocator, batch: *const Batch, roots: []const []const u8, initializers: []const File, units: []generating.FunctionUnit, sources: [][]const u8) generating.Error!void {
        if (comptime !generated) return @import("regular_calls_seed.zig").complete(owned, batch, roots, initializers, units, sources);
        if (units.len == 0) return;

        var scratch = std.heap.ArenaAllocator.init(batch.backing);

        defer scratch.deinit();

        const temporary = scratch.allocator();
        const values = batch.analysis.value.value.values;
        const ids = zx.memory.borrowReadColumn(zx.ir.FunctionId, "id", units);
        const regular = zx.memory.borrowReadColumn(bool, "regular", units);
        const initial_sources = zx.memory.borrowTextColumn("source", initializers);

        const input: BuildInput = .{
            .keys = batch.names.functions,
            .units = &.{ .ids = @ptrCast(&ids), .regular = @ptrCast(&regular), .count = units.len },
            .values = values,
            .sources = &.{
                .roots = roots,
                .initializers = @ptrCast(&initial_sources),
                .initializer_count = initializers.len,
                .functions = sources,
            },
        };

        var operation: RegularCalls.Store = &.{ .scan = null, .ready = &.{}, .wanted = &.{}, .generated = &.{} };

        var host: RegularCalls = .{
            .owned = owned,
            .temporary = temporary,
            .batch = batch,
            .units = units,
            .sources = sources,
            .store_0 = &operation,
        };

        indexing.executeIn(temporary, &input, &host) catch |err| return generationError(err);
    }

    const RegularCalls = struct {
        const Store = std.meta.Child(@FieldType(indexing.zx_pending, "store_0"));
        const Operation = std.meta.Child(Store);
        owned: std.mem.Allocator,
        temporary: std.mem.Allocator,
        batch: *const Batch,
        units: []generating.FunctionUnit,
        sources: [][]const u8,
        store_0: *Store,
        wanted: []u8 = &.{},
        pub fn commit(self: *RegularCalls, pending: indexing.zx_pending) generating.Error!void {
            const request = pending.store_0 orelse return;
            const reply = try self.temporary.create(Operation);
            reply.* = request.*;

            if (request.scan) |work| {
                if (self.wanted.len == 0) {
                    self.wanted = try self.temporary.alloc(u8, self.batch.analysis.value.value.values.len);

                    @memset(self.wanted, 0);
                }

                var scan: DemandScan = .{
                    .sources = zx.columns.pointer(*const ScanSources, work.sources),
                    .ranges = zx.columns.view(ScanRanges, work.ranges),
                    .table = zx.columns.pointer(*const ScanTable, work.table),
                    .wanted = self.wanted,
                };

                try scan.run();

                reply.wanted = self.wanted;
            } else {
                for (request.ready) |position| self.units[@intCast(position)].regular = true;

                const regenerated = try createJobs(self.owned, .{
                    .batch = self.batch,
                    .functions = self.units,
                    .positions = request.ready,
                });

                for (request.ready, regenerated) |position, source| self.sources[@intCast(position)] = source;

                reply.generated = regenerated;
            }

            self.store_0.* = reply;
        }
    };

    const DemandScan = struct {
        sources: *const ScanSources,
        ranges: ScanRanges,
        table: *const ScanTable,
        wanted: []u8,
        next: std.atomic.Value(usize) = .init(0),
        error_code: std.atomic.Value(u16) = .init(0),
        fn run(self: *DemandScan) std.mem.Allocator.Error!void {
            const count: usize = @intCast(self.ranges.end);

            if (count == 0) return;

            zx.parallel.spread(DemandScan, self, DemandScan.work, @min(zx.parallel.width(), count));

            const code = self.error_code.load(.monotonic);

            if (code != 0) return @errorCast(@errorFromInt(code));
        }
        fn work(self: *DemandScan, _: usize) void {
            var arena = std.heap.ArenaAllocator.init(std.heap.smp_allocator);

            defer arena.deinit();

            var buffer: [1024]u8 = undefined;
            const count: usize = @intCast(self.ranges.end);

            while (self.error_code.load(.monotonic) == 0) {
                const position = self.next.fetchAdd(1, .monotonic);

                if (position >= count) return;

                defer _ = arena.reset(.retain_capacity);
                var buffered = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
                const input: ScanInput = .{ .sources = self.sources, .ranges = &self.ranges, .position = position, .table = self.table };

                const hits = scanning.executeIn(buffered.allocator(), &input) catch |err| {
                    const problem = demandFailure(err);

                    _ = self.error_code.cmpxchgStrong(0, @intFromError(problem), .monotonic, .monotonic);

                    return;
                };

                for (hits) |hit| @atomicStore(u8, &self.wanted[@intCast(hit)], 1, .monotonic);
            }
        }
    };

    fn demandFailure(err: anyerror) std.mem.Allocator.Error {
        return switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => @panic("invalid regular call demand"),
        };
    }
    const Publication = struct {
        const copying = @import("generated_function_sources_copy_worker");
        const Copy = std.meta.Child(copying.Input);
        const chunk_size = 16;
        pub const Result = struct { source: ?[]const u8, owned: ?[]u8 = null };

        pub fn restore(owned: std.mem.Allocator, fetched: []const Cache.Fetched, plan: SourcePlan, target: [][]const u8) std.mem.Allocator.Error!void {
            const items = zx.memory.borrowReadColumn(?[]u8, "source", fetched);

            try publish(owned, .{
                .items = @ptrCast(&items),
                .contiguous = false,
                .positions = plan.reused,
                .offsets = plan.offsets,
            }, @intCast(plan.size), target);
        }

        fn publishGenerated(owned: std.mem.Allocator, scratch: std.mem.Allocator, results: []const Result, positions: ?[]const u64, target: [][]const u8) std.mem.Allocator.Error!void {
            if (results.len == 0) return;

            const items = zx.memory.borrowReadColumn(?[]const u8, "source", results);

            const laid_out = try runSourcePlan(scratch, .{
                .count = results.len,
                .sources = @ptrCast(&items),
                .limit = std.math.maxInt(usize),
                .collect_lookup = false,
                .disk = null,
            });

            std.debug.assert(laid_out.pending_count == 0);

            try publish(owned, .{
                .items = @ptrCast(&items),
                .contiguous = true,
                .positions = positions,
                .offsets = laid_out.offsets,
            }, @intCast(laid_out.size), target);
        }
        const Copies = struct {
            items: @FieldType(Copy, "items"),
            contiguous: bool,
            positions: ?[]const u64,
            offsets: []const u64,
        };
        fn publish(owned: std.mem.Allocator, sources: Copies, size: usize, target_arg: [][]const u8) std.mem.Allocator.Error!void {
            if (sources.offsets.len == 0) return;

            const data = try owned.alloc(u8, size);

            errdefer owned.free(data);

            var workers: Workers = .{
                .input = .{
                    .items = sources.items,
                    .contiguous = sources.contiguous,
                    .positions = sources.positions,
                    .offsets = sources.offsets,
                    .first = 0,
                    .end = 0,
                },
                .data = data,
                .target = target_arg,
                .count = sources.offsets.len,
            };

            const chunks = std.math.divCeil(usize, sources.offsets.len, chunk_size) catch unreachable;

            zx.parallel.spread(Workers, &workers, Workers.run, @min(zx.parallel.width(), chunks));

            const code = workers.error_code.load(.monotonic);

            if (code != 0) return @errorCast(@errorFromInt(@as(u16, @intCast(code))));
        }
        const Workers = struct {
            input: Copy,
            data: []u8,
            target: [][]const u8,
            count: usize,
            next: std.atomic.Value(usize) = .init(0),
            error_code: std.atomic.Value(u32) = .init(0),
            fn run(self: *Workers, _: usize) void {
                var scratch_bytes: [8192]u8 = undefined;
                var fba = std.heap.FixedBufferAllocator.init(&scratch_bytes);

                while (self.error_code.load(.monotonic) == 0) {
                    const first = self.next.fetchAdd(chunk_size, .monotonic);

                    if (first >= self.count) return;

                    fba.reset();

                    var input = self.input;

                    input.first = first;
                    input.end = first + @min(chunk_size, self.count - first);

                    const result = copying.executeIn(fba.allocator(), &input) catch |err| {
                        _ = self.error_code.cmpxchgStrong(0, @intFromError(failure(err)), .monotonic, .monotonic);

                        return;
                    };

                    if (!result.valid) unreachable;

                    for (result.entries) |entry| {
                        const slice = self.data[@intCast(entry.offset)..][0..entry.source.len];

                        @memcpy(slice, entry.source);
                        self.target[@intCast(entry.position)] = slice;
                    }
                }
            }
        };

        fn failure(err: anyerror) std.mem.Allocator.Error {
            return switch (err) {
                error.OutOfMemory, error.Overflow => error.OutOfMemory,
                else => @panic("invalid function source publication"),
            };
        }
    };
};

pub const state = struct {
    const frontend = @import("frontend");
    const zx = @import("zx");
    const state_codegen = @import("genz").zx.state;
    pub const Options = struct { analysis: *const frontend.AnalysisResult, cache: ?*Cache = null };
    pub const Error = names.Error || error{ InvalidAnalysis, MissingInitializer, InvalidInitializer, DuplicateState };

    pub fn append(bundle: *Modules.Bundle, options: Options) state.Error!void {
        if (comptime !@import("parser_options").generated_parser) return @import("state_seed.zig").append(bundle, .{ .analysis = options.analysis, .cache = options.cache });

        var scratch = std.heap.ArenaAllocator.init(bundle.arena.child_allocator);

        defer scratch.deinit();

        const temporary = scratch.allocator();

        if (!try available(temporary, bundle, options.analysis)) return;

        const program = options.analysis.value.ir;
        const allocator = bundle.arena.allocator();
        const shared = try names.create(allocator, bundle.arena.child_allocator, program, options.analysis.nominal_types);
        const independent = try frontend.storesOwnValues(bundle.arena.child_allocator, program);
        const entry = @import("generated_state_bindings");
        const Input = std.meta.Child(entry.Input);
        const Stores = std.meta.Child(@FieldType(Input, "stores"));
        const Initializers = std.meta.Child(@FieldType(Input, "initializers"));
        const stores = zx.columns.borrow(Stores, &program.stores);
        const initializers = InitializerView.init(bundle.store_initializers);

        const input: Input = .{
            .stores = &stores,
            .type_names = shared.types,
            .initializers = &initializers.input(Initializers),
            .has_requirements = bundle.requirements != null,
        };

        const plan = entry.executeIn(allocator, &input) catch |err| return failure(err);

        switch (plan.status) {
            .Ready => {},
            .MissingInitializer => return error.MissingInitializer,
            .InvalidInitializer => return error.InvalidInitializer,
            .InvalidAnalysis => return error.InvalidAnalysis,
            else => unreachable,
        }

        var publication = Publication{
            .bundle = bundle,
            .temporary = temporary,
            .imports = plan.imports,
            .writable = program.stores.writable,
            .independent = independent,
            .requirements = bundle.requirements.?,
            .cache = options.cache,
        };

        try publication.run();
    }
    fn available(allocator: std.mem.Allocator, bundle: *const Modules.Bundle, analysis: *const frontend.AnalysisResult) state.Error!bool {
        const entry = @import("generated_state_available");
        const valid_ir = analysis.value == .ir;
        const count = if (valid_ir) analysis.value.ir.stores.count() else 0;
        const Parameter = @typeInfo(@TypeOf(entry.executeValue)).@"fn".param_types[1].?;
        const Input = if (@typeInfo(Parameter) == .pointer) std.meta.Child(Parameter) else Parameter;

        const input: Input = .{
            .valid_ir = valid_ir,
            .store_count = count,
            .modules = zx.columns.slice(@FieldType(Input, "modules"), bundle.modules),
        };

        const status = entry.executeValue(allocator, if (comptime @typeInfo(Parameter) == .pointer) &input else input) catch |err| return failure(err);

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
        const Self = @This();
        bundle: *Modules.Bundle,
        temporary: std.mem.Allocator,
        imports: []const []const u8,
        writable: []const bool,
        independent: bool,
        requirements: state_codegen.Requirements,
        cache: ?*Cache,
        pub fn run(self: *Self) std.mem.Allocator.Error!void {
            const input: std.meta.Child(entry.Input) = .{
                .name = @import("generated_state_constants").@"zx.constants".state_name,
                .key = &.{
                    .imports = self.imports,
                    .writable = self.writable,
                    .independent = self.independent,
                    .io = self.requirements.io,
                    .process = self.requirements.process,
                },
                .cached = self.cache != null,
            };

            var lookup: Store = &.{ .name = "", .key = &.{}, .source = null };
            var lookup_host: Host = .{ .cache = self.cache, .store_0 = &lookup };
            const publication = entry.executeIn(self.temporary, &input, &lookup_host) catch |err| return failure(err);
            const allocator = self.bundle.arena.allocator();

            const source = switch (publication.action) {
                .Reuse => try allocator.dupe(u8, publication.source.?),
                .Render => try self.render(allocator, publication.render_imports.?),
            };

            if (publication.cache_key) |key| {
                const cache = self.cache.?;
                cache.generated += 1;

                try cache.put(publication.name, key[0..32].*, source);
            }

            try self.appendFile(.{ .name = publication.name, .source = source, .imports = publication.imports });
        }

        const entry = @import("generated_publish_state");
        const Store = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));
        const Lookup = std.meta.Child(Store);

        const Host = struct {
            cache: ?*Cache,
            store_0: *Store,
            reply: Lookup = undefined,
            pub fn commit(self: *Host, pending: entry.zx_pending) std.mem.Allocator.Error!void {
                const request = pending.store_0 orelse return;
                self.reply = request.*;
                self.reply.source = try self.cache.?.get(request.name, request.key[0..32].*);
                self.store_0.* = &self.reply;
            }
        };
        fn render(self: *const Self, allocator: std.mem.Allocator, render_names: []const []const u8) std.mem.Allocator.Error![]const u8 {
            if (comptime state_codegen.generated) {
                const columns = state_codegen.ObjectColumns.fromBindings(render_names, self.writable, self.independent);

                return state_codegen.renderColumns(allocator, columns, self.requirements, true);
            }

            const objects = try createObjects(self.temporary, render_names, self.writable, self.independent);

            return state_codegen.renderWithCapabilities(allocator, objects, self.requirements);
        }
        fn appendFile(self: *Self, file: Modules.File) std.mem.Allocator.Error!void {
            const bundle = self.bundle;
            const old = bundle.modules;
            const files = try bundle.arena.allocator().alloc(Modules.File, old.len + 1);

            @memcpy(files[0..old.len], old);

            files[old.len] = file;
            bundle.modules = files;
            bundle.state_module = file.name;
        }
    };
    pub fn createObjects(allocator: std.mem.Allocator, module_names: []const []const u8, writable: []const bool, independent: bool) std.mem.Allocator.Error![]const state_codegen.Object {
        const rule = @import("generated_state_objects");
        var buffer: [1024]u8 align(@alignOf(u64)) = undefined;
        var backing = std.heap.BufferFirstAllocator.init(&buffer, allocator);
        var scratch = std.heap.ArenaAllocator.init(backing.allocator());

        defer scratch.deinit();

        const input: std.meta.Child(rule.Input) = .{
            .modules = module_names,
            .writable = writable,
            .independent = independent,
        };

        const result = zx.columns.invoke(rule.executeValue, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        const objects = try allocator.alloc(state_codegen.Object, result.len);

        for (result, objects) |item, *slot| {
            slot.* = .{
                .module_name = item.module_name,
                .writable = item.writable,
                .independent = item.independent,
            };
        }

        return objects;
    }
};

pub const Backend = struct {
    pub const file_ledger = @import("output.zig");
    const zx = @import("zx");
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

    pub fn emitLibraryFilesCached(allocator: std.mem.Allocator, output: std.mem.Allocator, result: *const @import("../../library/root.zig").Result, cache: ?*GenerationCache) (library.Error || error{ InvalidIr, UnverifiedContracts })!LibraryBundle {
        try trusted(allocator, result.program);

        return library.createFilesCached(allocator, output, result, cache);
    }
    /// Analysis and memo allocators must be threadsafe, and no other call may use the memo until this returns.
    pub fn emitLibraryFilesCachedConcurrent(allocator: std.mem.Allocator, output: std.mem.Allocator, result: *const @import("../../library/root.zig").Result, cache: ?*GenerationCache) (library.Error || error{ InvalidIr, UnverifiedContracts })!LibraryBundle {
        return emitLibraryFilesCachedConcurrentWith(allocator, output, result, cache, .{});
    }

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
