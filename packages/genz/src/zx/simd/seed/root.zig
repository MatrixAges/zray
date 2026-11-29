const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../../../node.zig");
const Lower = @import("../../lower.zig");
const aggregate = @import("../../aggregate.zig");
const intrinsic = @import("../../intrinsics/seed.zig");
const expression = @import("expression.zig");
const File = @This();

pub fn lower(self: *Lower, id: ir.ExprId, value: ir.Transform) Lower.Error!?node.ExpressionId {
    if (value.kind != .map or value.initial != null) return null;

    const input = self.program.typeOf(self.program.expression(value.target).type_id).list;
    const output = self.program.typeOf(self.program.expression(id).type_id).list;
    const scalar = self.program.typeOf(input);

    if (input != output or scalar != .scalar or (scalar.scalar != .f32 and scalar.scalar != .f64)) return null;

    const context = expression.Context{ .element = value.parameters[0] };

    if (!expression.supported(self.program, value.body, context, input)) return null;

    return try @import("../../state_value/list.zig").wrap(self, self.program.expression(id).type_id, try emit(self, value.target, value.body, input, context), false);
}

pub fn emit(self: *Lower, target: ir.ExprId, callback: ir.ExprId, input: ir.TypeId, context: expression.Context) Lower.Error!node.ExpressionId {
    var body: std.ArrayList(node.Statement) = .empty;
    const source = try aggregate.bind(self, &body, try @import("../../state_value/list.zig").expression(self, target));
    const element_type = try self.typeExpr(input);
    const length = try self.field(source, "len");
    const result = try aggregate.bind(self, &body, try self.call(try self.field(try self.builder.identifier("allocator"), "alloc"), &.{ element_type, length }, true));
    const suggested = try intrinsic.standard(self, &.{ "simd", "suggestVectorLength" }, &.{element_type}, false);
    const width = try aggregate.bind(self, &body, try self.builder.expression(.{ .comptime_value = try intrinsic.binary(self, .coalesce, suggested, try self.builder.integer(1)) }));
    const vector_type = try self.builtin(.Vector, &.{ width, element_type });
    const chunks = try aggregate.bind(self, &body, try intrinsic.binary(self, .divide, length, width));
    const chunk_name = try self.fresh("chunk");
    var vector_body: std.ArrayList(node.Statement) = .empty;
    const offset = try aggregate.bind(self, &vector_body, try intrinsic.binary(self, .multiply, try self.builder.identifier(chunk_name), width));
    const element = try self.cast(vector_type, try chunk(self, source, offset, width));

    try vector_body.append(self.allocator, .{ .assignment = .{
        .target = try chunk(self, result, offset, width),
        .value = try expression.lower(self, callback, context, vector_type, element),
    } });

    try body.append(self.allocator, .{ .for_loop = .{
        .iterable = try self.builder.expression(.{ .range = .{ .start = try self.builder.integer(0), .end = chunks } }),
        .capture = chunk_name,
        .body = try self.builder.statements(vector_body.items),
    } });

    const tail = try aggregate.bind(self, &body, try intrinsic.binary(self, .multiply, chunks, width));
    const index_name = try self.fresh("index");
    const element_name = try self.fresh("element");
    const tail_value = try expression.lower(self, callback, context, null, try self.builder.identifier(element_name));

    const assignment = node.Statement{ .assignment = .{
        .target = try self.builder.expression(.{ .index = .{ .target = result, .index = try intrinsic.binary(self, .add, tail, try self.builder.identifier(index_name)) } }),
        .value = tail_value,
    } };

    try body.append(self.allocator, .{ .for_loop = .{
        .iterable = try self.builder.expression(.{ .slice = .{ .target = source, .start = tail } }),
        .capture = if (expression.usesElement(self.program, callback, context)) element_name else "_",
        .index_capture = index_name,
        .body = try self.builder.statements(&.{assignment}),
    } });

    return try aggregate.finish(self, &body, result);
}

fn chunk(self: *Lower, target: node.ExpressionId, offset: node.ExpressionId, width: node.ExpressionId) Lower.Error!node.ExpressionId {
    const remaining = try self.builder.expression(.{ .slice = .{ .target = target, .start = offset } });
    const values = try self.builder.expression(.{ .slice = .{ .target = remaining, .start = try self.builder.integer(0), .end = width } });

    return self.builder.expression(.{ .dereference = values });
}

