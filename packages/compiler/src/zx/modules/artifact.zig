const std = @import("std");
const Analysis = @import("../analysis/analyze.zig");
pub const type_link = TypeLink;
pub const program_link = @import("link/program.zig");
pub const source_initializer = source_link.Initializers;
pub const function_table = @import("link/function_table.zig");
pub const source_link = @import("link/source.zig");
pub const native_link = @import("link/native.zig");
pub const linker = @import("link.zig");

pub fn extract(allocator: std.mem.Allocator, analysis: *const Analysis.Result, module_index: usize) Error!Result {
    if (analysis.value != .ir) return error.InvalidAnalysis;
    if (module_index >= analysis.modules.len) return error.InvalidModule;
    if (try @import("../ir/validate.zig").validate(allocator, analysis.value.ir) != null) return error.InvalidIr;

    var scratch = @import("zx").Arena.init(allocator);

    defer scratch.deinit();

    return extractValidated(allocator, scratch.allocator(), analysis, analysis.modules[module_index]);
}

const Record = @import("module_record.zig");

/// The caller has validated this exact project IR, including its function and type tables.
pub fn extractValidated(allocator: std.mem.Allocator, scratch: std.mem.Allocator, analysis: *const Analysis.Result, record: Record) Error!Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    if (comptime @import("parser_options").generated_parser) {
        const value = try @import("artifact/prepared/run.zig").extract(arena.allocator(), scratch, analysis, record);

        return .{ .arena = arena, .value = value };
    }

    const constants = @import("../analysis/constants/input.zig").nativeValid;
    const types = analysis.value.ir.types;

    if (!constants(types, record.constant_exports)) return error.InvalidModule;
    if (!constants(types, record.constant_imports)) return error.InvalidModule;

    var builder = try @import("artifact/build.zig").init(arena.allocator(), scratch, analysis);
    const value = try builder.extract(record);

    return .{ .arena = arena, .value = value };
}

const zx = @import("zx");
const ir = zx.ir;
pub const Error = std.mem.Allocator.Error || error{ InvalidAnalysis, InvalidModule, InvalidIr, MissingNominalOrigin };

pub const Module = struct {
    path: []const u8,
    source_digest: [32]u8,
    dependencies: []const @import("module_record.zig").Import,
    types: ir.TypeTable,
    nominal_types: @import("nominal_origins.zig").Table,
    exports: []const ir.Export,
    constant_exports: []const ir.Constant = &.{},
    constant_imports: []const ir.Constant = &.{},
    type_imports: []const ir.Export,
    function_imports: []const @import("function_import.zig"),
    members: []const @import("function_import.zig") = &.{},
    functions: ir.SignatureTable,
    native_modules: ir.NativeModuleTable,
    /// The body owns the local FunctionId immediately after the imported signatures.
    function: ?ir.Function,
    stores: ir.StoreTable,
};

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    value: Module,
    pub fn deinit(self: *Result) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

pub const TypeLink = struct {
    pub const Table = @import("link/types.zig");
    const Types = Table;
    const Origins = @import("nominal_origins.zig");
    pub const Error = Types.Error;

    pub const Result = struct {
        arena: std.heap.ArenaAllocator,
        types: ir.TypeTable,
        nominal_types: Origins.Table,
        mappings: []const []const ir.TypeId,
        pub fn deinit(self: *@This()) void {
            self.arena.deinit();

            self.* = undefined;
        }
    };
    pub fn merge(allocator: std.mem.Allocator, modules: []const Module) TypeLink.Error!TypeLink.Result {
        var arena = std.heap.ArenaAllocator.init(allocator);

        errdefer arena.deinit();

        var temporary = std.heap.ArenaAllocator.init(allocator);

        defer temporary.deinit();

        var types = try Types.init(arena.allocator());
        const mappings = try arena.allocator().alloc([]const ir.TypeId, modules.len);

        for (modules, mappings, 0..) |module, *mapping, index| {
            mapping.* = try types.append(temporary.allocator(), module);

            if (index + 1 < modules.len and !temporary.reset(.retain_capacity)) return error.OutOfMemory;
        }

        return .{ .arena = arena, .types = types.items.view(), .nominal_types = types.origins.items.view(), .mappings = mappings };
    }
};

