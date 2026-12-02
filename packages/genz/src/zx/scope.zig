const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../node.zig");
const Lower = @import("lower.zig");
const schedule = @import("scope/schedule_seed.zig");
const generated = @import("genz_options").generated_analysis;

pub fn lower(self: *Lower, scope: ir.ScopeRow) Lower.Error!node.ExpressionId {
    return lowerMode(self, scope, false);
}

pub fn lowerValue(self: *Lower, scope: ir.ScopeRow) Lower.Error!node.ExpressionId {
    return lowerMode(self, scope, true);
}

fn lowerMode(self: *Lower, scope: ir.ScopeRow, layout: bool) Lower.Error!node.ExpressionId {
    const values = @import("invocation/execute.zig").Value;
    const locals = try @import("value_call/locals.zig").scope(self, scope, layout);

    defer locals.release(self);

    if (generated) {
        var scratch = std.heap.ArenaAllocator.init(self.workspace);

        defer scratch.deinit();

        return GeneratedScope.regular(self, scratch.allocator(), scope, layout);
    }

    const plan = schedule.result(self, scope);

    const consumed = if (plan.candidate) |last|
        try @import("iteration_consumer.zig").lower(self, last.symbol, last.value, scope.result, layout)
    else
        null;

    const result = consumed orelse if (layout) try values.expression(self, scope.result) else try self.expr(scope.result);
    var inline_spans: [64]u32 = undefined;
    const count = if (consumed != null) plan.consumed_count else plan.count;

    const spans = if (count <= inline_spans.len / 2)
        inline_spans[0 .. count * 2]

    else
        try self.workspace.alloc(u32, std.math.mul(usize, count, 2) catch return error.OutOfMemory);

    defer if (spans.len > inline_spans.len) self.workspace.free(spans);

    const starts = spans[0..count];
    const counts = spans[count..];
    var output: std.ArrayList(node.Statement) = .empty;

    defer output.deinit(self.allocator);

    var offset = count;

    while (offset != 0) {
        output.clearRetainingCapacity();

        offset -= 1;
        const span = try lowerBinding(self, &output, schedule.seedNext(self, scope, offset), plan.type_id);

        starts[offset] = span.start;
        counts[offset] = span.len;
    }

    const body = try @import("../node/blocks.zig").tail(self.allocator, self.builder.nodes, starts, counts);

    return @import("aggregate.zig").finishStored(self, body, result, null);
}

fn lowerBinding(self: *Lower, output: *std.ArrayList(node.Statement), binding: schedule.Binding, result_type: ir.TypeId) Lower.Error!node.Block {
    return switch (binding.action) {
        .Skip => .{},
        .Task => @import("tasks/root_seed.zig").bindBlock(self, self.names[@backingInt(binding.symbol.?)], binding.value, false),
        .Discard, .Value, .Ordinary => publishBinding(self, output, binding, result_type),
    };
}

fn publishBinding(self: *Lower, output: *std.ArrayList(node.Statement), binding: schedule.Binding, result_type: ir.TypeId) Lower.Error!node.Block {
    const borrowed = if (binding.symbol) |symbol| try @import("value_call/locals.zig").optionalCall(self, output, symbol, binding.value, result_type) else null;

    const value = borrowed orelse switch (binding.action) {
        .Discard => try @import("iteration.zig").discard(self, binding.value),
        .Value => try @import("invocation/execute.zig").Value.expression(self, binding.value),
        .Ordinary => try self.expr(binding.value),
        else => unreachable,
    };

    return @import("binding/seed.zig").publish(self, output, .{
        .symbol = binding.symbol,
        .value = value,
        .by_value = binding.action == .Value,
        .scope = true,
    });
}