pub const Iteration = struct {
    const Consumer = @import("../../iteration_consumer.zig").Consumer;
    const proof = Proof;

    pub fn lower(self: *Lower, value: ir.Iteration, consumer: Consumer) Lower.Error!?node.ExpressionId {
        const program = self.program;
        const output = program.typeOf(program.expression(consumer.result).type_id);

        if (value.postcondition or output != .list) return null;

        const scalar = program.typeOf(output.list);

        if (scalar != .scalar or (scalar.scalar != .f32 and scalar.scalar != .f64)) return null;

        const result_index = expression.field(program, consumer.result, consumer.symbol) orelse return null;
        const condition = program.expression(value.condition).value;

        if (condition != .binary or condition.binary.operator != .less) return null;

        const index = expression.field(program, condition.binary.left, value.condition_parameter) orelse return null;
        const bound = program.expression(condition.binary.right).value;

        if (bound != .length) return null;

        const source_index = expression.field(program, bound.length, value.condition_parameter) orelse return null;

        if (index == source_index or index == result_index or source_index == result_index) return null;

        const initial = program.expression(value.initial).value;
        const body = program.expression(value.body).value;

        if (initial != .object or body != .scope) return null;

        const next = program.expression(body.scope.result).value;

        if (next != .object or next.object.fields.len != initial.object.fields.len) return null;

        const source = proof.member(program, value.initial, source_index) orelse return null;
        const start = proof.member(program, value.initial, index) orelse return null;
        const empty = proof.member(program, value.initial, result_index) orelse return null;

        if (program.expression(source).type_id != program.expression(consumer.result).type_id or !proof.integer(program, start, 0)) return null;

        const index_type = program.typeOf(program.expression(start).type_id);

        if (index_type != .scalar or index_type.scalar != .u64) return null;

        const empty_value = program.expression(empty).value;

        if (empty_value != .list or empty_value.list.len != 0) return null;

        const context = expression.Context{ .bindings = body.scope.bindings, .iteration = .{ .symbol = value.parameter, .source = source_index, .index = index } };
        const appended = proof.member(program, body.scope.result, result_index) orelse return null;
        const projection = program.expression(appended).value;

        if (projection != .tuple_field or projection.tuple_field.index != 0) return null;

        const push = program.expression(projection.tuple_field.target).value;

        if (push != .list_operation or push.list_operation.kind != .push or push.list_operation.arguments.len != 1) return null;
        if (expression.field(program, push.list_operation.target, value.parameter) != result_index) return null;

        const callback = push.list_operation.arguments[0];

        if (!expression.supported(program, callback, context, output.list)) return null;

        for (0..body.scope.bindings.len) |position| {
            const binding = body.scope.bindings.at(position);
            var prefix = context;

            prefix.bindings.len = position;

            if (!expression.supported(program, binding.value, prefix, output.list) and !proof.passive(program, binding.value, prefix)) return null;
        }

        for (0..next.object.fields.len) |position| {
            const field = next.object.fields.at(position);

            if (field.index == result_index) continue;

            if (field.index == index) {
                const step = program.expression(field.value).value;

                if (step != .binary or step.binary.operator != .add or !proof.integer(program, step.binary.right, 1)) return null;
                if (expression.field(program, step.binary.left, value.parameter) != index) return null;
            } else if (expression.field(program, field.value, value.parameter) != field.index) return null;
        }

        for (0..initial.object.fields.len) |position| {
            const field = initial.object.fields.at(position);

            if (field.index != result_index and !proof.passive(program, field.value, .{})) return null;
        }

        if (!proof.evaluation(program, value.initial) or !proof.evaluation(program, body.scope.result)) return null;

        return try File.emit(self, source, callback, output.list, context);
    }
    const Proof = struct {
        pub fn member(program: ir.Program, id: ir.ExprId, index: u32) ?ir.ExprId {
            const object = program.expression(id).value.object;

            for (0..object.fields.len) |position| {
                const field = object.fields.at(position);

                if (field.index == index) return field.value;
            }

            return null;
        }
        pub fn integer(program: ir.Program, id: ir.ExprId, expected: u64) bool {
            const value = program.expression(id).value;

            return value == .integer and value.integer == expected;
        }
        pub fn passive(program: ir.Program, id: ir.ExprId, context: expression.Context) bool {
            const value = program.expression(context.resolve(program, id)).value;

            return switch (value) {
                .reference, .integer, .negative_integer, .float, .boolean, .unit, .none, .string, .enum_value, .error_value => true,
                .field, .tuple_field => |field| passive(program, field.target, context),
                .tuple => |items| result: {
                    for (items) |item| if (!passive(program, item, context)) break :result false;

                    break :result true;
                },
                else => false,
            };
        }

        pub fn evaluation(program: ir.Program, id: ir.ExprId) bool {
            const object = program.expression(id).value.object;

            if (object.evaluation.len != object.fields.len) return false;

            for (object.evaluation, 0..) |evaluated, index| {
                for (object.evaluation[0..index]) |previous| if (previous == evaluated) return false;

                var matched = false;

                for (0..object.fields.len) |position| {
                    if (object.fields.at(position).value == evaluated) {
                        matched = true;

                        break;
                    }
                }

                if (!matched) return false;
            }

            return true;
        }
    };
};
