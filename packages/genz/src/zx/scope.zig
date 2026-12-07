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
        const Source = zx.facade.DerefField(Input, "Start");
        const BindingsRequest = zx.facade.DerefField(Input, "Bindings");
        const CollectRequest = zx.facade.DerefField(Input, "Collect");
        const IterationRequest = zx.facade.DerefField(Input, "Iteration");
        const Selection = zx.facade.DerefField(Source, "selection");
        const IterationLocals = zx.facade.DerefOptionalField(Source, "iteration_locals");
        const LoopFields = zx.facade.DerefOptionalField(Source, "loop_fields");
        const expressions: *const ir.ExpressionTable = &lowering.program.expressions;
        const stack = lowering.stack_symbols.current();
        const types = ir.TypeTable.borrow(zx.facade.DerefField(Source, "types"), lowering.program.types);
        var matching: reuse.Matching = undefined;

        const selection: Selection = .{
            .symbols = scope.bindings.symbols,
            .values = scope.bindings.values,
            .borrows = scope.bindings.borrows,
            .used = lowering.used,
            .stack_keys = zx.columns.listSlice(@FieldType(Selection, "stack_keys"), stack.keys),
            .stack_buckets = zx.columns.listSlice(@FieldType(Selection, "stack_buckets"), stack.buckets),
        };

        const ast_writer = AstWriterStorage.init(lowering);
        const writer = ast_writer.bind();
        const environment = if (context == null) matching.view(lowering) else undefined;
        const Bindings = zx.facade.DerefField(BindingsRequest, "bindings");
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

        const incoming_loop_state = lowering.loop_state_symbol;

        lowering.loop_state_symbol = null;

        const source_val: Source = .{
            .expressions = zx.columns.pointer(@FieldType(Source, "expressions"), expressions),
            .frame = @ptrCast(lowering),
            .writer = zx.columns.pointer(@FieldType(Source, "writer"), &writer),
            .result = @backingInt(scope.result),
            .layout = layout,
            .selection = zx.facade.ref(@FieldType(Source, "selection"), &selection),
            .matching = if (context == null) zx.columns.pointer(@typeInfo(@FieldType(Source, "matching")).optional.child, &environment) else null,
            .iteration_locals = if (context != null) zx.facade.ref(@FieldType(Source, "iteration_locals"), &iter_locals) else null,
            .types = zx.facade.ref(@FieldType(Source, "types"), &types),
            .names = lowering.names,
            .symbol_types = lowering.program.symbols.types,
            .loop_fields = if (lowering.loop_fields != null) zx.facade.ref(@FieldType(Source, "loop_fields"), &loop_fields_val) else null,
            .in_place_state = if (context == null) incoming_loop_state else null,
            .borrowed_symbols = lowering.borrowed_symbols,
            .mutable_symbols = lowering.mutable_symbols,
            .allow_borrow_input = lowering.borrow_input and !lowering.thread_state and !lowering.public_value_output,
        };

        var input: Input = .{ .Start = zx.facade.ref(@FieldType(Input, "Start"), &source_val) };
        const publication = @import("construction/publication.zig");
        var outcome = entry.executeCanonical(temporary, input) catch |err| return publication.failure(err);
        const setup = if (outcome == .Prepared) outcome.Prepared else null;
        var saved_mutable: []bool = &.{};
        var setup_in_place = false;

        defer if (setup) |prepared| {
            if (prepared.names) |names| if (names.alias_sources.len != 0) reuse.restoreMutableSources(lowering, names.alias_sources, saved_mutable);
            if (prepared.borrow_aliases) |aliases| reuse.restoreBorrowAliases(lowering, aliases.restore);
            if (prepared.names) |names| reuse.applyNames(lowering, names.restore);
        };

        if (setup) |prepared| {
            setup_in_place = prepared.in_place_loop_state;

            if (setup_in_place) lowering.loop_state_in_place = true;
            if (prepared.locals) |locals| try context.?.symbols.addMany(lowering.allocator, @ptrCast(locals));

            if (prepared.names) |names| {
                reuse.applyNames(lowering, names.updates);

                if (names.alias_sources.len != 0) saved_mutable = try reuse.applyMutableSources(lowering, temporary, names.alias_sources);
            }

            if (prepared.borrow_aliases) |aliases| reuse.applyBorrowAliases(lowering, aliases.updates);

            bindings = .{ .source = prepared.bindings, .selection = null, .receipt = null };

            input = .{ .Bindings = .{
                .bindings = zx.facade.ref(@FieldType(BindingsRequest, "bindings"), &bindings),
                .receipt = null,
            } };

            outcome = entry.executeCanonical(temporary, input) catch |err| return publication.failure(err);
        }

        const Receipt = zx.facade.DerefOptionalField(BindingsRequest, "receipt");
        var receipt: Receipt = undefined;

        while (true) {
            switch (outcome) {
                .Expression => |expression| return @fromBackingInt(expression),
                .BindingsWork => |pending| {
                    const forward_loop_state =
                        incoming_loop_state != null and
                        context == null and
                        !setup_in_place and
                        pending.work.expression != null and
                        pending.work.expression.?.id == @backingInt(scope.result) and
                        expressions.kinds[@backingInt(scope.result)] == .Scope;

                    if (forward_loop_state) lowering.loop_state_symbol = incoming_loop_state;

                    defer if (forward_loop_state) {
                        lowering.loop_state_symbol = null;
                    };

                    receipt = try @import("expressions/requests.zig").resolve(lowering, temporary, pending.work, Receipt);

                    input = .{ .Bindings = .{
                        .bindings = pending.bindings,
                        .receipt = zx.facade.ref(@FieldType(BindingsRequest, "receipt"), &receipt),
                    } };
                },
                .CollectWork => |pending| {
                    receipt = try @import("expressions/requests.zig").resolve(lowering, temporary, pending.work, Receipt);

                    input = .{ .Collect = .{
                        .cursor = pending.cursor,
                        .receipt = zx.facade.ref(@FieldType(CollectRequest, "receipt"), &receipt),
                    } };
                },
                .IterationWork => |pending| {
                    receipt = try @import("expressions/requests.zig").resolve(lowering, temporary, pending.work, Receipt);

                    input = .{ .Iteration = .{
                        .iteration = pending.iteration,
                        .receipt = zx.facade.ref(@FieldType(IterationRequest, "receipt"), &receipt),
                    } };
                },
                .Reused => |cursor| {
                    lowering.used[cursor.reused.?] = true;

                    input = .{ .Collect = .{
                        .cursor = cursor,
                        .receipt = null,
                    } };
                },
                .Prepared => unreachable,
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
