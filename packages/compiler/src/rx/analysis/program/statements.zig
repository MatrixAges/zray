const zx = @import("zx");
const ir = zx.ir;
const Builder = @import("../program.zig").Builder;
const Flow = @import("../program.zig").Flow;
const Module = @import("../module.zig");
const Plan = @import("control/writer.zig").Plan;
const Writer = @import("control/writer.zig");
const Invocation = @import("statements/traversal/call.zig").Invocation;
const inlineValue = @import("linking/host.zig").inlineValue;
const generated = @import("rx_options").generated_graph;
const Self = @This();
pub const Error = Builder.Error;
pub const lower = Traversal.emit;

builder: *Builder,
flow: *const Flow,
plan: Plan,
writer: *Writer,
calls: []const Module.Call,
retain_metadata: bool,
pub const TaskOutput = enum { None, Evaluate, Bind };

pub fn finishTask(self: *const Self, output: TaskOutput, cursor: *Writer.Cursor, row: usize, count: usize) Error!void {
    switch (output) {
        .None => self.restoreBindings(count),
        .Evaluate => {
            self.writer.evaluate(cursor, try self.evaluateValue(row, false));
            self.restoreBindings(count);
        },
        .Bind => {
            const value = try self.evaluateValue(row, false);
            const symbol = try self.defineTaskBinding(cursor, row, value);

            self.restoreBindings(count);

            try self.publishBinding(symbol);
        },
    }
}

pub fn evaluateValue(self: *const Self, row: usize, borrow: bool) Error!ir.ExprId {
    return inlineValue(self.builder, self.flow.steps.items(.value)[row].?.*, borrow);
}

pub fn defineTaskBinding(self: *const Self, cursor: *Writer.Cursor, row: usize, value: ir.ExprId) Error!ir.SymbolId {
    const symbol = try self.taskSymbol(row, value);

    self.writer.constant(cursor, symbol, value);

    return symbol;
}

pub fn taskSymbol(self: *const Self, row: usize, value: ir.ExprId) Error!ir.SymbolId {
    const builder = self.builder;

    return builder.symbol(self.flow.steps.items(.name)[row].?, builder.expressionType(value), builder.expressionSpan(value));
}

pub fn publishBinding(self: *const Self, symbol: ir.SymbolId) Error!void {
    try self.builder.bindings.append(self.builder.allocator, symbol);
}

pub fn restoreBindings(self: *const Self, count: usize) void {
    self.builder.bindings.shrinkRetainingCapacity(count);
}

pub fn parallel(self: *const Self, cursor: *Writer.Cursor, branches: []const Module.Call) Error!void {
    const first = cursor.counts.invocations;
    var published: usize = 0;

    for (branches, @as(usize, first)..) |*invocation, position| {
        const value = try self.invoke(cursor, invocation);

        published += @intFromBool(try self.writeParallelBranch(position, invocation, value));
    }

    try self.publishParallel(cursor, branches.len, published);
}

pub fn writeParallelBranch(self: *const Self, position: usize, invocation: *const Module.Call, value: ir.ExprId) Error!bool {
    const builder = self.builder;
    const symbol = if (invocation.out) |name| try builder.symbol(name, builder.expressionType(value), builder.expressionSpan(value)) else null;

    self.writer.parallelBranch(position, symbol, value);

    return symbol != null;
}

pub fn publishParallel(self: *const Self, cursor: *Writer.Cursor, count: usize, published: usize) Error!void {
    const builder = self.builder;

    try builder.bindings.ensureUnusedCapacity(builder.allocator, published);

    const tail = builder.bindings.unusedCapacitySlice()[0..published];

    self.writer.parallel(cursor, count, tail);

    builder.bindings.items.len += tail.len;
}

pub fn call(self: *const Self, cursor: *Writer.Cursor, invocation: *const Module.Call) Error!void {
    try self.publishCall(cursor, invocation, try self.invoke(cursor, invocation));
}

pub fn publishCall(self: *const Self, cursor: *Writer.Cursor, invocation: *const Module.Call, value: ir.ExprId) Error!void {
    const builder = self.builder;

    const name = invocation.out orelse {
        self.writer.evaluate(cursor, value);

        return;
    };

    const symbol = try builder.symbol(name, invocation.callee.output_type, builder.expressionSpan(value));

    self.writer.constant(cursor, symbol, value);

    try self.publishBinding(symbol);
}

fn invoke(self: *const Self, cursor: *Writer.Cursor, invocation: *const Module.Call) Error!ir.ExprId {
    const count = self.builder.bindings.items.len;
    var work: Invocation = .{ .call = invocation };

    try self.bindGetters(cursor, invocation);

    work.argument = if (invocation.input_omitted)
        try self.unitArgument(invocation)

    else
        try self.evaluateArgument(invocation);

    self.restoreBindings(count);

    try work.resolveStores(self.builder);
    try Invocation.Import.prepare(self.builder, invocation, &work.function);
    if (work.function.addition != null) try work.function.appendTail(self.builder);
    if (work.function.needs_initializers) try work.function.linkInitializers(self.builder, invocation);
    if (work.function.addition != null) try work.function.appendEntry(self.builder, invocation);

    return work.emit(self.builder);
}

