const std = @import("std");
const zx = @import("zx");
const Parsed = @import("../frontend/parse.zig").Parsed;
const HostContext = @import("analyzer/host/root.zig").Context;
const ModuleResult = @import("../frontend/module_result.zig");
const Origins = @import("../modules/nominal_origins.zig");
const function_body = @import("../modules/function_body.zig");
pub const Resolved = @import("../modules/resolved.zig");

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    restored_payloads: ?zx.Arena = null,
    value: union(enum) { ir: zx.ir.Program, diagnostic: zx.Diagnostic },
    nominal_types: @import("../modules/nominal_origins.zig").Table = .{},
    store_initializers: []const @import("../modules/compiled.zig").StoreInitializer = &.{},
    modules: []const @import("../modules/module_record.zig") = &.{},
    entry_function: ?zx.ir.FunctionId = null,
    public_functions: []const @import("../modules/function_import.zig") = &.{},
    pub fn deinit(self: *Result) void {
        if (self.restored_payloads) |*payloads| payloads.deinit();

        self.arena.deinit();

        self.* = undefined;
    }
};

pub const ResolvedResult = struct {
    value: @FieldType(Result, "value"),
    nominal_types: Origins.Table = .{},
    store_initializers: []const @import("../modules/compiled.zig").StoreInitializer = &.{},
    entry_function: ?zx.ir.FunctionId = null,
    function_suffix: ?*const zx.ir.FunctionTable = null,
    /// Rows added after the borrowed project prefix. References keep their analysis IDs.
    type_suffix: ?zx.ir.TypeTable = null,
};

pub const StoreBinding = struct { handle: []const u8, path: []const u8, type_name: ?[]const u8 = null, type_id: ?zx.ir.TypeId = null, readable: bool = true, writable: bool = true };
pub const Context = struct { types: zx.ir.TypeTable = .{}, nominal_types: Origins.Table = .{}, native_modules: zx.ir.NativeModuleTable = .{}, stores: []const StoreBinding = &.{} };

pub fn analyzeBody(input: anytype, context: *HostContext, file_name: []const u8) zx.Error!zx.ir.Program {
    const host = @import("analyzer/host/root.zig");

    if (comptime ModuleResult.indexed_enabled) {
        if (comptime @TypeOf(input) == Parsed) return host.analyzeNative(context, input.source, input.ast, file_name);

        return host.analyze(context, input.source, input.output, file_name);
    }

    const parsed: Parsed = input;

    var analyzer = @import("analyzer.zig"){
        .allocator = context.allocator,
        .reporter = context.reporter,
        .types = .{
            .allocator = context.allocator,
            .reporter = context.reporter,
            .declarations = parsed.ast.declarations,
            .items = context.types.*,
            .native_modules = context.native_modules,
            .aliases = context.aliases,
            .shared = .{ .origins = context.origins, .origin = context.origin },
        },
        .functions = context.functions,
        .constants = context.constant_imports,
        .function_imports = context.function_imports,
        .store_bindings = context.store_bindings,
        .store_type_count = context.store_type_count,
    };

    defer context.types.* = analyzer.types.items;

    return analyzer.run(parsed.ast, file_name);
}

pub fn analyze(allocator: std.mem.Allocator, parsed: Parsed) std.mem.Allocator.Error!Result {
    return analyzeWithContext(allocator, parsed, .{});
}

pub fn analyzeWithContext(allocator: std.mem.Allocator, parsed: Parsed, context: Context) std.mem.Allocator.Error!Result {
    return analyzeInput(allocator, parsed, parsed.file_name, context);
}

pub fn analyzeModule(allocator: std.mem.Allocator, parsed: *const ModuleResult.Result, context: Context) std.mem.Allocator.Error!Result {
    return switch (parsed.*) {
        .native => |result| analyzeWithContext(allocator, result.value.parsed, context),
        .indexed => |*result| if (ModuleResult.indexed_enabled) analyzeInput(allocator, result, result.file_name, context) else unreachable,
    };
}

