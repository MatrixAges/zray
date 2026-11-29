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
const recursive_scratch_bytes = 1024;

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

pub fn iteration(self: *Iteration, scope: ir.ScopeRow) Error!node.ExpressionId {
    if (!@import("genz_options").generated_analysis) return @import("../iteration_value/scope_seed.zig").lower(self, scope);

    const lowering = self.lowering;
    var scratch = std.heap.ArenaAllocator.init(lowering.workspace);
    var buffer: [recursive_scratch_bytes]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const temporary = memory.allocator();
    const before = self.symbols.checkpoint();

    try locals(self, temporary, scope.bindings.symbols);

    defer self.symbols.restore(before);

    return run(self.lowering, temporary, scope, false, null, true);
}

fn locals(self: *Iteration, temporary: std.mem.Allocator, symbols: []const ?u32) Error!void {
    if (symbols.len == 0) return;

    const locals_entry = @import("generated_iteration_scope_locals");
    const Input = std.meta.Child(locals_entry.Input);
    const lowering = self.lowering;
    const index = self.symbols.view(std.meta.Child(@FieldType(Input, "index")));

    const input: Input = .{
        .symbols = symbols,
        .symbol_types = lowering.program.symbols.types,
        .type_kinds = lowering.program.types.kinds,
        .layouts = zx.columns.slice(@FieldType(Input, "layouts"), lowering.layout_types),
        .inline_lists = self.inline_lists,
        .index = &index,
    };

    const keys = locals_entry.executeIn(temporary, &input) catch |err| return @import("../construction/publication.zig").failure(err);

    comptime std.debug.assert(@typeInfo(ir.SymbolId).@"enum".tag_type == u32);

    const entered = @as([*]const ir.SymbolId, @ptrCast(keys.ptr))[0..keys.len];

    return self.symbols.addMany(lowering.allocator, entered);
}

pub fn consumeScopeResult(handle: *anyopaque, symbol: u32, value: u32, result: u32, layout: bool) Error!?u32 {
    const lowering = evaluation.borrow(handle);
    const consumed = try @import("../iteration_consumer.zig").lower(lowering, @fromBackingInt(symbol), @fromBackingInt(value), @fromBackingInt(result), layout);

    return if (consumed) |id| @backingInt(id) else null;
}
