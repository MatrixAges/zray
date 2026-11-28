const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Model = @import("../../artifact.zig");
const Nodes = @import("../../artifact/nodes.zig");

pub const Tables = struct {
    types: ir.TypeTable,
    functions: ir.FunctionTable,
    native_modules: ir.NativeModuleTable,
};

pub fn fromPublication(path: []const u8, published: anytype, tables: Tables, exports: []const ir.Export, constants: []const ir.Constant) ir.Program {
    const payload = published.body;

    return .{
        .file_name = path,
        .types = tables.types,
        .input_type = @fromBackingInt(published.ports.input_type),
        .output_type = @fromBackingInt(published.ports.output_type),
        .output_ownership = @fromBackingInt(@intCast(@backingInt(published.ports.ownership))),
        .symbols = if (payload) |value| zx.columns.view(ir.SymbolTable, value.symbols) else .{},
        .expressions = if (payload) |value| zx.columns.view(ir.ExpressionTable, value.expressions) else .{},
        .body = if (payload) |value| @import("../../artifact/materializing/publication/host.zig").Descriptors.control(value.root, value.control) else .{},
        .contracts = if (payload) |value| zx.columns.view(ir.ContractTable, value.contracts) else .{},
        .exports = exports,
        .constant_exports = constants,
        .functions = tables.functions,
        .native_modules = tables.native_modules,
        .stores = zx.columns.view(ir.StoreTable, published.stores),
        .store_mode = @fromBackingInt(@intCast(@backingInt(published.ports.store_mode))),
        .type_only = payload == null,
    };
}

pub fn materialize(allocator: std.mem.Allocator, module: *const Model.Module, body: ?*const ir.Function, recursive: ?ir.FunctionId, tables: Tables, mapping: []const ir.TypeId) Model.Error!ir.Program {
    var assembled = try assemble(allocator, module, body, tables, mapping);

    if (recursive) |id| try @import("../../function_body.zig").entry(allocator, &assembled, id);

    return assembled;
}

pub fn assemble(allocator: std.mem.Allocator, module: *const Model.Module, body: ?*const ir.Function, tables: Tables, mapping: []const ir.TypeId) Model.Error!ir.Program {
    var nodes: Nodes = .{ .allocator = allocator, .types = .{ .mapped = mapping }, .functions = .{ .indexed = &.{} }, .native_modules = .{ .indexed = &.{} } };
    const stores = try nodes.stores(module.stores);
    const exports = try allocator.alloc(ir.Export, module.exports.len);

    for (exports, module.exports) |*item, original| {
        item.* = .{ .name = try allocator.dupe(u8, original.name), .type_id = try nodes.types.include(original.type_id) };
    }

    const constant_exports = try nodes.constants(module.constant_exports);

    return program(try allocator.dupe(u8, module.path), body, tables, stores, exports, constant_exports);
}

pub fn program(path: []const u8, body: ?*const ir.Function, tables: Tables, stores: ir.StoreTable, exports: []const ir.Export, constant_exports: []const ir.Constant) ir.Program {
    const unit: ir.TypeId = @fromBackingInt(@as(u32, @backingInt(ir.Scalar.void)));

    return .{
        .file_name = path,
        .types = tables.types,
        .input_type = if (body) |value| value.input_type else unit,
        .output_type = if (body) |value| value.output_type else unit,
        .output_ownership = if (body) |value| value.output_ownership else .borrowed,
        .symbols = if (body) |value| value.symbols else .{},
        .expressions = if (body) |value| value.expressions else .{},
        .body = if (body) |value| value.body else .{},
        .contracts = if (body) |value| value.contracts else .{},
        .exports = exports,
        .constant_exports = constant_exports,
        .functions = tables.functions,
        .native_modules = tables.native_modules,
        .stores = stores,
        .store_mode = if (body) |value| value.store_mode else .transaction,
        .type_only = body == null,
    };
}

pub const Publication = struct {
    const Surface = @import("../../artifact/surface.zig").Publication;
    const verification = @import("../../artifact/validation/view.zig");
    const Retained = @import("../artifact/binding/host.zig").Retained;
    const destination = @import("../../artifact/materializing/publication/host.zig").Descriptors;
    const rule = @import("generated_artifact_program_publication");
    const Input = std.meta.Child(rule.Input);
    const Store = std.meta.Child(@FieldType(Input, "store_source"));
    const Destination = std.meta.Child(@FieldType(Input, "destination"));
    const Empty = std.meta.Child(@FieldType(Input, "empty"));
    const Entry = @typeInfo(@FieldType(Input, "retained")).optional.child;
    const empty = destination.emptyBody(Empty);

    pub fn finish(allocator: std.mem.Allocator, temporary: std.mem.Allocator, module: *const Model.Module, function: ?Retained, state: verification.State, mapping: []const ir.TypeId) Model.Error!ir.Program {
        const source_stores = zx.columns.columns(Store, module.stores);
        var surface: Surface(std.meta.Child(@FieldType(Input, "surface"))) = undefined;

        surface.init(module.exports, module.constant_exports, .{ .mapped = mapping });
        errdefer surface.release(allocator);

        const target: Destination = .{ .current = state.functions.count() };
        var arena = std.heap.ArenaAllocator.init(temporary);

        defer arena.deinit();

        const scratch = arena.allocator();

        const request: Input = .{
            .store_source = &source_stores,
            .surface = &surface.input,
            .path = module.path,
            .destination = &target,
            .empty = &empty,
            .retained = if (function) |value| zx.columns.pointer(Entry, value) else null,
        };

        var host = surface.host(allocator, state.functions, allocator);
        const outcome = rule.executeIn(allocator, &request, &host) catch |err| return verification.publicationError(err);
        const published = outcome orelse return error.InvalidModule;
        var validation: verification.View = undefined;

        validation.init(state, &surface, scratch);

        _ = try validation.execute(scratch, published, &empty);

        const linked_tables: Tables = .{
            .types = state.types.view(),
            .functions = state.functions.view(),
            .native_modules = state.native_modules.*,
        };

        return fromPublication(published.path, published, linked_tables, surface.exports(), surface.constants());
    }
};
