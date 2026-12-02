const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Context = @import("root.zig");
const Lower = @import("../lower.zig");
const aggregate = @import("../aggregate.zig");

pub fn lower(self: *Context, id: ir.ExprId, row: ir.ExpressionRow, value_call: bool) Lower.Error!node.ExpressionId {
    const lowering = self.lowering;
    const previous = self.argument;
    const previous_binding = self.argument_binding;
    self.argument_binding = null;

    defer {
        if (self.argument_binding) |binding| binding.restore();

        self.argument = previous;
        self.argument_binding = previous_binding;
    }

    var body: Context.Statements = .empty;
    const operand = row.value.call.argument;
    const operand_type = lowering.program.expressions.types[@backingInt(operand)];
    const value = try lowering.expr(operand);
    const bound = try aggregate.bind(lowering, &body, value);
    const borrowed = try @import("borrow_seed.zig").lower(self, &body, @fromBackingInt(operand_type), bound);

    try install(self, operand, borrowed);

    const invocation = if (value_call)
        try @import("../invocation/execute.zig").Value.invocation(lowering, row.value.call)
    else
        try lowering.regular(id);

    const result = try aggregate.bind(lowering, &body, invocation);
    const converted = try @import("conversion_seed.zig").convert(self, row.type_id, result, false);

    return aggregate.finish(lowering, &body, converted);
}

fn install(context: *Context, argument: ir.ExprId, value: node.ExpressionId) Lower.Error!void {
    const self = context.lowering;

    context.argument = .{ .id = argument, .value = value };
    context.argument_binding = try self.cache.bind(self.allocator, argument, value);
}
