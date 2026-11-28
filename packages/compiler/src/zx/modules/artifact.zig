const std = @import("std");
const Analysis = @import("../analysis/analyze.zig");
pub const type_link = TypeLink;
pub const program_link = @import("link/program.zig");
pub const source_initializer = @import("link/initializer/host.zig");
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
        const value = try @import("artifact/prepared/root.zig").extract(arena.allocator(), scratch, analysis, record);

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

const ir = @import("zx").ir;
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