pub fn evaluateArgument(self: *const Self, invocation: *const Module.Call) Error!ir.ExprId {
    return inlineValue(self.builder, invocation.argument, self.retain_metadata);
}

pub fn unitArgument(self: *const Self, invocation: *const Module.Call) Error!ir.ExprId {
    return self.builder.seedExpression(.{
        .type_id = @import("frontend").types.scalarId(.void),
        .span = invocation.argument.symbols.at(0).span,
        .value = .unit,
    });
}

pub fn bindGetters(self: *const Self, cursor: *Writer.Cursor, invocation: *const Module.Call) Error!void {
    const builder = self.builder;
    const getters = invocation.getters;
    const location = invocation.argument.symbols.at(0).span;

    if (getters.len == 0) return;
    if (comptime generated) return @import("../program.zig").StoreBindings.publishGetters(builder, self.writer, cursor, getters, location);

    for (getters) |getter| {
        const slot = try builder.seedStore(getter.readSlot());
        const snapshot = try builder.seedExpression(.{ .type_id = getter.type_id, .span = location, .value = .{ .store_get = slot } });
        const symbol = try builder.symbol(getter.name, getter.type_id, location);

        self.writer.constant(cursor, symbol, snapshot);

        try builder.bindings.append(builder.allocator, symbol);
    }
}

const Traversal = struct {
    const std = @import("std");
    const Statements = Self;
    const execution = @import("../project.zig").execution;
    const host_api = TraversalHost;
    const rule = if (generated) @import("generated_rx_execute_statements") else void;
    pub const Input = if (generated) std.meta.Child(rule.Input) else void;
    const Output = if (generated) rule.Output else void;

    pub fn emit(self: *const Statements, allocator: std.mem.Allocator, root_writer: *Writer.Cursor) Statements.Error!zx.ir.BlockId {
        if (comptime !generated) {
            try @import("statements/traversal/seed.zig").lower(self, allocator, root_writer);
            if (self.plan.implicit_return) self.writer.result(root_writer, null);

            return self.writer.finishBlock(root_writer, self.plan.rows[self.plan.root()].tag, &self.plan.size);
        }

        const Shape = std.meta.Child(@FieldType(Input, "shape"));
        const Steps = std.meta.Child(@FieldType(Shape, "steps"));
        const flow = self.flow;
        const steps = flow.steps.slice();
        const cases = flow.cases.slice();
        const units = flow.units.slice();
        const layout = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(self.plan.rows));
        const root = self.plan.root();

        var state: host_api.State = .{
            .statements = self,
            .allocator = allocator,
            .root = root,
            .root_writer = root_writer,
        };

        state.initControl(layout);

        const binding_slots: zx.memory.ColumnLengths = &.{&self.builder.bindings.items.len};

        var scopes: std.meta.Child(@FieldType(Input, "scopes")) = .{
            .active = @ptrCast(&binding_slots),
            .bindings = &.{},
            .values = &.{},
        };

        var input: Input = .{
            .control = &state.control,
            .scopes = &scopes,
            .root = root,
            .expected = std.mem.bytesAsSlice(u32, std.mem.asBytes(&self.plan.size)),
            .implicit_return = self.plan.implicit_return,
            .started = false,
            .events = &.{},
            .row = 0,
            .offset = 0,
            .shape = &.{
                .steps = &.{
                    .kinds = zx.columns.slice(@FieldType(Steps, "kinds"), @as([]const Flow.Kind, steps.items(.kind))),
                    .outputs = zx.columns.slice(@FieldType(Steps, "outputs"), @as([]const Flow.Publish, steps.items(.output))),
                    .firsts = steps.items(.first),
                    .counts = steps.items(.count),
                    .exhaustive = steps.items(.exhaustive),
                },
                .units = &.{
                    .firsts = units.items(.first),
                    .counts = units.items(.count),
                    .blocks = units.items(.block),
                },
                .cases = cases.items(.body),
            },
            .layout = layout,
            .borrow_root = self.retain_metadata,
        };

        const bindings = self.builder.bindings.items.len;

        errdefer self.restoreBindings(bindings);

        const Store = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));

        const Host = struct {
            state: *host_api.State,
            reply: *std.meta.Child(Store),
            store_0: *Store,
            pub fn commit(host: *@This(), pending: rule.zx_pending) Statements.Error!void {
                const effect = pending.store_0 orelse return;

                try host_api.apply(host.state, effect, host.reply);
            }
        };

        var reply = execution.snapshot(std.meta.Child(Store), .{
            .step = .Reserve,
            .id = 0,
            .explicit_input = false,
            .loop_call = false,
            .field_condition = false,
            .argument_start = 0,
            .argument_end = 0,
            .addition = false,
            .needs_initializers = false,
        });

        var store: Store = &reply;
        var host: Host = .{ .state = &state, .reply = &reply, .store_0 = &store };

        input.events = (try execute(allocator, &input, &host)).events.?;
        scopes.bindings = state.scope_counts;
        scopes.values = state.scope_values;
        input.started = true;

        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

        defer arena.deinit();

        var bytes: [4096]u8 = undefined;

        while (true) {
            var scratch = std.heap.BufferFirstAllocator.init(&bytes, arena.allocator());
            const output = try execute(scratch.allocator(), &input, &host);

            if (output.block) |block| return @fromBackingInt(block);

            const next = output.next.?;

            try state.commit(next.effect);

            input.row = next.row;
            input.offset = next.offset;
            input.implicit_return = next.implicit_return;
            _ = arena.reset(.retain_capacity);
        }
    }
    fn execute(allocator: std.mem.Allocator, input: *const Input, host: anytype) Statements.Error!Output {
        return rule.executeIn(allocator, input, host) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            error.UnreachableFlow => error.UnreachableFlow,
            error.IncompleteFlow => error.IncompleteFlow,
            else => error.InvalidModule,
        };
    }
};

