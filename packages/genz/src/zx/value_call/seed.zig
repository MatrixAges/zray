const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const aggregate = @import("../aggregate.zig");
pub const analysis = @import("analysis.zig");
pub const functions = analysis.functions;
pub const containsDescendant = analysis.containsDescendant;

pub fn expression(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId {
    if (self.plan.get(id).normalize) return self.expr(id);
    if (self.state_active and self.state_plan.represented(self.program, self.program.expression(id).type_id)) return self.expr(id);

    if (self.plan.get(id).renew) return switch (self.program.typeOf(self.program.expression(id).type_id)) {
        .object, .tuple => dereference(self, id),
        else => self.expr(id),
    };

    if (self.cache.contains(id)) return dereference(self, id);

    return switch (self.program.expression(id).value) {
        .capture => |child| @import("../capture/seed.zig").lowerValue(self, self.program.expression(id).type_id, child),
        .object => aggregate.objectValue(self, id),
        .tuple => |items| @import("../aggregate/binding_seed.zig").sequence(self, self.program.expression(id), items, true),
        .list_operation => @import("../collections_seed.zig").lower(self, id, try self.layoutExpr(self.program.expression(id).type_id), false),
        .scope => |scope| @import("../scope.zig").lowerValue(self, scope),
        .iteration => |iteration| @import("../iteration.zig").lowerValue(self, id, iteration),
        .match_expr => |selection| @import("../expressions/evaluate.zig").lowerMatch(self, selection, true),
        .conditional => |value| self.builder.expression(.{ .conditional = .{
            .condition = try self.expr(value.condition),
            .yes = try expression(self, value.yes),
            .no = try expression(self, value.no),
        } }),
        .call => |value| if (self.value_functions[@backingInt(value.function)]) invocation(self, value) else dereference(self, id),
        else => dereference(self, id),
    };
}

fn dereference(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId {
    const target = self.program.typeOf(self.program.expression(id).type_id);

    if (target != .object and target != .tuple) return self.expr(id);

    return self.builder.expression(.{ .dereference = try self.expr(id) });
}

pub fn invocation(self: *Lower, value: @FieldType(@FieldType(ir.ExpressionRow, "value"), "call")) Lower.Error!node.ExpressionId {
    var body: std.ArrayList(node.Statement) = .empty;
    const result = try lowerInvocation(self, &body, value, false, .layout);

    return aggregate.finish(self, &body, result);
}

pub fn borrowInvocation(self: *Lower, body: *std.ArrayList(node.Statement), value: @FieldType(@FieldType(ir.ExpressionRow, "value"), "call")) Lower.Error!node.ExpressionId {
    return lowerInvocation(self, body, value, true, .layout);
}

pub fn pointerInvocation(self: *Lower, value: @FieldType(@FieldType(ir.ExpressionRow, "value"), "call")) Lower.Error!node.ExpressionId {
    var body: std.ArrayList(node.Statement) = .empty;
    const result = try lowerInvocation(self, &body, value, false, .pointer);

    return aggregate.finish(self, &body, result);
}

fn lowerInvocation(self: *Lower, body: *std.ArrayList(node.Statement), value: @FieldType(@FieldType(ir.ExpressionRow, "value"), "call"), borrowed: bool, result_mode: @import("../state_value/conversion.zig").Mode) Lower.Error!node.ExpressionId {
    const function = self.program.functions.at(@backingInt(value.function));
    const can_stack = !containsDescendant(self.program, function.output_type, function.input_type);
    const shared = if (!self.state_active and can_stack and self.program.expression(value.argument).value == .object and !self.cache.contains(value.argument)) analysis.sharesAggregate(self.program, function.input_type, function.output_type) else true;

    var argument = if ((result_mode != .pointer or !shared) and !self.state_active and can_stack and self.program.expression(value.argument).value == .object and !self.cache.contains(value.argument)) temporary: {
        if (borrowed or !shared) break :temporary try @import("../invocation/execute.zig").BorrowedArgument.borrow(self, body, value.argument);

        const layout = try aggregate.bind(self, body, try aggregate.objectValue(self, value.argument));

        break :temporary try self.builder.expression(.{ .address_of = layout });
    } else try self.expr(value.argument);

    const state_callee = self.state_plan.represented(self.program, function.output_type) or self.state_plan.represented(self.program, function.input_type) or self.state_plan.inlineRows(self.program, function.input_type);
    const state_result = self.state_plan.represented(self.program, function.output_type);
    const output_kind = self.program.typeOf(function.output_type);
    const pointer_result = state_callee and !state_result and (output_kind == .object or output_kind == .tuple);
    const legacy = !borrowed and state_result and !self.state_active and !self.allows_allocation and self.state_plan.nested(self.program, function.output_type);

    if (legacy) {
        const result = try self.call(try self.functionReference(value.function), &.{ try self.builder.identifier("allocator"), argument }, true);
        const output_type = self.program.typeOf(function.output_type);
        const output = if (output_type == .object or output_type == .tuple) try self.builder.expression(.{ .dereference = result }) else result;

        return output;
    }

    if (state_callee != self.state_active) {
        argument = try aggregate.bind(self, body, argument);
        argument = try @import("../state_value/conversion.zig").convert(self, body, function.input_type, argument, if (state_callee) .value else .borrow);
    }

    if (state_callee and self.state_active) argument = try @import("../state_value/ownership.zig").clip(self, body, value.argument, argument);

    const callee = try self.requestFunction(value.function, .value);
    var result = try self.call(callee, &.{ try self.builder.identifier("allocator"), argument }, true);

    if (pointer_result) return if (result_mode == .pointer or borrowed) result else self.builder.expression(.{ .dereference = result });

    if (borrowed) {
        result = try aggregate.bind(self, body, result);

        if (state_result) return @import("../state_value/conversion.zig").convert(self, body, function.output_type, result, .borrow);

        return self.builder.expression(.{ .address_of = result });
    }

    if (state_result and !self.state_active) {
        result = try aggregate.bind(self, body, result);
        result = try @import("../state_value/conversion.zig").convert(self, body, function.output_type, result, result_mode);
    } else if (!state_result and result_mode == .pointer and (self.program.typeOf(function.output_type) == .object or self.program.typeOf(function.output_type) == .tuple)) {
        result = try aggregate.bind(self, body, result);
        result = try self.construct(function.output_type, result);
    }

    return result;
}

const FunctionMode = struct { enter: bool, bind_input: bool, value_output: bool };

pub fn functionMode(self: *const Lower) FunctionMode {
    const program = self.program;
    const represented_output = self.state_plan.represented(program, program.output_type);
    const enter = represented_output or self.state_plan.represented(program, program.input_type) or self.state_plan.inlineRows(program, program.input_type);
    const output = program.typeOf(program.output_type);
    var payload = output;

    while (payload == .optional) payload = program.typeOf(payload.optional);

    return .{
        .enter = enter,
        .bind_input = (enter or self.state_active) and !self.public_value_output,
        .value_output = payload != .native_reference and (!enter or represented_output or (output != .object and output != .tuple)),
    };
}
