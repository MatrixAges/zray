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

        try body.append(@import("../construction/publication.zig").unpackSpan(next.span));

        try install(
            context,
            body,
            @fromBackingInt(next.operand),
            @fromBackingInt(next.operand_type),
            @fromBackingInt(next.value),
        );

        self.store_0.* = next;
    }
};

pub fn lower(self: *Context, id: ir.ExprId, row: ir.ExpressionRow, value_call: bool) Lower.Error!node.ExpressionId {
    const lowering = self.lowering;
    const operand = row.value.call.argument;
    const operand_type = lowering.program.expressions.types[@backingInt(operand)];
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
        const value = try lowering.expr(operand);
        const bound = try aggregate.bind(lowering, &body, value);

        try install(self, &body, operand, @fromBackingInt(operand_type), bound);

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

    const input: std.meta.Child(entry.Input) = .{
        .frame = @ptrCast(lowering),
        .writer = @ptrCast(&writer),
        .call_id = @backingInt(id),
        .operand = @backingInt(operand),
        .operand_type = operand_type,
        .result_type = @backingInt(row.type_id),
        .value_call = value_call,
    };

    var scratch = std.heap.ArenaAllocator.init(lowering.workspace);
    var buffer: [512]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    var slot: ArgumentHost.Binding = &.{ .operand = 0, .operand_type = 0, .value = 0, .span = 0, .read = false, .parts = &.{}, .last = 0 };
    var host: ArgumentHost = .{ .context = self, .store_0 = &slot };

    const lowered = entry.executeIn(memory.allocator(), &input, &host) catch |err|
        return @import("../construction/publication.zig").failure(err);

    return @fromBackingInt(lowered);
}

fn install(context: *Context, body: *Context.Statements, argument: ir.ExprId, type_id: ir.TypeId, value: node.ExpressionId) Lower.Error!void {
    const self = context.lowering;
    const input = try borrowArgument(context, body, type_id, value);

    context.argument = .{ .id = argument, .value = input };
    context.argument_binding = try self.cache.bind(self.allocator, argument, input);
}

fn borrowArgument(self: *Context, body: *Context.Statements, id: ir.TypeId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
    if (!@import("genz_options").generated_analysis) return @import("borrow_seed.zig").lower(self, body, id, value);

    const lowering = self.lowering;
    const root_layout = try lowering.layoutExpr(id);
    const preparation = @import("generated_prepare_iteration_borrow");
    const Prepare = std.meta.Child(preparation.Input);
    const Input = std.meta.Child(@FieldType(Prepare, "source"));
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), lowering.program.types);

    const request: Input = .{
        .types = &types,
        .layouts = zx.columns.slice(@FieldType(Input, "layouts"), lowering.layout_types),
        .root = @backingInt(id),
    };

    var scratch = std.heap.ArenaAllocator.init(lowering.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var buffered = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const temporary = buffered.allocator();

    const prepare: Prepare = .{
        .source = &request,
        .root = @backingInt(root_layout),
        .frame = @ptrCast(lowering),
    };

    const prepared = prepared: {
        var resources: Context.Resources = undefined;

        resources.push(self);
        defer resources.pop();

        break :prepared (preparation.executeIn(temporary, &prepare) catch |err|
            return @import("../construction/publication.zig").failure(err)) orelse return value;
    };

    const emitter = @import("generated_iteration_borrow_emit");
    const Call = std.meta.Child(emitter.Input);
    const EmitInput = std.meta.Child(@FieldType(Call, "request"));

    const input: EmitInput = .{
        .plan = zx.columns.pointer(@FieldType(EmitInput, "plan"), prepared.plan),
        .layouts = prepared.layouts,
        .value = @backingInt(value),
        .expression_base = @intCast(lowering.builder.nodes.expressions.tags.items.len),
        .field_base = @intCast(lowering.builder.nodes.field_columns.count()),
        .serial = lowering.serial,
    };

    const ast_writer = AstWriterStorage.init(lowering);
    const writer = ast_writer.bind();

    const call: Call = .{
        .frame = @ptrCast(lowering),
        .writer = @ptrCast(&writer),
        .request = &input,
    };

    const published = emitter.executeIn(buffered.allocator(), &call) catch |err|
        return @import("../construction/publication.zig").failure(err);

    const unpackSpan = @import("../construction/publication.zig").unpackSpan;

    try body.append(unpackSpan(published.span));

    return @fromBackingInt(published.root);
}