pub const TraversalHost = struct {
    const std = @import("std");
    const Statements = Self;
    const request = Traversal.Input;
    const Control = std.meta.Child(@FieldType(request, "control"));
    const Cursor = std.meta.Child(@FieldType(Control, "writer"));

    const Scope = struct {
        bindings: u64,
        value: ?u32,
    };
    pub const State = struct {
        statements: *const Statements,
        allocator: std.mem.Allocator,
        root: u32,
        root_writer: *Writer.Cursor,
        scope_counts: []u64 = &.{},
        scope_values: []?u32 = &.{},
        writers: []Writer.Cursor = undefined,
        row: *const Plan.Row = undefined,
        writer: *Writer.Cursor = undefined,
        call: Invocation = undefined,
        loop: @import("statements/traversal/call.zig").Link.Loop = undefined,
        call_binding_count: usize = undefined,
        control: Control = undefined,
        view: Cursor = undefined,
        pub fn initControl(self: *State, layout: []const u32) void {
            const statements = self.statements;
            const table = &statements.writer.columns;
            self.view = .{ .parallel_symbols = table.parallel_symbols.items, .cells = undefined };

            self.control = .{
                .writer = &self.view,
                .layout = layout,
                .firsts = table.block_first.items,
                .lengths = table.block_count.items,
            };
        }
        pub fn commit(self: *State, effect: anytype) Error!void {
            const statements = self.statements;
            const writer = statements.writer;

            if (effect.bindings) |bindings| {
                const builder = statements.builder;

                try builder.bindings.ensureUnusedCapacity(builder.allocator, bindings.len);
                for (bindings) |symbol| builder.bindings.appendAssumeCapacity(@fromBackingInt(symbol));
            }

            if (effect.statement) |statement| writer.commit(self.writer, statement);

            if (effect.member) |item| {
                const symbol: ?ir.SymbolId = if (item.symbol) |id| @fromBackingInt(id) else null;

                writer.parallelBranch(item.position, symbol, @fromBackingInt(item.value));
            }

            if (effect.case_member) |item| writer.commitCase(item.position, item.block, item.label);

            if (effect.scope) |scope| {
                self.scope_counts[scope.slot] = scope.bindings;
                self.scope_values[scope.slot] = scope.value;
            }

            if (effect.restore) |count| statements.restoreBindings(@intCast(count));
            if (effect.binding) |symbol| try statements.publishBinding(@fromBackingInt(symbol));
        }
    };
    pub fn apply(state: *State, effect: anytype, reply: anytype) Error!void {
        switch (effect.step) {
            .RejectBlock => return error.InvalidModule,
            .Reserve => try reserve(state, effect.slots.?),
            .SelectWriter => selectWriter(state, effect.block.?),
            .EvaluateValue => reply.id = @backingInt(try state.statements.evaluateValue(effect.row.?, effect.borrowed.?)),
            .DefineTask => reply.id = @backingInt(try state.statements.taskSymbol(effect.row.?, @fromBackingInt(effect.value.?))),
            .EvaluateLabel => reply.optional_id = try evaluateCaseLabel(state, effect.row.?),
            .InitializeCase => state.writer.* = Writer.Cursor.init(state.row.first),
            else => try @import("statements/traversal/call.zig").apply(state, effect, reply),
        }
    }
    fn reserve(state: *State, slots: u64) Error!void {
        var scopes: std.MultiArrayList(Scope) = .empty;

        try scopes.setCapacity(state.allocator, @intCast(slots));

        scopes.len = @intCast(slots);
        state.scope_counts = scopes.items(.bindings);
        state.scope_values = scopes.items(.value);
        state.writers = try state.allocator.alloc(Writer.Cursor, state.statements.plan.rows[state.root].tag);
    }
    fn selectWriter(state: *State, block: u32) void {
        state.row = &state.statements.plan.rows[block];
        state.writer = if (block == state.root) state.root_writer else &state.writers[state.row.tag];
        state.view.cells = state.writer.cells();
    }
    fn evaluateCaseLabel(state: *State, row: u32) Error!?u32 {
        const program = state.statements.flow.cases.items(.value)[row] orelse return null;

        return @backingInt(try inlineValue(state.statements.builder, program.*, false));
    }
};
