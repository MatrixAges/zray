const std = @import("std");
const zx = @import("zx");
const analyze = @import("function_effects").analyze_effects;
const AnalyzeInput = analyze.Input;
pub const ir = zx.ir;
pub const programPure = @import("frontend").isProgramPure;
const scalar: ir.TypeId = @fromBackingInt(@backingInt(ir.Scalar.u64));

fn effects(allocator: std.mem.Allocator, table: ir.FunctionTable, concurrent: bool) ![]const bool {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const columns = zx.columns.view(@FieldType(AnalyzeInput, "functions"), table);

    const result = try analyze.executeIn(arena.allocator(), .{
        .functions = columns,
        .concurrent = concurrent,
        .allow_state_writes = null,
        .allowed_ext_ids = null,
        .readonly_stores = null,
        .prefix = null,
    });

    return allocator.dupe(bool, result);
}

pub fn functionEffects(allocator: std.mem.Allocator, value: ir.Program) ![]const bool {
    return effects(allocator, value.functions, false);
}

pub fn callSafe(allocator: std.mem.Allocator, table: ir.FunctionTable, id: ir.FunctionId) !bool {
    const values = try effects(allocator, table, true);

    defer allocator.free(values);

    const index = @backingInt(id);

    return index < values.len and values[index];
}

pub const Effect = union(enum) {
    none,
    call: struct { target: u32, bound: bool = false },
    store_get,
    task,
    await_task,
    cancel_task,
    parallel,
};

pub const Function = struct {
    native: bool = false,
    concurrent: bool = false,
    store: bool = false,
    effect: Effect = .none,
};

pub fn expressions(allocator: std.mem.Allocator, effect: Effect) !ir.ExpressionTable {
    const literal: ir.Expression = .{ .type_id = scalar, .span = .{ .start = 0, .end = 0 }, .value = .{ .integer = 1 } };

    if (effect == .none) return ir.ExpressionTable.fromValues(allocator, &.{literal});

    const value: @FieldType(ir.Expression, "value") = switch (effect) {
        .none => unreachable,
        .call => |call| .{ .call = .{ .function = @fromBackingInt(call.target), .argument = @fromBackingInt(0), .stores = if (call.bound) &.{0} else &.{} } },
        .store_get => .{ .store_get = 0 },
        .task => .{ .task = .{ .body = @fromBackingInt(0), .captures = &.{} } },
        .await_task => .{ .await_task = @fromBackingInt(0) },
        .cancel_task => .{ .cancel_task = @fromBackingInt(0) },
        .parallel => .{ .parallel = &.{.{ .task = @fromBackingInt(0), .field = null }} },
    };

    const table = try ir.ExpressionTable.fromValues(allocator, &.{ literal, .{ .type_id = scalar, .span = .{ .start = 0, .end = 0 }, .value = value } });

    try std.testing.expect(table.validStructure());

    return table;
}

pub fn stores(allocator: std.mem.Allocator, enabled: bool) !ir.StoreTable {
    return ir.StoreTable.fromValues(allocator, if (enabled) &.{.{ .path = "shared", .type_id = scalar }} else &.{});
}

pub fn program(allocator: std.mem.Allocator, functions: []const Function, root: Effect) !ir.Program {
    const values = try allocator.alloc(ir.Function, functions.len);

    for (functions, values) |source, *value| {
        value.* = .{
            .file_name = "effect.zx",
            .input_type = scalar,
            .output_type = scalar,
            .output_ownership = .copy,
            .symbols = .{},
            .expressions = try expressions(allocator, source.effect),
            .body = .{},
            .stores = try stores(allocator, source.store),
            .external = if (source.native) .{ .module = @fromBackingInt(0), .member = &.{"probe"}, .concurrent = source.concurrent } else null,
        };
    }

    const table = try ir.FunctionTable.fromValues(allocator, values);

    try std.testing.expect(table.validStructure());

    return .{ .file_name = "main.zx", .types = .{}, .symbols = .{}, .expressions = try expressions(allocator, root), .input_type = scalar, .output_type = scalar, .body = .{}, .functions = table };
}

pub fn summary(specifications: []const Function, expected: []const bool, task_expected: []const bool) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const value = try program(arena.allocator(), specifications, .none);
    const result = try functionEffects(std.testing.allocator, value);

    defer std.testing.allocator.free(result);

    try std.testing.expectEqualSlices(bool, expected, result);
    for (task_expected, 0..) |allowed, index| try std.testing.expectEqual(allowed, try callSafe(std.testing.allocator, value.functions, @fromBackingInt(@intCast(index))));
}
