const std = @import("std");
const zx = @import("zx");
const ir = @import("zx").ir;
const node = @import("../node.zig");
const Lower = @import("lower.zig");

pub fn lower(self: *Lower, scope: ir.ScopeRow) Lower.Error!node.ExpressionId {
    return lowerMode(self, scope, false);
}

pub fn lowerValue(self: *Lower, scope: ir.ScopeRow) Lower.Error!node.ExpressionId {
    return lowerMode(self, scope, true);
}

fn lowerMode(self: *Lower, scope: ir.ScopeRow, layout: bool) Lower.Error!node.ExpressionId {
    const locals = try @import("value_call/locals.zig").scope(self, scope, layout);

    defer locals.release(self);

    var scratch = std.heap.ArenaAllocator.init(self.workspace);

    defer scratch.deinit();

    return GeneratedScope.regular(self, scratch.allocator(), scope, layout);
}

pub const GeneratedScope = struct {
    const AstWriterStorage = @import("construction/publication.zig").Writer;
    const Iteration = @import("iteration_value/root.zig");
    const reuse = @import("scope/reuse.zig");
    const entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "LowerScopeBindings", "lower_scope_bindings");
    const Error = Lower.Error;
    const inline_span_count = 32;
    const inline_preparation_words = 4;
    const recursive_scratch_bytes = 1024;

    fn run(lowering: *Lower, temporary: std.mem.Allocator, scope: ir.ScopeRow, layout: bool, context: ?*Iteration) Error!node.ExpressionId {
        const Input = zx.facade.DerefOne(entry.Input);
        const Selection = zx.facade.DerefField(Input, "selection");
        const IterationLocals = zx.facade.DerefOptionalField(Input, "iteration_locals");
        const LoopFields = zx.facade.DerefOptionalField(Input, "loop_fields");
        const expressions: *const ir.ExpressionTable = &lowering.program.expressions;
        const stack = lowering.stack_symbols.current();
        const types = ir.TypeTable.borrow(zx.facade.DerefField(Input, "types"), lowering.program.types);
        var matching: reuse.Matching = undefined;

        const selection: Selection = .{
            .symbols = scope.bindings.symbols,
            .values = scope.bindings.values,
            .used = lowering.used,
            .stack_keys = zx.columns.listSlice(@FieldType(Selection, "stack_keys"), stack.keys),
            .stack_buckets = zx.columns.listSlice(@FieldType(Selection, "stack_buckets"), stack.buckets),
        };

        const ast_writer = AstWriterStorage.init(lowering);
        const writer = ast_writer.bind();
        const environment = if (context == null) matching.view(lowering) else undefined;
        const Bindings = zx.facade.DerefOptionalField(Input, "bindings");
        var bindings: Bindings = undefined;
        const iter_index = if (context) |active| active.symbols.view(zx.facade.DerefField(IterationLocals, "index")) else undefined;

        const iter_locals: IterationLocals = if (context) |active| .{
            .layouts = zx.columns.slice(@FieldType(IterationLocals, "layouts"), lowering.layout_types),
            .inline_lists = active.inline_lists,
            .index = zx.facade.ref(@FieldType(IterationLocals, "index"), &iter_index),
        } else undefined;

        const loop_fields_val: LoopFields = if (lowering.loop_fields) |fields| .{
            .symbols = fields.symbols,
            .layout = fields.layout,
        } else undefined;

        var input: Input = .{
            .expressions = zx.columns.pointer(@FieldType(Input, "expressions"), expressions),
            .frame = @ptrCast(lowering),
            .writer = zx.columns.pointer(@FieldType(Input, "writer"), &writer),
            .result = @backingInt(scope.result),
            .layout = layout,
            .selection = zx.facade.ref(@FieldType(Input, "selection"), &selection),
            .matching = if (context == null) zx.columns.pointer(@typeInfo(@FieldType(Input, "matching")).optional.child, &environment) else null,
            .iteration_locals = if (context != null) zx.facade.ref(@FieldType(Input, "iteration_locals"), &iter_locals) else null,
            .types = zx.facade.ref(@FieldType(Input, "types"), &types),
            .names = lowering.names,
            .symbol_types = lowering.program.symbols.types,
            .loop_fields = if (lowering.loop_fields != null) zx.facade.ref(@FieldType(Input, "loop_fields"), &loop_fields_val) else null,
            .bindings = null,
            .cursor = null,
            .iteration = null,
            .receipt = null,
        };

        const publication = @import("construction/publication.zig");
        var outcome = entry.executeCanonical(temporary, input) catch |err| return publication.failure(err);
        const setup = outcome.prepared;

        defer if (setup) |prepared| {
            if (prepared.names) |names| reuse.applyNames(lowering, names.restore);
        };

        if (setup) |prepared| {
            if (prepared.locals) |locals| try context.?.symbols.addMany(lowering.allocator, @ptrCast(locals));
            if (prepared.names) |names| reuse.applyNames(lowering, names.updates);

            bindings = .{ .source = prepared.bindings, .selection = null, .receipt = null };
            input.bindings = zx.facade.ref(@FieldType(Input, "bindings"), &bindings);
            outcome = entry.executeCanonical(temporary, input) catch |err| return publication.failure(err);
        }

        const Receipt = zx.facade.DerefOptionalField(Input, "receipt");
        var receipt: Receipt = undefined;

        while (true) {
            if (outcome.expression) |expression| return @fromBackingInt(expression);

            if (outcome.work) |work| {
                receipt = try @import("expressions/requests.zig").resolve(lowering, temporary, work, Receipt);

                if (context == null) {
                    const refreshed = matching.view(lowering);

                    if (@typeInfo(@typeInfo(@FieldType(Input, "matching")).optional.child) != .pointer) {
                        input.matching = zx.columns.pointer(@typeInfo(@FieldType(Input, "matching")).optional.child, &refreshed);
                    }
                }

                input.receipt = zx.facade.ref(@FieldType(Input, "receipt"), &receipt);
                input.bindings = outcome.bindings;
                input.cursor = outcome.cursor;
                input.iteration = outcome.iteration;
            } else {
                const cursor = outcome.cursor.?;

                lowering.used[cursor.reused.?] = true;
                input.cursor = cursor;
                input.receipt = null;
            }

            outcome = entry.executeCanonical(temporary, input) catch |err| return publication.failure(err);
        }
    }
    pub fn regular(lowering: *Lower, temporary: std.mem.Allocator, scope: ir.ScopeRow, layout: bool) Error!node.ExpressionId {
        var inline_spans: [inline_span_count + inline_preparation_words]u64 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(std.mem.sliceAsBytes(&inline_spans), temporary);

        return run(lowering, memory.allocator(), scope, layout, null);
    }
    pub fn iteration(self: *Iteration, scope: ir.ScopeRow) Error!node.ExpressionId {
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