pub const FunctionPublication = struct {
    pub fn pendingType(comptime Pending: type) bool {
        return @hasField(std.meta.Child(Pending), "reserve_functions");
    }
    pub fn commit(storage: *ir.FunctionStorage, allocator: std.mem.Allocator, pending: anytype) std.mem.Allocator.Error!void {
        if (pending.reserve_functions) |count| {
            try storage.reserve(allocator, @intCast(count));
        }

        if (pending.function_body) |body| storage.publishBody(body);
    }
    pub fn publishLengths(target: *ir.FunctionStorage, visible: ?u64) void {
        const length: usize = @intCast(visible orelse return);

        inline for (@typeInfo(ir.FunctionStorage).@"struct".field_names) |field| {
            const column = &@field(target, field);

            column.items = column.allocatedSlice()[0..length];
        }
    }
    pub const Descriptors = struct {
        const materialize = @import("generated_artifact_external_record");

        pub fn function(value: anytype) ir.Function {
            return .{
                .file_name = value.file,
                .input_type = @fromBackingInt(value.ports.input),
                .output_type = @fromBackingInt(value.ports.output),
                .output_ownership = @fromBackingInt(@intCast(@backingInt(value.ownership))),
                .store_mode = @fromBackingInt(@intCast(@backingInt(value.store_mode))),
                .symbols = zx.columns.view(ir.SymbolTable, value.symbols),
                .expressions = zx.columns.view(ir.ExpressionTable, value.expressions),
                .contracts = zx.columns.view(ir.ContractTable, value.contracts),
                .body = control(value.root, value.control),
                .stores = if (value.store_table) |table| zx.columns.view(ir.StoreTable, table) else .{},
                .external = if (value.external) |native| .{
                    .module = @fromBackingInt(value.ports.native_module.?),
                    .input = if (native.parameters) |parameters| .{ .names = parameters } else null,
                    .member = native.members,
                    .export_name = native.export_name,
                    .errors = native.errors,
                    .allocator_argument = value.allocator_argument,
                    .io_argument = value.io_argument,
                    .process_argument = value.process_argument,
                    .expand_tuple = value.expand_tuple,
                    .fallible = value.fallible,
                    .concurrent = value.concurrent,
                } else null,
            };
        }
        pub fn control(root: ?u32, table: anytype) ir.ControlBody {
            return if (table) |borrowed|
                .{ .control = zx.columns.pointer(*const ir.ControlTable, borrowed), .root = if (root) |id| @fromBackingInt(id) else null }

            else
                .{};
        }

        pub fn ownExternal(allocator: std.mem.Allocator, value: ir.External, module: ir.NativeModuleId) Error!ir.External {
            const input = borrowExternal(std.meta.Child(materialize.Input), value);

            const owned = zx.columns.invoke(materialize.executeValue, allocator, &input) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
                else => return error.InvalidModule,
            };

            return applyExternal(value, module, owned);
        }

        pub fn borrowExternal(comptime Input: type, value: ir.External) Input {
            return .{
                .members = value.member,
                .errors = value.errors,
                .export_name = value.export_name,
                .parameters = if (value.input) |native| native.names else null,
            };
        }
        pub fn applyExternal(value: ir.External, module: ir.NativeModuleId, owned: anytype) ir.External {
            var result = value;
            result.module = module;
            result.member = owned.members;
            result.errors = owned.errors;
            result.export_name = owned.export_name;
            result.input = if (owned.parameters) |parameters| .{ .names = parameters } else null;

            return result;
        }
        pub fn emptyBody(comptime Body: type) Body {
            return .{
                .symbols = zx.columns.pointer(@FieldType(Body, "symbols"), &ir.FunctionStorage.empty_symbols),
                .expressions = zx.columns.pointer(@FieldType(Body, "expressions"), &ir.FunctionStorage.empty_expressions),
                .contracts = zx.columns.pointer(@FieldType(Body, "contracts"), &ir.FunctionStorage.empty_contracts),
                .control = zx.columns.pointer(@FieldType(Body, "control"), (ir.ControlBody{}).control),
                .stores = zx.columns.pointer(@FieldType(Body, "stores"), &ir.FunctionStorage.empty_stores),
            };
        }
    };
};
