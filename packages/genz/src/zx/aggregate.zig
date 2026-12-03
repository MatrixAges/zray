const std = @import("std");
const zx = @import("zx");
const publication = @import("construction/publication.zig");
const AstWriterStorage = publication.Writer;
const ir = @import("zx").ir;
const node = @import("../node.zig");
const Lower = @import("lower.zig");
const Object = @FieldType(@FieldType(ir.ExpressionRow, "value"), "object");

pub fn object(self: *Lower, id: ir.ExprId, value: Object) Lower.Error!node.ExpressionId {
    return objectMode(self, id, value, false);
}

pub fn objectValue(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId {
    return objectMode(self, id, self.program.expression(id).value.object, true);
}

fn objectMode(self: *Lower, id: ir.ExprId, value: Object, layout: bool) Lower.Error!node.ExpressionId {
    const mark = self.expr_scratch.checkpoint();

    defer self.expr_scratch.rewindRetainingCapacity(mark);

    const temporary = self.expr_scratch.allocator();
    const saved = try self.cache.snapshot(temporary, value.evaluation);

    defer self.cache.restore(self.allocator, value.evaluation, saved);

    return lowerGeneratedObject(self, temporary, id, value, layout);
}

fn lowerGeneratedObject(self: *Lower, temporary: std.mem.Allocator, id: ir.ExprId, source: Object, layout_only: bool) Lower.Error!node.ExpressionId {
    const entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "ObjectUpdateExpression", "object_update_expression");
    const Input = std.meta.Child(entry.Input);
    const ast_writer = AstWriterStorage.init(self);
    const writer = ast_writer.bind();
    const allow_thread_return = self.thread_return;

    self.thread_return = false;
    defer self.thread_return = allow_thread_return;

    const input: std.meta.Child(@FieldType(Input, "source")) = .{
        .frame = @ptrCast(self),
        .writer = @ptrCast(&writer),
        .id = @backingInt(id),
        .layout_only = layout_only,
        .thread_return = allow_thread_return,
        .loop_states = if (self.loop_fields) |context| context.states else null,
        .borrowed = if (self.loop_fields) |context| context.borrowed else null,
        .projection_seed = if (self.loop_fields) |context| context.seed else null,
        .projection_layout = if (self.loop_fields) |context| context.layout else null,
        .evaluation = @ptrCast(source.evaluation),
        .cache_reads = self.cache_reads,
    };

    var request: Input = .{ .source = &input, .operands = null, .observed = null, .environment = null, .receipt = null };
    const prepared = try @import("expression_map.zig").lowerOperands(entry, self, temporary, request);
    var snapshot: @import("scope/reuse.zig").Matching = undefined;
    const Environment = std.meta.Child(@typeInfo(@FieldType(Input, "environment")).optional.child);
    const environment = @import("zx").columns.view(Environment, snapshot.view(self));

    request.observed = prepared.observed.?;
    request.environment = &environment;

    const emitted = try @import("expressions/exchange.zig").run(entry, self, temporary, &request, null);

    return @fromBackingInt(emitted.expression.?);
}

pub fn discard(self: *Lower, name: []const u8, result: node.ExpressionId) Lower.Error!node.ExpressionId {
    var body: std.ArrayList(node.Statement) = .empty;

    try body.append(self.allocator, .{ .discard = try self.builder.identifier(name) });

    return finishStored(self, try self.builder.statements(body.items), result);
}

/// The block ends at the current statement tail.
pub fn finishStored(self: *Lower, body: node.Block, result: node.ExpressionId) Lower.Error!node.ExpressionId {
    std.debug.assert(@as(usize, body.start) + body.len == self.builder.nodes.statements.tags.items.len);

    const label = try self.fresh("block");
    const tail = try self.builder.statements(&.{.{ .break_value = .{ .label = label, .value = result } }});

    return self.builder.expression(.{ .block = .{
        .label = label,
        .statements = .{ .start = body.start, .len = body.len + tail.len },
    } });
}
