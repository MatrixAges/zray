const zx = @import("zx");
const ir = zx.ir;
const Builder = @import("../program.zig").Builder;
const Flow = @import("../program.zig").Flow;
const Module = @import("../module.zig");
const Invocation = @import("statements/traversal/call.zig").Invocation;
const inlineValue = @import("../program.zig").inlineValue;
const Self = @This();
pub const Error = Builder.Error;
pub const lower = Traversal.emit;

builder: *Builder,
flow: *const Flow,
calls: []const Module.Call,
retain_metadata: bool,
pub fn restoreBindings(self: *const Self, count: usize) void {
    self.builder.bindings.shrinkRetainingCapacity(count);
}

pub fn evaluateArgument(self: *const Self, invocation: *const Module.Call) Error!ir.ExprId {
    return inlineValue(self.builder, invocation.argument, self.retain_metadata);
}

pub fn bindGetters(self: *const Self, allocator: @import("std").mem.Allocator, first_constant: u32, invocation: *const Module.Call, out: anytype) Error!bool {
    const getters = invocation.getters;

    if (getters.len == 0) return false;

    const constants = try @import("../program.zig").StoreBindings.publishGetters(self.builder, allocator, first_constant, getters, invocation.argument.symbols.at(0).span);

    out.* = .{
        .statement_kinds = zx.columns.slice(@FieldType(@TypeOf(out.*), "statement_kinds"), constants.statement_kinds),
        .statement_payloads = constants.statement_payloads,
        .constant_symbols = constants.constant_symbols,
        .constant_values = constants.constant_values,
    };

    return true;
}

