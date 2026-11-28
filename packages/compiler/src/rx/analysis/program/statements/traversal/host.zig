const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Statements = @import("../../statements.zig");
const Plan = @import("../../control/plan.zig");
const Writer = @import("../../control/writer.zig");
const Invocation = @import("call.zig").Invocation;
const inlineValue = @import("../../linking/host.zig").inlineValue;
const Error = Statements.Error;
const request = @import("../traversal.zig").Input;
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
    loop: @import("../../linking/call/host.zig").Loop = undefined,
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
        else => try @import("call.zig").apply(state, effect, reply),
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
