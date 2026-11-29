pub const file_ledger = @import("zig/output.zig");
const std = @import("std");
const zx = @import("zx");
const modules = @import("zig/modules.zig");
const library = @import("zig/library.zig");
pub const LibraryBundle = library.Bundle;
pub const LibraryOptions = library.Options;
pub const ModuleBundle = modules.Bundle;
pub const ModuleFile = modules.File;
pub const GenerationCache = @import("zig/cache.zig");
pub const host = @import("genz").host;
pub const constant_namespace = @import("genz").zx.constant_namespace;
pub const abi_view = @import("genz").zx.modules.abi_view;
pub const gateway = library.Gateway;
pub const partition = file_ledger.Partition;

/// The vectorized substring search generated-code scans share.
pub const search = struct {
    pub fn find(haystack: []const u8, start: usize, needle: []const u8) ?usize {
        return std.mem.indexOfPos(u8, haystack, start, needle);
    }
};

pub fn emitLibrary(allocator: std.mem.Allocator, result: *const @import("../library/root.zig").Result) (library.Error || error{ InvalidIr, UnverifiedContracts })!LibraryBundle {
    return emitLibraryCached(allocator, result, null);
}

pub fn emitLibraryCached(allocator: std.mem.Allocator, result: *const @import("../library/root.zig").Result, cache: ?*GenerationCache) (library.Error || error{ InvalidIr, UnverifiedContracts })!LibraryBundle {
    try trusted(allocator, result.program);

    return library.createCached(allocator, result, cache);
}

pub fn emitLibraryFilesCached(allocator: std.mem.Allocator, output: std.mem.Allocator, result: *const @import("../library/root.zig").Result, cache: ?*GenerationCache) (library.Error || error{ InvalidIr, UnverifiedContracts })!LibraryBundle {
    try trusted(allocator, result.program);

    return library.createFilesCached(allocator, output, result, cache);
}

/// Analysis and memo allocators must be threadsafe, and no other call may use the memo until this returns.
pub fn emitLibraryFilesCachedConcurrent(allocator: std.mem.Allocator, output: std.mem.Allocator, result: *const @import("../library/root.zig").Result, cache: ?*GenerationCache) (library.Error || error{ InvalidIr, UnverifiedContracts })!LibraryBundle {
    return emitLibraryFilesCachedConcurrentWith(allocator, output, result, cache, .{});
}

pub fn emitLibraryFilesCachedConcurrentWith(allocator: std.mem.Allocator, output: std.mem.Allocator, result: *const @import("../library/root.zig").Result, cache: ?*GenerationCache, options: LibraryOptions) (library.Error || error{ InvalidIr, UnverifiedContracts })!LibraryBundle {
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

pub fn emitBundle(allocator: std.mem.Allocator, program: zx.ir.Program) (std.mem.Allocator.Error || error{ InvalidIr, UnverifiedContracts })!Bundle {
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
    if (program.contracts.count() != 0) return error.UnverifiedContracts;

    for (0..program.functions.count()) |function_row| {
        const function = program.functions.at(function_row);

        if (function.contracts.count() != 0) return error.UnverifiedContracts;
    }
}

pub const store_initializers = struct {
    const frontend = @import("frontend");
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
        cache: ?*GenerationCache = null,
    };

    pub const Error = modules.Error || error{ InvalidInitializer, DuplicateInitializer, MissingInitializer };

    pub fn append(bundle: *modules.Bundle, options: Options) Error!void {
        if (comptime !generated) return @import("zig/store_initializers_seed.zig").append(bundle, options);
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
        options: Options,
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
            const published = try @import("zig/library.zig").InitializerPublication.emit(self.owned, self.name_workspace.child_allocator, current.identity, current.schema_version, current.program, .{ .types = self.plan.expected, .functions = &.{} }, self.options.cache);
            self.files[self.existing.len + row] = published.file;
            self.entries[row] = published.entry;
        }
    };

    fn run(allocator: std.mem.Allocator, input: *const Input) Error!std.meta.Child(workflow.Output) {
        const output = workflow.executeIn(allocator, input) catch |err| return failure(err);

        return output.*;
    }
    fn check(status: anytype) Error!void {
        return switch (status) {
            .DuplicateInitializer => error.DuplicateInitializer,
            .MissingInitializer => error.MissingInitializer,
            .InvalidInitializer => error.InvalidInitializer,
            .Ready => {},
        };
    }

    fn failure(err: anyerror) Error {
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
        const memory = zx.memory;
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

pub const state = struct {
    const frontend = @import("frontend");
    const names = @import("genz").zx.names;
    const Cache = GenerationCache;
    const InitializerView = modules.InitializerView;
    const generating = @import("genz").zx.state;
    pub const Options = struct { analysis: *const frontend.AnalysisResult, cache: ?*Cache = null };
    pub const Error = names.Error || error{ InvalidAnalysis, MissingInitializer, InvalidInitializer, DuplicateState };

    pub fn append(bundle: *modules.Bundle, options: Options) Error!void {
        if (comptime !@import("parser_options").generated_parser) return @import("zig/state_seed.zig").append(bundle, .{ .analysis = options.analysis, .cache = options.cache });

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
    fn available(allocator: std.mem.Allocator, bundle: *const modules.Bundle, analysis: *const frontend.AnalysisResult) Error!bool {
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
        bundle: *modules.Bundle,
        temporary: std.mem.Allocator,
        imports: []const []const u8,
        writable: []const bool,
        independent: bool,
        requirements: generating.Requirements,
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
            if (comptime generating.generated) {
                const columns = generating.ObjectColumns.fromBindings(render_names, self.writable, self.independent);

                return generating.renderColumns(allocator, columns, self.requirements, true);
            }

            const objects = try createObjects(self.temporary, render_names, self.writable, self.independent);

            return generating.renderWithCapabilities(allocator, objects, self.requirements);
        }
        fn appendFile(self: *Self, file: modules.File) std.mem.Allocator.Error!void {
            const bundle = self.bundle;
            const old = bundle.modules;
            const files = try bundle.arena.allocator().alloc(modules.File, old.len + 1);

            @memcpy(files[0..old.len], old);

            files[old.len] = file;
            bundle.modules = files;
            bundle.state_module = file.name;
        }
    };
    pub fn createObjects(allocator: std.mem.Allocator, module_names: []const []const u8, writable: []const bool, independent: bool) std.mem.Allocator.Error![]const generating.Object {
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

        const objects = try allocator.alloc(generating.Object, result.len);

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
