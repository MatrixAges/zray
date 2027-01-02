const std = @import("std");
const zx = @import("zx");
const Parsed = @import("../frontend/parse.zig").Parsed;
const host = @import("analyzer/host/root.zig");
const HostContext = host.Context;
const ModuleResult = @import("../frontend/module_result.zig");
const Origins = @import("../modules/nominal_origins.zig");
const ConstructionIndex = @import("types/hash_index.zig");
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
    generator_constants: []const zx.ir.Constant = &.{},
    named_exports: []const @import("../modules/function_import.zig") = &.{},
};

pub const StoreBinding = struct { handle: []const u8, path: []const u8, type_name: ?[]const u8 = null, type_id: ?zx.ir.TypeId = null, readable: bool = true, writable: bool = true };
pub const Context = struct { types: zx.ir.TypeTable = .{}, nominal_types: Origins.Table = .{}, native_modules: zx.ir.NativeModuleTable = .{}, stores: []const StoreBinding = &.{}, base_index: ?*const ConstructionIndex = null };
pub const BodyAnalysis = host.Analysis;

pub fn analyzeBody(input: anytype, context: *HostContext, file_name: []const u8) zx.Error!zx.ir.Program {
    return (try host.analyze(context, input.source, input.output, file_name, null)).program;
}

pub fn analyzeBodyResult(input: anytype, context: *HostContext, file_name: []const u8) zx.Error!BodyAnalysis {
    const result = try host.analyze(context, input.source, input.output, file_name, null);

    // Private functions are never restored from the project cache.
    for (context.function_imports) |binding| {
        if (!binding.is_internal) continue;

        for (result.program.functions.expressions) |expressions| {
            if (binding.internalUse(expressions)) |span| {
                return context.reporter.fail(.capability, span, @import("../modules/function_import.zig").visibility_error);
            }
        }
    }

    return result;
}

pub fn analyze(allocator: std.mem.Allocator, parsed: Parsed) zx.HostError!Result {
    return analyzeWithContext(allocator, parsed, .{});
}

pub fn analyzeWithContext(allocator: std.mem.Allocator, parsed: Parsed, context: Context) zx.HostError!Result {
    return analyzeInput(allocator, parsed, parsed.file_name, context);
}

pub fn analyzeModule(allocator: std.mem.Allocator, parsed: *const ModuleResult.Result, context: Context) zx.HostError!Result {
    return switch (parsed.*) {
        .native => |result| analyzeWithContext(allocator, result.value.parsed, context),
        .indexed => |*result| analyzeInput(allocator, result, result.file_name, context),
    };
}

pub fn analyzeResolvedIn(allocator: std.mem.Allocator, parsed: *const ModuleResult.Result, context: Context, resolved: Resolved.Input) zx.HostError!ResolvedResult {
    return analyzeResolved(allocator, parsed, context, resolved, null, true);
}

/// The body borrows scratch until the caller finishes linking it with its signature declarations.
pub fn analyzeSharedBody(allocator: std.mem.Allocator, parsed: *const ModuleResult.Result, context: Context, resolved: Resolved.Input, scratch: *zx.Arena, retain_scratch: bool) zx.HostError!ResolvedResult {
    return analyzeResolved(allocator, parsed, context, resolved, if (@import("../ir/validate.zig").internal) null else scratch, retain_scratch);
}

fn analyzeResolved(allocator: std.mem.Allocator, parsed: *const ModuleResult.Result, context: Context, resolved: Resolved.Input, scratch: ?*zx.Arena, retain_scratch: bool) zx.HostError!ResolvedResult {
    return switch (parsed.*) {
        .native => |result| analyzeInputIn(allocator, result.value.parsed, result.value.parsed.file_name, context, resolved, null, true),
        .indexed => |*result| analyzeInputIn(allocator, result, result.file_name, context, resolved, scratch, retain_scratch),
    };
}

fn analyzeInput(allocator: std.mem.Allocator, input: anytype, file_name: []const u8, context: Context) zx.HostError!Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const result = try analyzeInputIn(arena.allocator(), input, file_name, context, null, null, true);

    return .{ .arena = arena, .value = result.value, .nominal_types = result.nominal_types, .store_initializers = result.store_initializers, .entry_function = result.entry_function, .public_functions = result.named_exports };
}

fn analyzeInputIn(allocator: std.mem.Allocator, input: anytype, file_name: []const u8, context: Context, resolved: ?Resolved.Input, scratch: ?*zx.Arena, retain_scratch: bool) zx.HostError!ResolvedResult {
    var reporter: zx.Reporter = .{};
    var copied_types: zx.ir.TypeStorage = .{};
    var origins = Origins{ .allocator = allocator };
    const functions = if (resolved) |bindings| bindings.functions else zx.ir.FunctionTable{};
    const origin_path = (try @import("../modules/project.zig").standardOrigin(allocator, file_name, false)) orelse file_name;

    var analyzer = HostContext{
        .allocator = allocator,
        .mode = if (resolved != null) .resolved else .standalone,
        .body_scratch = scratch,
        .retain_body_scratch = retain_scratch,
        .base_types = context.types,
        .readonly_base_index = context.base_index,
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
        .origin = .{ .source = origin_path },
        .generator_modules = if (resolved) |bindings| bindings.generator_modules else &.{},
        .generator_imports = if (resolved) |bindings| bindings.generator_imports else &.{},
    };

    const initializers = if (resolved) |bindings| bindings.store_initializers else &.{};

    const outcome: zx.Error!host.Analysis = host.analyze(&analyzer, input.source, input.output, file_name, .{
        .initializers = initializers,
        .verified = if (resolved) |bindings| bindings.verified_functions else null,
    });

    const analyzed = outcome catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return .{ .value = .{ .diagnostic = reporter.diagnostic.? } };
    };

    return .{
        .value = .{ .ir = analyzed.program },
        .nominal_types = origins.items.view(),
        .store_initializers = initializers,
        .entry_function = analyzed.entry,
        .function_suffix = analyzed.suffix,
        .type_suffix = if (scratch != null) copied_types.view() else null,
        .generator_constants = analyzed.generator_constants,
        .named_exports = analyzed.named_exports,
    };
}
