const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const aggregate = @import("../aggregate.zig");
const operands = @import("../aggregate.zig").Operands;
const Route = enum { Existing, Object, Tuple, Call };

pub fn borrow(self: *Lower, body: anytype, id: ir.ExprId) Lower.Error!node.ExpressionId {
    switch (route(self, id)) {
        .Object => return object(self, body, id),
        .Tuple => {
            const expression = self.program.expression(id);
            const items = expression.value.tuple;
            const values = try self.allocator.alloc(node.ExpressionId, items.len);

            for (items, values) |item, *value| value.* = try aggregate.bind(self, body, try borrow(self, body, item));

            const layout = try @import("../types.zig").get(self, self.abi_layouts, expression.type_id);

            return bindAddress(self, body, try self.cast(layout, try self.builder.expression(.{ .tuple = values })));
        },
        .Call => {
            const invocation = self.program.expression(id).value.call;
            const argument = try borrow(self, body, invocation.argument);
            const scope = @import("../state_value/root.zig").enterBorrowed(self);

            defer scope.restore();

            const cached = try self.cache.bind(self.allocator, invocation.argument, argument);

            defer cached.restore();

            return @import("../invocation/execute.zig").Value.borrowInvocation(self, body, invocation);
        },
        .Existing => return existing(self, body, id),
    }
}

fn route(self: *const Lower, id: ir.ExprId) Route {
    const row = @backingInt(id);
    const expressions = &self.program.expressions;
    const kind = expressions.kinds[row];
    const callee = expressions.callee(row);

    if (self.cache.contains(id)) return .Existing;

    if (callee) |function| {
        const index = @backingInt(function);

        return if (self.value_functions[index] and self.constructed_outputs[index]) .Call else .Existing;
    }

    return switch (kind) {
        .Object => .Object,
        .Tuple => .Tuple,
        else => .Existing,
    };
}

fn object(self: *Lower, body: anytype, id: ir.ExprId) Lower.Error!node.ExpressionId {
    const expression = self.program.expression(id);
    const value = expression.value.object;
    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: @TypeOf(self.cache).SnapshotBuffer = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const temporary = memory.allocator();
    const saved = try self.cache.snapshot(temporary, value.evaluation);

    defer self.cache.restore(self.allocator, value.evaluation, saved);

    const counts = try temporary.alloc(u64, value.evaluation.len);
    const evaluated = try temporary.alloc(node.ExpressionId, value.evaluation.len);

    for (value.evaluation, 0..) |item, index| {
        evaluated[index] = try aggregate.bind(self, body, try borrow(self, body, item));
        counts[index] = self.cache_reads[@backingInt(item)];

        const cached = if (self.state_active)
            try @import("../state_value/conversion.zig").convert(self, body, self.program.expression(item).type_id, evaluated[index], .value)
        else
            evaluated[index];

        try self.cache.put(self.allocator, item, cached);
    }

    const field_names = self.program.typeOf(expression.type_id).object.names;
    const fields = try self.allocator.alloc(node.Field, value.fields.len);

    for (0..value.fields.len) |index| {
        const field = value.fields.at(index);

        fields[index] = .{ .name = field_names[field.index], .value = try existing(self, body, field.value) };
    }

    try operands.retire(self, body, .{
        .evaluation = value.evaluation,
        .prior = counts,
        .references = evaluated,
    });

    const object_type = try @import("../types.zig").get(self, self.abi_layouts, expression.type_id);
    const object_value = try self.builder.expression(.{ .object = .{ .type_expr = object_type, .fields = fields } });

    return bindAddress(self, body, object_value);
}

fn existing(self: *Lower, body: anytype, id: ir.ExprId) Lower.Error!node.ExpressionId {
    const value = try self.expr(id);
    const type_id = self.program.expression(id).type_id;

    if (!self.state_active or !self.state_plan.represented(self.program, type_id)) return value;

    const bound = try aggregate.bind(self, body, value);

    return @import("../state_value/conversion.zig").convert(self, body, type_id, bound, .borrow);
}

fn bindAddress(self: *Lower, body: anytype, value: node.ExpressionId) Lower.Error!node.ExpressionId {
    comptime std.debug.assert(!@import("genz_options").generated_analysis);

    const reference = try aggregate.bind(self, body, value);

    return self.builder.expression(.{ .address_of = reference });
}
