const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const publication = @import("../construction/publication.zig");
const Ast = @import("execution_abi").layouts.@"zig:ast_rows";
const StateConversion = Ast.StateConversion;
const Lower = @import("../lower.zig");
const evaluation = @import("../expressions/evaluate.zig");
const generated = @import("genz_options").generated_analysis;
const Error = Lower.Error;

pub fn borrow(self: *Lower, body: anytype, id: ir.ExprId) Error!node.ExpressionId {
    if (comptime !generated) return @import("argument_seed.zig").borrow(self, body, id);

    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [512]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const output = try lowerBorrowedOperand(memory.allocator(), @ptrCast(self), @backingInt(id), .Auto, null);

    for (output.parts) |span| try body.append(publication.unpackSpan(span));
    try body.append(publication.unpackSpan(output.last));

    return @fromBackingInt(output.root);
}

pub fn lowerBorrowedOperand(allocator: std.mem.Allocator, writer: *anyopaque, id: u32, mode: Ast.BorrowedOperandMode, bound: ?u32) Error!*const StateConversion {
    switch (mode) {
        .Auto => {},
        .Object => return @import("argument_object.zig").materializeBorrowedObject(allocator, writer, id),
        .BindCall => return emitBorrowedCall(allocator, writer, id, bound.?),
    }

    const self = evaluation.borrow(writer);
    const entry = @import("generated_materialize_borrowed_argument");
    const Input = std.meta.Child(entry.Input);
    const Routing = std.meta.Child(@FieldType(Input, "route"));
    const row = id;
    const expressions = &self.program.expressions;
    const callee = expressions.callee(row);

    const cache: std.meta.Child(@FieldType(Routing, "cache")) = .{
        .count = self.cache.state.count,
        .metadata = self.cache.state.metadata.items,
        .keys = self.cache.state.keys.items,
        .key = row,
    };

    const route: Routing = .{
        .cache = &cache,
        .kind = zx.columns.view(@FieldType(Routing, "kind"), expressions.kinds[row]),
        .callee = if (callee) |function| @backingInt(function) else null,
        .value_functions = self.value_functions,
        .constructed_outputs = self.constructed_outputs,
    };

    const operand: ?u32 = if (expressions.kinds[row] == .Call)
        @backingInt(self.program.expression(@fromBackingInt(id)).value.call.argument)

    else
        null;

    const items: []const u32 = if (expressions.kinds[row] == .Tuple)
        @ptrCast(self.program.expression(@fromBackingInt(id)).value.tuple)

    else
        &.{};

    const input: Input = .{
        .lowering = @ptrCast(self),
        .writer = @ptrCast(self),
        .route = &route,
        .id = row,
        .type_id = expressions.types[row],
        .operand = operand,
        .items = items,
        .state_active = self.state_active,
        .queries = zx.columns.slice(@FieldType(Input, "queries"), self.state_plan.queries),
    };

    const output = entry.executeIn(allocator, &input) catch |err| return publication.failure(err);
    const result = try allocator.create(StateConversion);

    result.* = .{ .root = output.root, .parts = output.parts, .last = output.last };

    return result;
}

fn emitBorrowedCall(allocator: std.mem.Allocator, writer: *anyopaque, id: u32, value: u32) Error!*const StateConversion {
    const self = evaluation.borrow(writer);
    const invocation = self.program.expression(@fromBackingInt(id)).value.call;
    const scope = @import("../state_value/root.zig").enterBorrowed(self);

    defer scope.restore();

    const cached = try self.cache.bind(self.allocator, invocation.argument, @fromBackingInt(value));

    defer cached.restore();

    return @import("../invocation/execute.zig").borrowed(allocator, self, invocation);
}