pub const GeneratedScope = struct {
    const AstWriterStorage = @import("construction/publication.zig").Writer;
    const zx = @import("zx");
    const Iteration = @import("iteration_value/root.zig");
    const reuse = @import("scope/reuse.zig");
    const entry = @import("generated_lower_scope_bindings");
    const Error = Lower.Error;
    const inline_span_count = 32;
    const inline_preparation_words = 4;
    const recursive_scratch_bytes = 1024;

    fn run(lowering: *Lower, temporary: std.mem.Allocator, scope: ir.ScopeRow, layout: bool, context: ?*Iteration) Error!node.ExpressionId {
        const Input = std.meta.Child(entry.Input);
        const Selection = std.meta.Child(@FieldType(Input, "selection"));
        const IterationLocals = std.meta.Child(std.meta.Child(@FieldType(Input, "iteration_locals")));
        const expressions: *const ir.ExpressionTable = &lowering.program.expressions;
        const stack = lowering.stack_symbols.current();
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), lowering.program.types);
        var matching: reuse.Matching = undefined;

        const selection: Selection = .{
            .symbols = scope.bindings.symbols,
            .values = scope.bindings.values,
            .used = lowering.used,
            .stack_keys = stack.keys.items,
            .stack_buckets = stack.buckets.items,
        };

        const ast_writer = AstWriterStorage.init(lowering);
        const writer = ast_writer.bind();
        const environment = if (context == null) matching.view(lowering) else undefined;
        const Bindings = std.meta.Child(@typeInfo(@FieldType(Input, "bindings")).optional.child);
        var bindings: Bindings = undefined;

        var input: Input = .{
            .expressions = zx.columns.pointer(@FieldType(Input, "expressions"), expressions),
            .frame = @ptrCast(lowering),
            .writer = @ptrCast(&writer),
            .result = @backingInt(scope.result),
            .layout = layout,
            .selection = &selection,
            .matching = if (context == null) zx.columns.pointer(std.meta.Child(@FieldType(Input, "matching")), &environment) else null,
            .iteration_locals = if (context) |active| &.{
                .layouts = zx.columns.slice(@FieldType(IterationLocals, "layouts"), lowering.layout_types),
                .inline_lists = active.inline_lists,
                .index = &active.symbols.view(std.meta.Child(@FieldType(IterationLocals, "index"))),
            } else null,
            .types = &types,
            .names = lowering.names,
            .symbol_types = lowering.program.symbols.types,
            .loop_fields = if (lowering.loop_fields) |fields| &.{
                .symbols = fields.symbols,
                .layout = fields.layout,
            } else null,
            .bindings = null,
            .cursor = null,
            .iteration = null,
            .receipt = null,
        };

        const publication = @import("construction/publication.zig");
        var outcome = entry.executeIn(temporary, &input) catch |err| return publication.failure(err);
        const setup = outcome.prepared;

        defer if (setup) |prepared| {
            if (prepared.names) |names| reuse.applyNames(lowering, names.restore);
        };

        if (setup) |prepared| {
            if (prepared.locals) |locals| try context.?.symbols.addMany(lowering.allocator, @ptrCast(locals));
            if (prepared.names) |names| reuse.applyNames(lowering, names.updates);

            bindings = .{ .source = prepared.bindings, .selection = null, .receipt = null };
            input.bindings = &bindings;
            outcome = entry.executeIn(temporary, &input) catch |err| return publication.failure(err);
        }

        const Receipt = std.meta.Child(@typeInfo(@FieldType(Input, "receipt")).optional.child);
        var receipt: Receipt = undefined;

        while (true) {
            if (outcome.expression) |expression| return @fromBackingInt(expression);

            if (outcome.work) |work| {
                receipt = try @import("expressions/requests.zig").resolve(lowering, temporary, work, Receipt);
                input.receipt = &receipt;
                input.bindings = outcome.bindings;
                input.cursor = outcome.cursor;
                input.iteration = outcome.iteration;
            } else {
                const cursor = outcome.cursor.?;

                lowering.used[cursor.reused.?] = true;
                input.cursor = cursor;
                input.receipt = null;
            }

            outcome = entry.executeIn(temporary, &input) catch |err| return publication.failure(err);
        }
    }
    pub fn regular(lowering: *Lower, temporary: std.mem.Allocator, scope: ir.ScopeRow, layout: bool) Error!node.ExpressionId {
        var inline_spans: [inline_span_count + inline_preparation_words]u64 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(std.mem.sliceAsBytes(&inline_spans), temporary);

        return run(lowering, memory.allocator(), scope, layout, null);
    }

    pub fn iteration(self: *Iteration, scope: ir.ScopeRow) Error!node.ExpressionId {
        if (!@import("genz_options").generated_analysis) return @import("iteration_value/scope_seed.zig").lower(self, scope);

        const lowering = self.lowering;
        var scratch = std.heap.ArenaAllocator.init(lowering.workspace);
        var buffer: [recursive_scratch_bytes]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const temporary = memory.allocator();
        const before = self.symbols.checkpoint();

        defer self.symbols.restore(before);

        return run(self.lowering, temporary, scope, false, self);
    }
};
