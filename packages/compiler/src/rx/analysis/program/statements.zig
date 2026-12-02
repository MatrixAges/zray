const zx = @import("zx");
const ir = zx.ir;
const Builder = @import("../program.zig").Builder;
const Flow = @import("../program.zig").Flow;
const Module = @import("../module.zig");
const Plan = @import("control/writer.zig").Plan;
const Writer = @import("control/writer.zig");
const Invocation = @import("statements/traversal/call.zig").Invocation;
const inlineValue = @import("../program.zig").inlineValue;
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
            .writers = try allocator.alloc(Writer.Cursor, self.plan.rows[root].tag),
        };

        state.initControl(layout);

        const bindings = self.builder.bindings.items.len;

        errdefer self.restoreBindings(bindings);

        var scan: @FieldType(Input, "scan") = null;
        var reply_ptr: @FieldType(Input, "reply") = null;
        var reply_val: std.meta.Child(@typeInfo(@FieldType(Input, "reply")).optional.child) = undefined;
        var value_reply: std.meta.Child(@typeInfo(@FieldType(@TypeOf(reply_val), "value")).optional.child) = undefined;
        var label_reply: std.meta.Child(@typeInfo(@FieldType(@TypeOf(reply_val), "label")).optional.child) = undefined;
        var call_prepared: std.meta.Child(@typeInfo(@FieldType(@TypeOf(reply_val), "call_prepared")).optional.child) = undefined;
        var call_published: std.meta.Child(@typeInfo(@FieldType(@TypeOf(reply_val), "call_published")).optional.child) = undefined;

        while (true) {
            const input: Input = .{
                .control = &state.control,
                .active = self.builder.bindings.items.len,
                .root = root,
                .expected = std.mem.bytesAsSlice(u32, std.mem.asBytes(&self.plan.size)),
                .implicit_return = self.plan.implicit_return,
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
                .scan = scan,
                .reply = reply_ptr,
            };

            const out = try execute(allocator, &input);

            if (out.select_block) |block| host_api.selectWriter(&state, block);
            if (out.write) |write| try state.applyWrite(write);
            if (out.reject) return error.InvalidModule;
            if (out.done) return @fromBackingInt(out.block);

            reply_ptr = try host_api.fulfill(&state, out, &reply_val, &value_reply, &label_reply, &call_prepared, &call_published);
            scan = out.scan;
        }
    }

    fn execute(allocator: std.mem.Allocator, input: *const Input) Statements.Error!Output {
        return rule.executeIn(allocator, input) catch |err| switch (@as(anyerror, err)) {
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
    const call_host = @import("statements/traversal/call.zig");
    const request = Traversal.Input;
    const Control = std.meta.Child(@FieldType(request, "control"));
    const Cursor = std.meta.Child(@FieldType(Control, "writer"));
    const Reply = std.meta.Child(@typeInfo(@FieldType(request, "reply")).optional.child);
    const CallRequest = std.meta.Child(@typeInfo(@FieldType(Reply, "call_request")).optional.child);

    pub const State = struct {
        statements: *const Statements,
        allocator: std.mem.Allocator,
        root: u32,
        root_writer: *Writer.Cursor,
        writers: []Writer.Cursor = undefined,
        row: *const Plan.Row = undefined,
        writer: *Writer.Cursor = undefined,
        call: Invocation = undefined,
        loop: call_host.Link.Loop = undefined,
        call_binding_count: usize = undefined,
        call_request: CallRequest = undefined,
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
        pub fn applyWrite(self: *State, effect: anytype) Error!void {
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
            if (effect.restore) |count| statements.restoreBindings(@intCast(count));
            if (effect.binding) |symbol| try statements.publishBinding(@fromBackingInt(symbol));
        }
    };
    fn fulfill(state: *State, out: Traversal.Output, reply_val: *Reply, value_reply: anytype, label_reply: anytype, call_prepared: anytype, call_published: anytype) Error!?*const Reply {
        inline for (@typeInfo(Reply).@"struct".field_names) |name| @field(reply_val, name) = null;

        if (out.evaluate_value) |ev| {
            const value = try state.statements.evaluateValue(ev.row, ev.borrowed);

            value_reply.* = .{
                .id = @backingInt(value),
                .symbol = if (ev.define_task) @backingInt(try state.statements.taskSymbol(ev.row, value)) else null,
            };

            reply_val.value = value_reply;
        } else if (out.open_case) |row| {
            state.writer.* = Writer.Cursor.init(state.row.first);
            label_reply.* = .{ .id = try evaluateCaseLabel(state, row) };
            reply_val.label = label_reply;
        } else if (out.prepare_call) |item| {
            call_host.prepareCall(state, item, call_prepared);

            reply_val.call_prepared = call_prepared;
        } else if (out.link_call) |link| {
            try call_host.linkCall(state, link);

            reply_val.call_request = &state.call_request;
        } else if (out.emit_call) |emit_req| {
            try call_host.emitCall(state, emit_req, call_published);

            reply_val.call_published = call_published;
        } else return null;

        return reply_val;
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
