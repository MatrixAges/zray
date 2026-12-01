const std = @import("std");
const AstWriterStorage = @import("../construction/publication.zig").Writer;
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Context = @import("root.zig");
const Lower = @import("../lower.zig");
const aggregate = @import("../aggregate.zig");
const generated = @import("genz_options").generated_analysis;

const ArgumentHost = struct {
    context: *Context,
    store_0: *Binding,
    view: std.meta.Child(Binding) = undefined,
    const Entry = @import("generated_lower_iteration_call");
    const Binding = std.meta.Child(@FieldType(Entry.zx_pending, "store_0"));

    pub fn commit(self: *ArgumentHost, pending: anytype) Lower.Error!void {
        const next = pending.store_0 orelse return;
        const context = self.context;
        const body = context.active_body.?;

        if (next.read) {
            self.view = next.*;
            self.view.parts = body.parts.items;
            self.view.last = body.last;
            self.store_0.* = &self.view;

            return;
        }

        const unpackSpan = @import("../construction/publication.zig").unpackSpan;

        try body.append(unpackSpan(next.parts[0]));
        try body.append(unpackSpan(next.last));
        try install(context, @fromBackingInt(next.operand), @fromBackingInt(next.value));

        self.store_0.* = next;
    }
};

pub fn lower(self: *Context, id: ir.ExprId, row: ir.ExpressionRow, value_call: bool) Lower.Error!node.ExpressionId {
    const lowering = self.lowering;
    const previous = self.argument;
    const previous_binding = self.argument_binding;
    const previous_body = self.active_body;
    var body: Context.Statements = if (generated) lowering.builder.statementSequence(lowering.workspace) else .empty;
    self.argument_binding = null;
    self.active_body = &body;

    defer {
        if (self.argument_binding) |binding| binding.restore();

        self.argument = previous;
        self.argument_binding = previous_binding;
        self.active_body = previous_body;
    }

    defer if (generated) body.deinit();

    if (!generated) {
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
        const converted = try @import("conversion.zig").convert(self, row.type_id, result, false);

        return aggregate.finish(lowering, &body, converted);
    }

    const entry = @import("generated_lower_iteration_call");
    const ast_writer = AstWriterStorage.init(lowering);
    const writer = ast_writer.bind();
    const Input = std.meta.Child(entry.Input);
    const expressions = zx.columns.borrow(std.meta.Child(@FieldType(Input, "expressions")), @as(*const ir.ExpressionTable, &lowering.program.expressions));
    const Borrow = std.meta.Child(@FieldType(Input, "borrow"));
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Borrow, "types")), lowering.program.types);

    const input: Input = .{
        .borrow = &.{ .types = &types, .layouts = zx.columns.slice(@FieldType(Borrow, "layouts"), lowering.layout_types) },
        .frame = @ptrCast(lowering),
        .writer = @ptrCast(&writer),
        .call_id = @backingInt(id),
        .expressions = &expressions,
        .value_call = value_call,
    };

    var scratch = std.heap.ArenaAllocator.init(lowering.workspace);
    var buffer: [512]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    var slot: ArgumentHost.Binding = &std.mem.zeroes(std.meta.Child(ArgumentHost.Binding));
    var host: ArgumentHost = .{ .context = self, .store_0 = &slot };

    const lowered = entry.executeIn(memory.allocator(), &input, &host) catch |err|
        return @import("../construction/publication.zig").failure(err);

    return @fromBackingInt(lowered);
}

fn install(context: *Context, argument: ir.ExprId, value: node.ExpressionId) Lower.Error!void {
    const self = context.lowering;

    context.argument = .{ .id = argument, .value = value };
    context.argument_binding = try self.cache.bind(self.allocator, argument, value);
}
