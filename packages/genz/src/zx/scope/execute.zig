const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const Iteration = @import("../iteration_value/root.zig");
const reuse = @import("reuse.zig");
const evaluation = @import("../expressions/evaluate.zig");
const entry = @import("generated_lower_scope_bindings");
const Error = Lower.Error;
const inline_span_count = 32;
const inline_preparation_words = 4;

const Host = struct {
    lowering: *Lower,
    pub fn commit(self: Host, pending: anytype) Error!void {
        const reused = pending.store_0 orelse return;
        self.lowering.used[reused.id] = true;
    }
};

fn run(lowering: *Lower, temporary: std.mem.Allocator, scope: ir.ScopeRow, layout: bool, aliases: ?*const reuse, comptime iteration_mode: bool) Error!node.ExpressionId {
    const Input = std.meta.Child(entry.Input);
    const Selection = std.meta.Child(@FieldType(Input, "selection"));
    const expressions = &lowering.program.expressions;
    const stack = lowering.stack_symbols.current();
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), lowering.program.types);

    const selection: Selection = .{
        .symbols = scope.bindings.symbols,
        .values = scope.bindings.values,
        .kinds = zx.columns.slice(@FieldType(Selection, "kinds"), expressions.kinds),
        .types = expressions.types,
        .type_kinds = lowering.program.types.kinds,
        .used = lowering.used,
        .stack_keys = stack.keys.items,
        .stack_buckets = stack.buckets.items,
        .changes = if (aliases) |active| active.state.changes else &.{},
        .iteration = iteration_mode,
    };

    const input: Input = .{
        .frame = @ptrCast(lowering),
        .writer = @ptrCast(lowering),
        .result = @backingInt(scope.result),
        .layout = layout,
        .selection = &selection,
        .candidates = if (aliases) |active| zx.columns.pointer(std.meta.Child(@FieldType(Input, "candidates")), active.state.candidates) else null,
        .variables = if (aliases) |active| active.variables else &.{},
        .types = &types,
        .names = lowering.names,
        .symbol_types = lowering.program.symbols.types,
        .loop_fields = if (lowering.loop_fields) |fields| &.{
            .symbols = fields.symbols,
            .layout = @backingInt(fields.layout),
        } else null,
    };

    const output = entry.executeIn(temporary, &input, Host{ .lowering = lowering }) catch |err| return @import("../construction/publication.zig").failure(err);

    return @fromBackingInt(output);
}

pub fn regular(lowering: *Lower, temporary: std.mem.Allocator, scope: ir.ScopeRow, layout: bool, aliases: ?*const reuse) Error!node.ExpressionId {
    var inline_spans: [inline_span_count + inline_preparation_words]u64 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(std.mem.sliceAsBytes(&inline_spans), temporary);

    return run(lowering, memory.allocator(), scope, layout, aliases, false);
}

pub fn iteration(context: *Iteration, allocator: std.mem.Allocator, scope: ir.ScopeRow) Error!node.ExpressionId {
    return run(context.lowering, allocator, scope, false, null, true);
}

pub fn consumeScopeResult(handle: *anyopaque, symbol: u32, value: u32, result: u32, layout: bool) Error!?u32 {
    const lowering = evaluation.borrow(handle);
    const consumed = try @import("../iteration_consumer.zig").lower(lowering, @fromBackingInt(symbol), @fromBackingInt(value), @fromBackingInt(result), layout);

    return if (consumed) |id| @backingInt(id) else null;
}

const Prepared = @import("execution_abi").layouts.@"zig:ast_rows".PreparedBinding;

pub fn prepareScopeBinding(allocator: std.mem.Allocator, writer: *anyopaque, symbol: ?u32, value: u32, type_id: u32) Error!?*const Prepared {
    const lowering = evaluation.borrow(writer);
    const key = symbol orelse return null;
    var body = lowering.builder.statementSequence(allocator);
    const borrowed = (try @import("../value_call/locals.zig").optionalCall(lowering, &body, @fromBackingInt(key), @fromBackingInt(value), @fromBackingInt(type_id))) orelse return null;
    const prepared = try allocator.create(Prepared);
    prepared.* = .{ .value = @backingInt(borrowed), .parts = body.parts.items, .last = body.last };

    return prepared;
}
