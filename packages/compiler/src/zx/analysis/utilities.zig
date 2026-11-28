const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const syntax = zx.syntax.borrow;
const Analyzer = @import("analyzer.zig");
const Types = @import("types.zig");
const Builder = @import("collections/builder.zig");
pub const Operation = @import("../modules/intrinsic.zig").Operation;

pub fn arity(operation: Operation) usize {
    return switch (operation) {
        .pick, .omit, .take, .takeRight, .drop, .dropRight => 2,
        .clamp, .inRange => 3,
        else => 1,
    };
}

pub fn analyze(self: *Analyzer, expression: anytype, operation: Operation, _: ?ir.TypeId) zx.Error!ir.ExprId {
    const call = syntax.value(expression).call;

    if (call.arguments.len != arity(operation)) return self.reporter.fail(.type_mismatch, expression.span, "utility argument count mismatch");
    if ((operation == .isNil or operation == .isNotNil) and syntax.value(syntax.item(call.arguments, 0)) == .null_value) return self.append(.{ .type_id = Types.scalarId(.bool), .span = expression.span, .value = .{ .boolean = operation == .isNil } });

    const first = try self.expression(syntax.item(call.arguments, 0), null);
    const first_type = self.node(first).type_id;

    if (operation == .identity) return first;

    if (operation == .pick or operation == .omit) {
        if (self.types.get(first_type) != .object) return self.reporter.fail(.type_mismatch, expression.span, "object selection requires an object");

        return @import("object_selection.zig").analyzeAt(self, expression, first, operation == .omit, 1);
    }

    const builder = Builder{ .analyzer = self, .span = expression.span };
    var values: std.ArrayList(ir.ExprId) = .empty;
    var bindings: std.ArrayList(ir.ScopeBinding) = .empty;

    for (0..call.arguments.len) |index| {
        const hint = if (operation == .clamp or operation == .inRange) first_type else Types.scalarId(.u64);
        const value = if (index == 0) first else try self.expression(syntax.item(call.arguments, index), hint);
        const symbol = if (self.node(value).type_id == Types.scalarId(.void)) null else try builder.symbol("$utils_argument", self.node(value).type_id);

        try bindings.append(self.allocator, .{ .symbol = symbol, .value = value, .borrow = true });
        try values.append(self.allocator, if (symbol) |id| try builder.reference(id) else value);
    }

    const result = try lowerValue(builder, operation, values.items);

    return builder.expression(self.node(result).type_id, .{ .scope = .{ .bindings = try bindings.toOwnedSlice(self.allocator), .result = result } });
}

pub fn binary(builder: Builder, operator: ir.Operator, left: ir.ExprId, right: ir.ExprId) zx.Error!ir.ExprId {
    const type_id = switch (operator) {
        .add, .subtract => builder.analyzer.node(left).type_id,
        else => Types.scalarId(.bool),
    };

    return builder.expression(type_id, .{ .binary = .{ .operator = operator, .left = left, .right = right } });
}

pub fn choice(builder: Builder, condition: ir.ExprId, yes: ir.ExprId, no: ir.ExprId) zx.Error!ir.ExprId {
    return builder.expression(builder.analyzer.node(yes).type_id, .{ .conditional = .{ .condition = condition, .yes = yes, .no = no } });
}

fn lowerValue(builder: Builder, operation: Operation, values: []const ir.ExprId) zx.Error!ir.ExprId {
    const first = values[0];
    const type_id = builder.analyzer.node(first).type_id;

    if (operation == .identity) return first;

    if (operation == .isNil or operation == .isNotNil) {
        if (builder.analyzer.types.get(type_id) != .optional) return builder.expression(Types.scalarId(.bool), .{ .boolean = operation == .isNotNil });

        const none = try builder.expression(type_id, .none);

        return binary(builder, if (operation == .isNil) .equal else .not_equal, first, none);
    }

    if (operation == .clamp or operation == .inRange) {
        if (!Types.isInteger(type_id) and !Types.isFloat(type_id)) return builder.analyzer.reporter.fail(.type_mismatch, builder.span, "numeric utility requires numeric values of the same type");

        const lower_bound = values[1];
        const upper_bound = values[2];

        if (operation == .inRange) {
            const ordered = try binary(builder, .less_equal, lower_bound, upper_bound);
            const start = try choice(builder, ordered, lower_bound, upper_bound);
            const end = try choice(builder, ordered, upper_bound, lower_bound);

            return binary(builder, .logical_and, try binary(builder, .greater_equal, first, start), try binary(builder, .less, first, end));
        }

        const bounded = try choice(builder, try binary(builder, .less, first, lower_bound), lower_bound, first);

        return choice(builder, try binary(builder, .greater, bounded, upper_bound), upper_bound, bounded);
    }

    if (builder.analyzer.types.get(type_id) != .list) return builder.analyzer.reporter.fail(.type_mismatch, builder.span, "array utility requires a list");

    return lowerList(builder, operation, values);
}