const Traversal = struct {
    const std = @import("std");
    const Statements = Self;
    const host_api = TraversalHost;
    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxExecuteStatements", "rx_execute_statements");
    pub const Input = std.meta.Child(rule.Input);
    const Output = rule.Output;

    pub fn emit(self: *const Statements, allocator: std.mem.Allocator, layout: anytype, root: u32) Statements.Error!ir.ControlBody {
        const Shape = std.meta.Child(@FieldType(Input, "shape"));
        const Steps = std.meta.Child(@FieldType(Shape, "steps"));
        const flow = self.flow;
        const steps = flow.steps.slice();
        const cases = flow.cases.slice();
        const units = flow.units.slice();
        var state: host_api.State = .{ .statements = self, .allocator = allocator };
        const bindings = self.builder.bindings.items.len;

        errdefer self.restoreBindings(bindings);

        var scan: @FieldType(Input, "scan") = null;
        var reply_ptr: @FieldType(Input, "reply") = null;
        var reply_val: std.meta.Child(@typeInfo(@FieldType(Input, "reply")).optional.child) = undefined;
        var value_reply: std.meta.Child(@typeInfo(@FieldType(@TypeOf(reply_val), "value")).optional.child) = undefined;
        var label_reply: std.meta.Child(@typeInfo(@FieldType(@TypeOf(reply_val), "label")).optional.child) = undefined;
        var call_prepared: std.meta.Child(@typeInfo(@FieldType(@TypeOf(reply_val), "call_prepared")).optional.child) = undefined;
        var call_published: std.meta.Child(@typeInfo(@FieldType(@TypeOf(reply_val), "call_published")).optional.child) = undefined;
        const CaptureCols = std.meta.Child(@typeInfo(@FieldType(Input, "capture")).optional.child);

        const capture_cols: ?CaptureCols = if (layout.capture) |cap| .{
            .statement_kinds = zx.columns.slice(@FieldType(CaptureCols, "statement_kinds"), cap.control.statement_kinds),
            .statement_payloads = cap.control.statement_payloads,
            .constant_symbols = cap.control.constant_symbols,
            .constant_values = cap.control.constant_values,
        } else null;

        while (true) {
            const input: Input = .{
                .capacity = zx.columns.pointer(@FieldType(Input, "capacity"), layout.capacity),
                .block_firsts = layout.block_firsts,
                .block_counts = layout.block_counts,
                .capture = if (capture_cols) |*cols| cols else null,
                .capture_statement = if (layout.capture) |cap| cap.statement else 0,
                .capture_constant = if (layout.capture) |cap| cap.constant else 0,
                .active = self.builder.bindings.items.len,
                .root = root,
                .expected = layout.expected,
                .implicit_return = layout.implicit_return,
                .shape = &.{
                    .steps = &.{
                        .kinds = zx.columns.slice(@FieldType(Steps, "kinds"), @as([]const Flow.Kind, steps.items(.kind))),
                        .outputs = zx.columns.slice(@FieldType(Steps, "outputs"), @as([]const Flow.Publish, steps.items(.output))),
                        .firsts = steps.items(.first),
                        .counts = steps.items(.count),
                        .exhaustive = steps.items(.exhaustive),
                    },
                    .units = &.{ .firsts = units.items(.first), .counts = units.items(.count), .blocks = units.items(.block) },
                    .cases = cases.items(.body),
                },
                .layout = layout.layout,
                .borrow_root = self.retain_metadata,
                .scan = scan,
                .reply = reply_ptr,
            };

            const out = try execute(allocator, &input);

            if (out.write) |write| try state.applyWrite(write);
            if (out.reject) return error.InvalidModule;
            if (out.done) return finishTable(self.builder.allocator, out.table.?, layout.block_firsts, layout.block_counts, @fromBackingInt(out.block));

            reply_ptr = try host_api.fulfill(&state, out, &reply_val, &value_reply, &label_reply, &call_prepared, &call_published);
            scan = out.scan;
        }
    }
    fn finishTable(allocator: std.mem.Allocator, table: anytype, block_firsts: []const u32, block_counts: []const u32, root: ir.BlockId) Error!ir.ControlBody {
        var columns: ir.ControlStorage = .{};

        errdefer columns.deinit(allocator);

        inline for (@typeInfo(@TypeOf(table.*)).@"struct".field_names) |name| {
            const column = &@field(columns, name);

            try column.appendSlice(allocator, zx.columns.slice([]const std.meta.Elem(@TypeOf(column.items)), @field(table, name)));
        }

        try columns.block_first.appendSlice(allocator, block_firsts);
        try columns.block_count.appendSlice(allocator, block_counts);

        return columns.finish(allocator, root);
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
    const Reply = std.meta.Child(@typeInfo(@FieldType(request, "reply")).optional.child);
    const CallRequest = std.meta.Child(@typeInfo(@FieldType(Reply, "call_request")).optional.child);
    const GetterConstants = std.meta.Child(@typeInfo(@FieldType(Reply, "getter_constants")).optional.child);

    pub const State = struct {
        statements: *const Statements,
        allocator: std.mem.Allocator,
        call: Invocation = undefined,
        loop: call_host.Link.Loop = undefined,
        call_binding_count: usize = undefined,
        call_request: CallRequest = undefined,
        getter_constants: GetterConstants = undefined,
        has_getters: bool = false,
        pub fn applyWrite(self: *State, effect: anytype) Error!void {
            const statements = self.statements;

            if (effect.bindings) |bindings| {
                const builder = statements.builder;

                try builder.bindings.ensureUnusedCapacity(builder.allocator, bindings.len);
                for (bindings) |symbol| builder.bindings.appendAssumeCapacity(@fromBackingInt(symbol));
            }

            if (effect.restore) |count| statements.restoreBindings(@intCast(count));
            if (effect.binding) |symbol| try statements.builder.bindings.append(statements.builder.allocator, @fromBackingInt(symbol));
        }
    };

    fn fulfill(state: *State, out: Traversal.Output, reply_val: *Reply, value_reply: anytype, label_reply: anytype, call_prepared: anytype, call_published: anytype) Error!?*const Reply {
        inline for (@typeInfo(Reply).@"struct".field_names) |name| @field(reply_val, name) = null;

        if (out.evaluate_value) |ev| {
            const builder = state.statements.builder;
            const value = try inlineValue(builder, state.statements.flow.steps.items(.value)[ev.row].?.*, ev.borrowed);

            value_reply.* = .{
                .id = @backingInt(value),
                .symbol = if (ev.define_task) @backingInt(try builder.symbol(state.statements.flow.steps.items(.name)[ev.row].?, builder.expressionType(value), builder.expressionSpan(value))) else null,
            };

            reply_val.value = value_reply;
        } else if (out.open_case) |row| {
            label_reply.* = .{ .id = try evaluateCaseLabel(state, row) };
            reply_val.label = label_reply;
        } else if (out.prepare_call) |item| {
            call_host.prepareCall(state, item, call_prepared);

            reply_val.call_prepared = call_prepared;
        } else if (out.link_call) |link| {
            try call_host.linkCall(state, link, out.constant_count.?);

            reply_val.call_request = &state.call_request;

            if (state.has_getters) reply_val.getter_constants = &state.getter_constants;
        } else if (out.emit_call) |emit_req| {
            try call_host.emitCall(state, emit_req, call_published);

            reply_val.call_published = call_published;
        } else return null;

        return reply_val;
    }
    fn evaluateCaseLabel(state: *State, row: u32) Error!?u32 {
        const program = state.statements.flow.cases.items(.value)[row] orelse return null;

        return @backingInt(try inlineValue(state.statements.builder, program.*, false));
    }
};
