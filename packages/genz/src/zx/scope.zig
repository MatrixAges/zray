const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../node.zig");
const Lower = @import("lower.zig");
const Reuse = @import("scope/reuse.zig");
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

    var scratch = std.heap.ArenaAllocator.init(self.workspace);

    defer scratch.deinit();

    const reuse = try Reuse.create(self, scope, scratch.allocator());

    defer if (reuse) |*aliases| aliases.restore(self);

    if (generated) return GeneratedScope.regular(self, scratch.allocator(), scope, layout, if (reuse) |*active| active else null);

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

        const reused = if (reuse) |*active| try active.publishSeed(self, &output, offset) else null;
        const span = reused orelse try lowerBinding(self, &output, schedule.seedNext(self, scope, offset + 1), plan.type_id, &reuse);

        starts[offset] = span.start;
        counts[offset] = span.len;
    }

    const body = try @import("../node/blocks.zig").tail(self.allocator, self.builder.nodes, starts, counts);

    return @import("aggregate.zig").finishStored(self, body, result, null);
}

fn lowerBinding(self: *Lower, output: *std.ArrayList(node.Statement), binding: schedule.Binding, result_type: ir.TypeId, reuse: *const ?Reuse) Lower.Error!node.Block {
    return switch (binding.action) {
        .Reuse => (try reuse.*.?.publishSeed(self, output, binding.position)).?,
        .Skip => .{},
        .Task => @import("tasks/root_seed.zig").bindBlock(self, self.names[@backingInt(binding.symbol.?)], binding.value, false),
        .Discard, .Value, .Ordinary => publishBinding(self, output, binding, result_type, reuse.* != null and reuse.*.?.variables[binding.position]),
        .Iteration => unreachable,
    };
}

fn publishBinding(self: *Lower, output: *std.ArrayList(node.Statement), binding: schedule.Binding, result_type: ir.TypeId, mutable: bool) Lower.Error!node.Block {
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
        .mutable = mutable,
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

    fn Store(comptime slot: []const u8) type {
        return std.meta.Child(@FieldType(entry.zx_pending, slot));
    }
    fn storeSlot(comptime field: []const u8) []const u8 {
        inline for (@typeInfo(entry.zx_pending).@"struct".field_names) |slot| {
            if (@hasField(std.meta.Child(Store(slot)), field)) return slot;
        }

        unreachable;
    }

    const continuation_slot = storeSlot("attempt");
    const launch_slot = storeSlot("task");
    const Operand = @import("invocation/execute.zig").BorrowedArgument.Receipt(entry);
    const Continuation = @import("iteration_consumer.zig").Continuation(Store(continuation_slot));
    const Launch = @import("tasks/worker.zig").Launch(Store(launch_slot));

    fn ReadStore(comptime slot: []const u8) type {
        return if (std.mem.eql(u8, slot, continuation_slot) or std.mem.eql(u8, slot, launch_slot) or std.mem.eql(u8, slot, Operand.slot)) *Store(slot) else void;
    }
    const Host = struct {
        lowering: *Lower,
        allocator: std.mem.Allocator,
        operand: Operand = .{},
        continuation: Continuation = .{},
        launch: Launch = .{},
        store_0: ReadStore("store_0") = undefined,
        store_1: ReadStore("store_1") = undefined,
        store_2: ReadStore("store_2") = undefined,
        store_3: ReadStore("store_3") = undefined,
        pub fn commit(self: *@This(), pending: anytype) Error!void {
            inline for (@typeInfo(@TypeOf(pending)).@"struct".field_names) |slot| {
                if (@field(pending, slot)) |next| {
                    if (comptime std.mem.eql(u8, slot, continuation_slot)) {
                        @field(self, slot).* = try self.continuation.commit(self.lowering, next);
                    } else if (comptime std.mem.eql(u8, slot, launch_slot)) {
                        @field(self, slot).* = try self.launch.commit(self.lowering, next);
                    } else if (comptime std.mem.eql(u8, slot, Operand.slot)) {
                        @field(self, slot).* = try self.operand.publish(self.allocator, self.lowering, next);
                    } else {
                        self.lowering.used[next.id] = true;
                    }
                }
            }
        }
    };
    fn run(lowering: *Lower, temporary: std.mem.Allocator, scope: ir.ScopeRow, layout: bool, aliases: ?*const reuse, comptime iteration_mode: bool) Error!node.ExpressionId {
        const Input = std.meta.Child(entry.Input);
        const Selection = std.meta.Child(@FieldType(Input, "selection"));
        const expressions: *const ir.ExpressionTable = &lowering.program.expressions;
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

        const ast_writer = AstWriterStorage.init(lowering);
        const writer = ast_writer.bind();

        const input: Input = .{
            .expressions = zx.columns.pointer(@FieldType(Input, "expressions"), expressions),
            .frame = @ptrCast(lowering),
            .writer = @ptrCast(&writer),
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

        var host: Host = .{ .lowering = lowering, .allocator = temporary };
        var state: Store(continuation_slot) = &host.continuation.state;
        var launch: Store(launch_slot) = &host.launch.state;

        @field(host, continuation_slot) = &state;
        @field(host, launch_slot) = &launch;

        var operand: Operand.State = &host.operand.record;

        @field(host, Operand.slot) = &operand;

        const output = entry.executeIn(temporary, &input, &host) catch |err| return @import("construction/publication.zig").failure(err);

        return @fromBackingInt(output);
    }
    pub fn regular(lowering: *Lower, temporary: std.mem.Allocator, scope: ir.ScopeRow, layout: bool, aliases: ?*const reuse) Error!node.ExpressionId {
        var inline_spans: [inline_span_count + inline_preparation_words]u64 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(std.mem.sliceAsBytes(&inline_spans), temporary);

        return run(lowering, memory.allocator(), scope, layout, aliases, false);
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

        const keys = locals_entry.executeIn(temporary, &input) catch |err| return @import("construction/publication.zig").failure(err);

        comptime std.debug.assert(@typeInfo(ir.SymbolId).@"enum".tag_type == u32);

        const entered = @as([*]const ir.SymbolId, @ptrCast(keys.ptr))[0..keys.len];

        return self.symbols.addMany(lowering.allocator, entered);
    }
};
