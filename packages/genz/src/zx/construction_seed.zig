const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../node.zig");
const Self = @import("lower.zig");

pub fn construct(self: *Self, type_id: ir.TypeId, value: node.ExpressionId) Self.Error!node.ExpressionId {
    const selected = @import("state_value/root.zig").selected(self, type_id);
    const referenced = proven(self, type_id, value, selected);
    const layout = try self.layoutExpr(type_id);
    const prepared = if (selected) try @import("state_value/origin_seed.zig").tuple(self, type_id, value) else value;
    const result = try self.cast(layout, prepared);
    var body: std.ArrayList(node.Statement) = .empty;

    if (referenced) {
        const name = try self.fresh("state_reference");
        const slot = try self.builder.identifier(name);

        try self.reference_storage.append(self.allocator, .{ .variable = .{
            .name = name,
            .type_expr = layout,
            .value = try self.builder.expression(.undefined_value),
        } });

        try body.append(self.allocator, .{ .assignment = .{ .target = slot, .value = result } });

        return @import("aggregate.zig").finish(self, &body, try self.builder.expression(.{ .address_of = slot }));
    }

    if (selected) return result;

    const pointer = try @import("aggregate.zig").bind(self, &body, try self.call(try self.field(try self.builder.identifier("allocator"), "create"), &.{layout}, true));

    try body.append(self.allocator, .{ .assignment = .{ .target = try self.builder.expression(.{ .dereference = pointer }), .value = result } });

    return @import("aggregate.zig").finish(self, &body, try self.cast(try self.typeExpr(type_id), pointer));
}

fn proven(self: *const Self, type_id: ir.TypeId, value: node.ExpressionId, selected: bool) bool {
    if (self.state_plan.referenced(type_id)) return true;
    if (selected or self.builder.nodes.get(value) != .object) return false;
    if (self.iteration_value != null or self.loop_fields != null) return false;

    const program = self.program;
    const expressions = program.expressions;
    const target = @backingInt(type_id);

    if (program.contracts.kinds.len != 0) return false;

    // Each site gets one slot in this activation. Loops and workers can reuse a site
    // while retaining an earlier result, so leave those frames on the ordinary path.
    if (expressions.iteration_initials.len != 0 or expressions.transform_kinds.len != 0) return false;

    const projected = for (expressions.projection_targets) |source| {
        if (expressions.types[source] == target) break true;
    } else false;

    if (!projected) for (expressions.call_arguments) |argument| {
        if (expressions.types[argument] == target) break;
    } else return false;

    var single = false;

    for (expressions.kinds, expressions.types) |kind, id| {
        if (id != target or kind != .Object) continue;
        if (single) return false;

        single = true;
    }

    const function = if (self.self_function) |id| @backingInt(id) else program.functions.count();

    return single and localUses(program, type_id, expressions, program.stores, program.output_type, function);
}

fn localUses(program: ir.Program, type_id: ir.TypeId, expressions: ir.ExpressionTable, stores: ir.StoreTable, output: ir.TypeId, function: usize) bool {
    if (expressions.task_bodies.len != 0 or expressions.parallel_first.len != 0) return false;
    if (contains(program, output, type_id)) return false;

    for (stores.types, stores.writable) |stored, writable| {
        if (writable and contains(program, @fromBackingInt(stored), type_id)) return false;
    }

    // A collection insertion can publish the record into a longer-lived backing buffer.
    for ([_][]const u32{ expressions.collection_arguments, expressions.update_values }) |operands| {
        for (operands) |operand| {
            if (contains(program, @fromBackingInt(expressions.types[operand]), type_id)) return false;
        }
    }

    // A synchronous ZX call can inspect the record's fields before this slot dies.
    // A native call needs its own lifetime contract to borrow the record's address.
    for (expressions.call_functions, expressions.call_arguments) |index, argument| {
        if (!contains(program, @fromBackingInt(expressions.types[argument]), type_id)) continue;
        if (index >= function or program.functions.native_modules[index] != null) return false;

        const callee = program.functions.at(index);

        if (callee.contracts.kinds.len != 0) return false;
        if (!localUses(program, type_id, callee.expressions, callee.stores, callee.output_type, index)) return false;
    }

    return true;
}

fn contains(program: ir.Program, id: ir.TypeId, target: ir.TypeId) bool {
    if (id == target) return true;

    switch (program.typeOf(id)) {
        .optional, .list => |child| return contains(program, child, target),
        .object => |fields| {
            for (0..fields.len) |index| {
                if (contains(program, fields.at(index).type_id, target)) return true;
            }
        },
        .tuple => |items| {
            for (0..items.len) |index| {
                if (contains(program, items.at(index), target)) return true;
            }
        },
        .task => |task| return contains(program, task.result, target),
        else => {},
    }

    return false;
}