fn lowerList(builder: Builder, operation: Operation, values: []const ir.ExprId) zx.Error!ir.ExprId {
    const analyzer = builder.analyzer;
    const source = values[0];
    const list_type = analyzer.node(source).type_id;
    const element_type = analyzer.types.get(list_type).list;
    const length = try builder.expression(Types.scalarId(.u64), .{ .length = source });

    if (operation == .take or operation == .takeRight or operation == .drop or operation == .dropRight) {
        return lowerRange(builder, operation, values, list_type, element_type, length);
    }

    const zero = try builder.integer(0);
    const present = try binary(builder, .greater, length, zero);

    if (operation == .head or operation == .last) {
        const optional = try analyzer.types.wrap(.optional, element_type);
        const index = if (operation == .head) zero else try binary(builder, .subtract, length, try builder.integer(1));
        const element = try builder.expression(element_type, .{ .index = .{ .target = source, .index = index } });

        return choice(builder, present, try builder.expression(optional, .{ .some = element }), try builder.expression(optional, .none));
    }

    if (!Types.isInteger(element_type) and !Types.isFloat(element_type)) return analyzer.reporter.fail(.type_mismatch, builder.span, "numeric array utility requires numeric elements");

    const parameters = [_]ir.SymbolId{
        try builder.symbol("$utils_item", element_type),
        try builder.symbol("$utils_index", element_type),
    };

    const first = try builder.reference(parameters[0]);
    const second = try builder.reference(parameters[1]);

    const initial = if (operation == .sum)
        try builder.expression(element_type, if (Types.isFloat(element_type)) .{ .float = 0 } else .{ .integer = 0 })
    else
        try builder.expression(element_type, .{ .index = .{ .target = source, .index = zero } });

    const body = if (operation == .sum)
        try binary(builder, .add, first, second)
    else
        try choice(builder, try binary(builder, if (operation == .min) .less else .greater, first, second), first, second);

    const result = try @import("collections/lower.zig").lower(analyzer, .{
        .span = builder.span,
        .kind = .reduce,
        .target = source,
        .initial = initial,
        .ignored = null,
        .callback = .{ .parameters = try analyzer.allocator.dupe(ir.SymbolId, &parameters), .captures = &.{}, .body = body },
        .result_type = element_type,
    });

    if (operation != .min and operation != .max) return result;

    const optional = try analyzer.types.wrap(.optional, element_type);

    return choice(builder, present, try builder.expression(optional, .{ .some = result }), try builder.expression(optional, .none));
}

fn lowerRange(builder: Builder, operation: Operation, values: []const ir.ExprId, list_type: ir.TypeId, element_type: ir.TypeId, length: ir.ExprId) zx.Error!ir.ExprId {
    const analyzer = builder.analyzer;
    const source = values[0];
    const count = values[1];
    const bounded = try choice(builder, try binary(builder, .less, count, length), count, length);
    const remaining = try binary(builder, .subtract, length, bounded);
    const zero = try builder.integer(0);

    const start = switch (operation) {
        .take, .dropRight => zero,
        .takeRight => remaining,
        else => bounded,
    };

    const end = switch (operation) {
        .take => bounded,
        .dropRight => remaining,
        else => length,
    };

    const initial = try builder.object(&.{
        .{ .name = "source", .value = source },
        .{ .name = "index", .value = start },
        .{ .name = "end", .value = end },
        .{ .name = "result", .value = try builder.expression(list_type, .{ .list = &.{} }) },
    });

    const state_type = analyzer.node(initial).type_id;
    const condition_parameter = try builder.symbol("$collection_condition", state_type);
    const parameter = try builder.symbol("$collection_state", state_type);

    analyzer.symbols.ownership.items[@backingInt(condition_parameter)] = .Borrowed;
    analyzer.symbols.ownership.items[@backingInt(parameter)] = .Borrowed;

    const condition_state = try builder.reference(condition_parameter);
    const condition = try binary(builder, .less, try builder.field(condition_state, "index"), try builder.field(condition_state, "end"));
    const current = try builder.reference(parameter);
    const original = try builder.field(current, "source");
    const index = try builder.field(current, "index");
    const element = try builder.expression(element_type, .{ .index = .{ .target = original, .index = index } });

    const body = try builder.object(&.{
        .{ .name = "source", .value = original },
        .{ .name = "index", .value = try binary(builder, .add, index, try builder.integer(1)) },
        .{ .name = "end", .value = try builder.field(current, "end") },
        .{ .name = "result", .value = try builder.push(try builder.field(current, "result"), element) },
    });

    const iteration = try builder.expression(state_type, .{ .iteration = .{
        .initial = initial,
        .condition_parameter = condition_parameter,
        .parameter = parameter,
        .condition = condition,
        .body = body,
        .postcondition = false,
    } });

    const result = try builder.symbol("$collection_result", state_type);

    return builder.expression(list_type, .{ .scope = .{
        .bindings = try analyzer.allocator.dupe(ir.ScopeBinding, &.{.{ .symbol = result, .value = iteration }}),
        .result = try builder.field(try builder.reference(result), "result"),
    } });
}
