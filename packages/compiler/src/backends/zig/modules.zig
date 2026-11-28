const std = @import("std");
const Analysis = @import("frontend").AnalysisResult;
const generating = @import("genz").zx.modules;
const names = @import("genz").zx.names;
const references = @import("genz").zx.references;
const fingerprint = @import("fingerprint.zig");
const Cache = @import("cache.zig");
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

    const sources = try @import("function_sources.zig").createJobs(owned, .{ .batch = batch, .functions = units });

    return functionFilesFrom(owned, batch, units, sources, roots, native_names, &.{});
}

/// The files of function `units` from their generated `sources`, once the `roots` that call them are known.
pub fn functionFilesFrom(owned: std.mem.Allocator, batch: *const Batch, units: []generating.FunctionUnit, sources: [][]const u8, roots: []const []const u8, native_names: []const []const u8, initializers: []const File) Error![]const File {
    if (comptime !@import("parser_options").generated_parser) return @import("function_files_seed.zig").create(owned, batch, units, sources, roots, initializers);
    try @import("function_sources.zig").completeRegularCalls(owned, batch, roots, initializers, units, sources);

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

    const result = zx.columns.invoke(registration.executeValue, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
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