pub fn analyzeResolvedIn(allocator: std.mem.Allocator, parsed: *const ModuleResult.Result, context: Context, resolved: Resolved.Input) std.mem.Allocator.Error!ResolvedResult {
    return analyzeResolved(allocator, parsed, context, resolved, null);
}

/// The body borrows scratch until the caller finishes linking it with its signature declarations.
pub fn analyzeSharedBody(allocator: std.mem.Allocator, parsed: *const ModuleResult.Result, context: Context, resolved: Resolved.Input, scratch: *zx.Arena) std.mem.Allocator.Error!ResolvedResult {
    return analyzeResolved(allocator, parsed, context, resolved, if (@import("../ir/validate.zig").internal) null else scratch);
}

fn analyzeResolved(allocator: std.mem.Allocator, parsed: *const ModuleResult.Result, context: Context, resolved: Resolved.Input, scratch: ?*zx.Arena) std.mem.Allocator.Error!ResolvedResult {
    return switch (parsed.*) {
        .native => |result| analyzeInputIn(allocator, result.value.parsed, result.value.parsed.file_name, context, resolved, null),
        .indexed => |*result| if (ModuleResult.indexed_enabled) analyzeInputIn(allocator, result, result.file_name, context, resolved, scratch) else unreachable,
    };
}

fn analyzeInput(allocator: std.mem.Allocator, input: anytype, file_name: []const u8, context: Context) std.mem.Allocator.Error!Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const result = try analyzeInputIn(arena.allocator(), input, file_name, context, null, null);

    return .{ .arena = arena, .value = result.value, .nominal_types = result.nominal_types, .store_initializers = result.store_initializers, .entry_function = result.entry_function };
}

fn analyzeInputIn(allocator: std.mem.Allocator, input: anytype, file_name: []const u8, context: Context, resolved: ?Resolved.Input, scratch: ?*zx.Arena) std.mem.Allocator.Error!ResolvedResult {
    var reporter: zx.Reporter = .{};
    var copied_types: zx.ir.TypeStorage = .{};
    var origins = Origins{ .allocator = allocator };
    const functions = if (resolved) |bindings| bindings.functions else zx.ir.FunctionTable{};
    // A resolved context is the project's shared tables, built only from linked modules that passed validation
    // and kept alive past this analysis; internal builds still re-check them.
    const trusted = resolved != null and !@import("../ir/validate.zig").internal;

    if (!ModuleResult.indexed_enabled) {
        const header = input.header();

        if (resolved == null and header.importCount() > 0) return .{ .value = .{ .diagnostic = .{ .code = .module, .span = header.importAt(0).span, .message = "modules with imports require the project analysis entry point" } } };

        if (!trusted and context.types.count() != 0 and !@import("../ir/validate.zig").validateTypes(context.types)) return .{ .value = .{ .diagnostic = .{
            .code = .contract,
            .span = .{ .start = 0, .end = 0 },
            .message = "invalid shared type table",
        } } };

        if (!trusted and !@import("../modules/native.zig").Context.valid(context.types, context.native_modules)) return .{ .value = .{ .diagnostic = .{
            .code = .contract,
            .span = .{ .start = 0, .end = 0 },
            .message = "invalid shared native module table",
        } } };

        if (resolved) |bindings| {
            if (!Resolved.valid(header, bindings, context.types)) return .{ .value = .{ .diagnostic = .{ .code = .contract, .span = .{ .start = 0, .end = 0 }, .message = "resolved imports do not match the source declarations and function signatures" } } };
        }

        copied_types = if (resolved != null) try @import("semantic/merging/commit.zig").columns(allocator, context.types) else try @import("semantic/merging/commit.zig").storage(allocator, context.types);

        if (trusted) try origins.borrow(copied_types.view(), context.nominal_types) else origins.seed(copied_types.view(), context.nominal_types) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;

            return .{ .value = .{ .diagnostic = .{ .code = .contract, .span = .{ .start = 0, .end = 0 }, .message = "invalid shared nominal type table" } } };
        };
    }

    var analyzer = HostContext{
        .allocator = allocator,
        .mode = if (resolved != null) .resolved else .standalone,
        .body_scratch = scratch,
        .base_types = context.types,
        .base_origins = context.nominal_types,
        .native_modules = context.native_modules,
        .store_bindings = context.stores,
        .store_type_count = context.types.count(),
        .reporter = &reporter,
        .functions = functions,
        .function_imports = if (resolved) |bindings| bindings.imports else &.{},
        .constant_imports = if (resolved) |bindings| bindings.constant_imports else &.{},
        .types = &copied_types,
        .aliases = if (resolved) |bindings| bindings.aliases else &.{},
        .origins = &origins,
        .origin = .{ .source = file_name },
    };

    var program = analyzeBody(input, &analyzer, file_name) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return .{ .value = .{ .diagnostic = reporter.diagnostic.? } };
    };

    const declared = input.header().functionName() != null;

    if (comptime ModuleResult.indexed_enabled) {
        program.functions = functions;
        program.native_modules = context.native_modules;

        const initializers = if (resolved) |bindings| bindings.store_initializers else &.{};
        const entry = try EntryPublication.finish(allocator, &program, if (resolved) |*bindings| bindings else null, declared, initializers);

        if (entry.issue) |issue| return .{ .value = .{ .diagnostic = issue } };

        return .{
            .value = .{ .ir = program },
            .nominal_types = origins.items.view(),
            .store_initializers = initializers,
            .entry_function = entry.entry,
            .function_suffix = entry.suffix,
            .type_suffix = if (scratch != null) copied_types.view() else null,
        };
    }

    return finishSeed(allocator, &program, declared, context, if (resolved) |*bindings| bindings else null, origins.items.view(), &reporter);
}

