const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Analyzer = @import("../analyzer.zig");
const Types = @import("../types.zig");
const Builder = @import("builder.zig");
const Callback = @import("callback.zig").Result;

pub const Options = struct { tuple_result: bool = false, projection: ?u64 = null, span: zx.Span, kind: @FieldType(ir.Transform, "kind"), target: ir.ExprId, initial: ?ir.ExprId, ignored: ?ir.ExprId, callback: Callback, result_type: ir.TypeId };

pub fn lower(analyzer: *Analyzer, options: Options) zx.Error!ir.ExprId {
    if (options.kind == .sort) return lowerSort(analyzer, options);

    const builder = Builder{ .analyzer = analyzer, .span = options.span };
    const source_symbol = try builder.symbol("$collection_source", analyzer.node(options.target).type_id);
    const source = try builder.reference(source_symbol);
    var bindings: std.ArrayList(ir.ScopeBinding) = .empty;

    try bindings.append(analyzer.allocator, .{ .symbol = source_symbol, .value = options.target, .borrow = true });

    if (options.ignored) |ignored| {
        const type_id = analyzer.node(ignored).type_id;
        const symbol = if (type_id == Types.scalarId(.void)) null else try builder.symbol("$collection_argument", type_id);

        try bindings.append(analyzer.allocator, .{ .symbol = symbol, .value = ignored, .borrow = true });
    }

    const initial_result = switch (options.kind) {
        .sort => unreachable,
        .map, .filter => try builder.expression(options.result_type, .{ .list = &.{} }),
        .every, .some => try builder.expression(Types.scalarId(.bool), .{ .boolean = options.kind == .every }),
        .reduce => options.initial orelse try builder.expression(options.result_type, .{ .index = .{ .target = source, .index = try builder.integer(0) } }),
    };

    var fields: std.ArrayList(Builder.Field) = .empty;

    try fields.appendSlice(analyzer.allocator, &.{
        .{ .name = "source", .value = source },
        .{ .name = "index", .value = try builder.integer(@intFromBool(options.kind == .reduce and options.initial == null)) },
        .{ .name = "result", .value = initial_result },
    });

    if (options.callback.captures.len != 0) {
        const values = try analyzer.allocator.alloc(ir.ExprId, options.callback.captures.len);

        for (options.callback.captures, values) |capture, *value| value.* = capture.value;
        try fields.append(analyzer.allocator, .{ .name = "captures", .value = try builder.tuple(values) });
    }

    const initial = try builder.object(fields.items);
    const state_type = analyzer.node(initial).type_id;
    const condition_parameter = try builder.symbol("$collection_condition", state_type);
    const parameter = try builder.symbol("$collection_state", state_type);

    analyzer.symbols.ownership.items[@backingInt(condition_parameter)] = .Borrowed;
    analyzer.symbols.ownership.items[@backingInt(parameter)] = .Borrowed;

    const iteration = try builder.expression(state_type, .{ .iteration = .{
        .initial = initial,
        .condition_parameter = condition_parameter,
        .parameter = parameter,
        .condition = try condition(builder, options.kind, condition_parameter),
        .body = try @import("step.zig").build(builder, options.kind, parameter, options.callback),
        .postcondition = false,
    } });

    const result_symbol = try builder.symbol("$collection_result", state_type);

    try bindings.append(analyzer.allocator, .{ .symbol = result_symbol, .value = iteration });

    var result = try builder.field(try builder.reference(result_symbol), "result");

    if (options.tuple_result) {
        if (options.projection) |slot| {
            if (options.kind == .reduce) {
                if (slot == 0) result = source;
            } else if (slot == 1) result = try builder.expression(Types.scalarId(.void), .unit);
        } else if (options.kind == .reduce) {
            result = try builder.tuple(&.{ source, result });
        } else {
            result = try builder.tuple(&.{ result, try builder.expression(Types.scalarId(.void), .unit) });
        }
    }

    return builder.expression(analyzer.node(result).type_id, .{ .scope = .{
        .bindings = try bindings.toOwnedSlice(analyzer.allocator),
        .result = result,
    } });
}

fn condition(builder: Builder, kind: @FieldType(ir.Transform, "kind"), parameter: ir.SymbolId) zx.Error!ir.ExprId {
    const current = try builder.reference(parameter);
    const length = try builder.expression(Types.scalarId(.u64), .{ .length = try builder.field(current, "source") });
    const bound = try builder.expression(Types.scalarId(.bool), .{ .binary = .{ .operator = .less, .left = try builder.field(current, "index"), .right = length } });

    if (kind != .every and kind != .some) return bound;

    const result = try builder.field(current, "result");
    const continuing = if (kind == .every) result else try builder.expression(Types.scalarId(.bool), .{ .unary = .{ .operator = .not, .operand = result } });

    return builder.expression(Types.scalarId(.bool), .{ .binary = .{ .operator = .logical_and, .left = bound, .right = continuing } });
}

fn lowerSort(analyzer: *Analyzer, options: Options) zx.Error!ir.ExprId {
    const builder = Builder{ .analyzer = analyzer, .span = options.span };
    const list_type = analyzer.node(options.target).type_id;
    const element_type = analyzer.types.get(list_type).list;
    const values = try analyzer.allocator.alloc(ir.ExprId, options.callback.captures.len);

    for (values, options.callback.captures) |*value, capture| value.* = capture.value;

    const environment = try builder.tuple(values);
    const parameter = try builder.symbol("$sort_context", analyzer.node(environment).type_id);
    const context = try builder.reference(parameter);
    const bindings = try analyzer.allocator.alloc(ir.ScopeBinding, values.len);

    for (bindings, options.callback.captures, 0..) |*binding, capture, index| {
        const value = try builder.expression(analyzer.symbols.at(@backingInt(capture.target)).type_id, .{ .tuple_field = .{ .target = context, .index = @intCast(index) } });

        binding.* = .{ .symbol = capture.target, .value = value, .borrow = true };
    }

    const body = try builder.expression(analyzer.node(options.callback.body).type_id, .{ .scope = .{ .bindings = bindings, .result = options.callback.body } });
    const parameters = try analyzer.allocator.alloc(ir.SymbolId, 3);

    for (parameters[0..2], 0..) |*symbol, index| symbol.* = if (index < options.callback.parameters.len) options.callback.parameters[index] else try builder.symbol(if (index == 0) "$sort_left" else "$sort_right", element_type);

    parameters[2] = parameter;

    const sorted = try builder.expression(list_type, .{ .transform = .{ .kind = .sort, .target = options.target, .parameters = parameters, .body = body, .initial = environment } });
    const result_symbol = try builder.symbol("$sort_result", list_type);
    const value = try builder.reference(result_symbol);
    const unit = try builder.expression(Types.scalarId(.void), .unit);
    const result = if (options.projection) |slot| (if (slot == 0) value else unit) else try builder.tuple(&.{ value, unit });

    return builder.expression(analyzer.node(result).type_id, .{ .scope = .{ .bindings = try analyzer.allocator.dupe(ir.ScopeBinding, &.{.{ .symbol = result_symbol, .value = sorted }}), .result = result } });
}
