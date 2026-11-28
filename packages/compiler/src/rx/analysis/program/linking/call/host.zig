const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Builder = @import("../../../program.zig").Builder;
const generated = @import("generated_rx_link_call");
const operands: []const []const u8 = &.{ "call_functions", "call_arguments", "call_store_first", "call_store_count" };

pub fn invoke(builder: *Builder, function: ir.FunctionId, argument: ir.ExprId, result_type: ir.TypeId, stores: []const u32) Builder.Error!ir.ExprId {
    if (comptime @import("rx_options").generated_graph) return publish(builder, function, argument, result_type, stores.len);

    return builder.seedExpression(.{
        .type_id = result_type,
        .span = builder.expressionSpan(argument),
        .value = .{ .call = .{ .function = function, .argument = argument, .stores = stores } },
    });
}

pub fn prepare(builder: *Builder, count: usize) std.mem.Allocator.Error![]u32 {
    const storage = &builder.expressions;

    try storage.reserveHeaders(builder.allocator, 1);
    try storage.reserveColumns(builder.allocator, operands, 1);
    try storage.reserveColumns(builder.allocator, &.{"call_stores"}, count);

    return storage.call_stores.unusedCapacitySlice()[0..count];
}

pub fn publish(builder: *Builder, function: ir.FunctionId, argument: ir.ExprId, result_type: ir.TypeId, store_count: usize) Builder.Error!ir.ExprId {
    const storage = &builder.expressions;
    const id: ir.ExprId = @fromBackingInt(@as(u32, @intCast(storage.count())));
    const span = builder.expressionSpan(argument);
    const kind: std.meta.Elem(@FieldType(ir.ExpressionTable, "kinds")) = .Call;
    const Input = std.meta.Child(generated.Input);
    var arena = std.heap.ArenaAllocator.init(builder.allocator);

    defer arena.deinit();

    var bytes: [512]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&bytes, arena.allocator());

    const input: Input = .{
        .row = &.{
            .metadata = &.{ .type_id = @backingInt(result_type), .span_start = span.start, .span_end = span.end },
            .kind = @backingInt(kind),
            .payload = @intCast(storage.call_functions.items.len),
        },
        .operands = &.{
            .function_id = @backingInt(function),
            .argument = @backingInt(argument),
            .stores = &.{
                .first = @intCast(storage.call_stores.items.len),
                .count = store_count,
            },
        },
    };

    const output = zx.columns.invoke(generated.executeValue, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
        error.IndexOutOfBounds, error.IntegerOverflow => return error.InvalidModule,
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    storage.call_functions.appendAssumeCapacity(output.operands.function_id);
    storage.call_arguments.appendAssumeCapacity(output.operands.argument);
    storage.call_store_first.appendAssumeCapacity(output.operands.stores.first);
    storage.call_store_count.appendAssumeCapacity(output.operands.stores.count);
    storage.call_stores.items.len += output.operands.stores.count;

    const row = output.row;

    _ = storage.appendHeader(@fromBackingInt(@intCast(row.kind)), row.payload, @fromBackingInt(row.type_id), .{
        .start = @intCast(row.start),
        .end = @intCast(row.end),
    });

    return id;
}

pub const Loop = struct {
    initial: ir.ExprId,
    span: zx.Span,
    state_type: ir.TypeId,
    condition_parameter: ir.SymbolId,
    condition_reference: ir.ExprId,
    step: ir.SymbolId,
    step_reference: ir.ExprId,
    condition: ir.ExprId = undefined,
    pub fn open(builder: *Builder, initial: ir.ExprId, condition_name: []const u8) Builder.Error!Loop {
        const span = builder.expressionSpan(initial);
        const state_type = builder.expressionType(initial);
        const condition = try parameter(builder, condition_name, state_type, span);
        const step = try parameter(builder, "$loop_state", state_type, span);

        return .{
            .initial = initial,
            .span = span,
            .state_type = state_type,
            .condition_parameter = condition.symbol,
            .condition_reference = condition.reference,
            .step = step.symbol,
            .step_reference = step.reference,
        };
    }

    pub fn readField(self: *Loop, builder: *Builder, field: u32) Builder.Error!void {
        self.condition = try builder.seedExpression(.{
            .type_id = @import("frontend").types.scalarId(.bool),
            .span = self.span,
            .value = .{ .field = .{ .target = self.condition_reference, .index = field } },
        });
    }

    pub fn readPredicate(self: *Loop, builder: *Builder, predicate: *const ir.Program) Builder.Error!void {
        self.condition = try inlineCondition(builder, predicate, self.condition_parameter);
    }

    pub fn finish(self: *const Loop, builder: *Builder, function: ir.FunctionId, stores: []const u32) Builder.Error!ir.ExprId {
        const span = self.span;
        const state_type = self.state_type;

        try builder.expressions.reserveHeaders(builder.allocator, 1);

        const updated = try invoke(builder, function, self.step_reference, state_type, stores);
        const next = try builder.symbol("$loop_state", state_type, span);
        const result = try reference(builder, next, state_type, span);
        const bindings = try builder.allocator.dupe(ir.ScopeBinding, &.{.{ .symbol = next, .value = updated }});
        const body = try builder.seedExpression(.{ .type_id = state_type, .span = span, .value = .{ .scope = .{ .bindings = bindings, .result = result } } });

        return builder.seedExpression(.{
            .type_id = state_type,
            .span = span,
            .value = .{ .iteration = .{
                .initial = self.initial,
                .condition_parameter = self.condition_parameter,
                .parameter = self.step,
                .condition = self.condition,
                .body = body,
                .postcondition = false,
            } },
        });
    }
};

fn inlineCondition(builder: *Builder, predicate: *const ir.Program, symbol: ir.SymbolId) Builder.Error!ir.ExprId {
    const previous = builder.bindings;
    var active = [_]ir.SymbolId{symbol};

    builder.bindings = @TypeOf(builder.bindings).initBuffer(&active);
    builder.bindings.items.len = active.len;
    defer builder.bindings = previous;

    return @import("../host.zig").inlineValue(builder, predicate.*, false);
}

fn parameter(builder: *Builder, name: []const u8, state_type: ir.TypeId, span: zx.Span) Builder.Error!struct { symbol: ir.SymbolId, reference: ir.ExprId } {
    const symbol = try builder.symbol(name, state_type, span);

    builder.symbols.ownership.items[@backingInt(symbol)] = .Borrowed;

    return .{ .symbol = symbol, .reference = try reference(builder, symbol, state_type, span) };
}

fn reference(builder: *Builder, symbol: ir.SymbolId, state_type: ir.TypeId, span: zx.Span) Builder.Error!ir.ExprId {
    return builder.seedExpression(.{ .type_id = state_type, .span = span, .value = .{ .reference = symbol } });
}