fn finishSeed(allocator: std.mem.Allocator, program: *zx.ir.Program, declared: bool, context: Context, resolved: ?*const Resolved.Input, origins: Origins.Table, reporter: *zx.Reporter) std.mem.Allocator.Error!ResolvedResult {
    const functions = if (resolved) |bindings| bindings.functions else zx.ir.FunctionTable{};
    const recursive = try function_body.completeSeed(allocator, program, functions, declared);
    program.native_modules = if (resolved != null) context.native_modules else try @import("../modules/native.zig").Context.copy(allocator, context.native_modules);

    program.output_ownership = @import("../ownership/check.zig").analyze(allocator, program.*, reporter) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return .{ .value = .{ .diagnostic = reporter.diagnostic.? } };
    };

    if (recursive != null) {
        const ownership = try allocator.dupe(std.meta.Child(@TypeOf(program.functions.ownership)), program.functions.ownership);

        ownership[functions.count()] = switch (program.output_ownership) {
            .copy => .Copy,
            .borrowed => .Borrowed,
            .owned => .Owned,
        };

        program.functions.ownership = ownership;
    }

    if (resolved) |bindings| {
        if (@import("../ir/validate.zig").internal) if (try @import("../ir/validate.zig").validateExtending(allocator, program.*, bindings.verified_functions)) |issue| return .{ .value = .{ .diagnostic = issue } };
    }

    const initializers = if (resolved) |bindings| bindings.store_initializers else &.{};

    for (initializers) |initializer| {
        if (@backingInt(initializer.function) >= functions.count()) return .{ .value = .{ .diagnostic = .{ .code = .contract, .span = .{ .start = 0, .end = 0 }, .message = "resolved Store initializer references a missing function" } } };
    }

    var entry_function: ?zx.ir.FunctionId = null;
    var function_suffix: ?*const zx.ir.FunctionTable = null;

    if (recursive) |id| {
        if (resolved != null) {
            const tail = try allocator.create(zx.ir.FunctionTable);

            tail.* = program.functions.suffix(functions.count());
            program.functions = functions;
            function_suffix = tail;
        } else if (std.meta.eql(function_body.value(program.*), program.functions.at(@backingInt(id)))) {
            // Seed ownership analysis can change the program after the recursive body was installed.
            try function_body.entry(allocator, program, id);

            entry_function = id;
        }
    }

    return .{ .value = .{ .ir = program.* }, .nominal_types = origins, .store_initializers = initializers, .entry_function = entry_function, .function_suffix = function_suffix };
}

const EntryPublication = struct {
    const ir = zx.ir;
    const native_context = @import("../modules/native.zig").Context;
    const checks = @import("../ir/validate.zig");
    const Initializer = @import("../modules/compiled.zig").StoreInitializer;
    const rule = @import("generated_analysis_finish_entry");
    const StoreState = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

    const Publication = struct {
        allocator: std.mem.Allocator,
        program: *ir.Program,
        verified: ?*const ir.FunctionTable,
        store_0: *StoreState,
        issue: ?zx.Diagnostic = null,
        suffix: ?*const ir.FunctionTable = null,
        pub fn commit(self: *Publication, pending: anytype) zx.Error!void {
            const next = pending.store_0 orelse return;

            if (next.split) |split| try self.register(split);

            if (next.own_natives == true) {
                self.program.native_modules = try native_context.copy(self.allocator, self.program.native_modules);
            }

            if (next.check_prefix == true) try self.validatePrefix();

            if (next.issue) |message| {
                self.issue = .{ .code = .contract, .span = .{ .start = 0, .end = 0 }, .message = message };
            }

            if (next.forwarded) |body| {
                try @import("../modules/function_body.zig").applyForward(self.allocator, self.program, body);
            }

            self.store_0.* = next;
        }
        fn register(self: *Publication, split: bool) std.mem.Allocator.Error!void {
            const row = try function_body.single(self.allocator, self.program.*);

            if (split) {
                const tail = try self.allocator.create(ir.FunctionTable);

                tail.* = row;
                self.suffix = tail;
            } else {
                self.program.functions = row;
            }
        }
        fn validatePrefix(self: *Publication) zx.Error!void {
            var checked = self.program.*;
            var temporary = std.heap.ArenaAllocator.init(self.allocator);

            defer temporary.deinit();

            if (self.suffix) |suffix| checked.functions = try @import("../modules/link/function_table.zig").join(temporary.allocator(), checked.functions, suffix.*);

            self.issue = try checks.validateExtending(temporary.allocator(), checked, self.verified.?.*);

            if (self.issue != null) return error.InvalidSource;
        }
    };

    const Output = struct {
        entry: ?ir.FunctionId,
        issue: ?zx.Diagnostic,
        suffix: ?*const ir.FunctionTable,
    };
    pub fn finish(allocator: std.mem.Allocator, program: *ir.Program, resolved: ?*const Resolved.Input, declared: bool, initializers: []const Initializer) std.mem.Allocator.Error!Output {
        const column = zx.memory.borrowReadColumn(ir.FunctionId, "function", initializers);
        const EntryInput = std.meta.Child(rule.Input);
        const symbols = zx.columns.borrow(std.meta.Child(@FieldType(EntryInput, "symbols")), @as(*const ir.SymbolTable, &program.symbols));

        const input: EntryInput = .{
            .symbols = &symbols,
            .input_type = @backingInt(program.input_type),
            .output_type = @backingInt(program.output_type),
            .calls = program.expressions.call_functions,
            .base_count = program.functions.count(),
            .declared = declared,
            .type_only = program.type_only,
            .resolved = resolved != null,
            .native_count = program.native_modules.count(),
            .check_prefix = checks.internal and resolved != null,
            .initializers = @ptrCast(&column),
            .initializer_count = initializers.len,
        };

        var store_value: std.meta.Child(StoreState) = .{
            .split = null,
            .own_natives = null,
            .check_prefix = null,
            .issue = null,
            .forwarded = null,
        };

        var store_ptr: StoreState = &store_value;

        var publication: Publication = .{
            .allocator = allocator,
            .program = program,
            .verified = if (resolved) |bindings| &bindings.verified_functions else null,
            .store_0 = &store_ptr,
        };

        const entry = rule.executeIn(allocator, &input, &publication) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            error.InvalidSource => null,
            else => unreachable,
        };

        return .{
            .entry = if (entry) |id| @fromBackingInt(id) else null,
            .issue = publication.issue,
            .suffix = publication.suffix,
        };
    }
};
