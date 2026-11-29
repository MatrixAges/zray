const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const Frame = @import("execution/frame.zig");
const prepare = @import("execution/frame.zig").Preparation;
const aggregate = @import("../aggregate.zig");
const step = @import("step_seed.zig");
const result_seed = @import("result_seed.zig");
const renew_seed = @import("renewal_seed.zig");
const Initial = @import("../iteration_layout.zig").SelectionPlan.Initial;
const Layout = @FieldType(Initial, "parameters");
const Error = Lower.Error;
const Consumer = @import("../iteration_consumer.zig").Consumer;
const state_scope = @import("../state_value/root.zig").Scope;

pub fn run(frame: *Frame) Lower.Error!?node.ExpressionId {
    const self = frame.lowering;
    const operand = frame.iteration.initial;

    switch (try prepare.beginLoweredLoop(frame)) {
        .Reject => return null,
        .Dereference => return try self.builder.expression(.{ .dereference = try @import("../iteration.zig").lower(self, frame.id, frame.iteration) }),
        .Proceed => {},
    }

    const route = frame.initial.evaluation;

    if (route == .Deep) prepare.setLoopInitialScope(frame, true);

    const value = if (route == .Value) try @import("../invocation/execute.zig").Value.expression(self, operand) else try self.expr(operand);

    if (route == .Deep) prepare.setLoopInitialScope(frame, false);
    try prepare.saveLoopInitial(frame, @backingInt(value));
    try prepare.prepareLoopState(frame);
    try prepare.openLoopParameters(frame);
    try prepare.prepareLoopUpdate(frame);

    const projected = frame.fields != null;

    if (projected) {
        const mutable = @import("renewal_seed.zig").needsEntries(self, frame.id);

        try declareSeedState(frame, .State, true, mutable, @backingInt(frame.initial_state));
    }

    const first = try lowerLoopFirstTest(frame);

    frame.openUpdate(if (projected) .Projected else .Ordinary, false);

    const condition = try self.expr(@fromBackingInt(frame.schedule.condition));
    const body: ir.ExprId = @fromBackingInt(frame.schedule.step);
    const update = if (frame.schedule.by_value) try @import("../invocation/execute.zig").Value.expression(self, body) else try self.expr(body);

    frame.restoreUpdate();

    frame.next = .{
        .condition = condition,
        .value = update,
        .first = if (first) |id| @fromBackingInt(id) else null,
    };

    if (!projected) try declareSeedState(frame, frame.initial.parameters, false, true, @backingInt(frame.initial_state));

    const prefix = try enterLoweredLoop(frame);
    const written = try writeLoopUpdate(frame);

    const span = try lowerFrame(self, if (projected) .{} else prefix.growth, written, .{
        .condition = frame.next.condition,
        .after_step = frame.schedule.after_step,
        .guarded_initial = !projected and frame.guard != null,
    });

    const recovered = try recoverLoweredLoop(frame);

    return @fromBackingInt(try finishLoweredLoop(frame, recovered, .{
        .renewals = if (projected) prefix.growth else .{},
        .declarations = prefix.declarations,
        .frame = span,
    }));
}

fn lowerLoopFirstTest(frame: *Frame) Error!?u32 {
    const condition = frame.schedule.first_test orelse return null;
    const parameters = &frame.parameters.?;

    parameters.rename(frame.lowering.builder.nodes.get(frame.seed).identifier);
    defer parameters.rename(frame.name);

    return @backingInt(try frame.lowering.expr(@fromBackingInt(condition)));
}

fn declareSeedState(frame: *Frame, form: Layout, projected: bool, mutable: bool, initial_state: u32) Error!void {
    const self = frame.lowering;
    const type_id = frame.type_id;
    const name = if (projected) self.builder.nodes.get(frame.seed).identifier else frame.name;

    const layout = switch (form) {
        .Plain => try self.typeExpr(type_id),
        .Stack, .State => try self.layoutExpr(type_id),
        .Deep => try @import("../iteration_value/types.zig").get(&frame.context, type_id),
    };

    frame.tracker = try declare(self, &frame.body, .{
        .name = name,
        .layout = layout,
        .initial = @fromBackingInt(initial_state),
        .mutable = mutable,
        .tracking = if (frame.changed_name.len != 0) frame.changed_name else null,
    });
}

fn enterLoweredLoop(frame: *Frame) Error!struct { growth: node.Block, declarations: node.Block } {
    const projected = frame.fields != null;
    const growth = try renew_seed.store(frame.lowering, frame.id, frame.type_id, .{ .reference = if (projected) frame.seed else frame.state });

    if (projected) {
        try maskLoopBorrowedFieldsFrame(frame);
        try declareProjectedLoopStateFrame(frame);
    }

    const output = frame.output();
    const declaration_rows = try frame.lowering.builder.statements(output.items);

    output.clearRetainingCapacity();

    return .{ .growth = growth, .declarations = declaration_rows };
}

fn maskLoopBorrowedFieldsFrame(frame: *Frame) Error!void {
    return frame.fields.?.maskBorrowed(frame.lowering, frame.output());
}

fn declareProjectedLoopStateFrame(frame: *Frame) Error!void {
    const fields = &frame.fields.?;
    const self = frame.lowering;

    _ = try declare(self, frame.output(), .{
        .name = frame.name,
        .layout = fields.layout,
        .initial = try fields.initial(self),
    });
}

fn writeLoopUpdate(frame: *Frame) Error!node.Block {
    return step.store(frame.lowering, &frame.loop, frame.schedule, .{
        .type_id = frame.type_id,
        .origin = frame.iteration.body,
        .target = frame.state,
        .value = frame.next.value,
        .fields = if (frame.fields) |*fields| fields else null,
    }, frame.tracker);
}

fn recoverLoweredLoop(frame: *Frame) Error!u32 {
    frame.output().clearRetainingCapacity();

    return if (frame.schedule.restore_projected) restoreLoopFieldsFrame(frame) else @backingInt(frame.state);
}

fn restoreLoopFieldsFrame(frame: *Frame) Error!u32 {
    const self = frame.lowering;

    return @backingInt(try aggregate.bind(self, frame.output(), try frame.fields.?.restore(self, frame.state)));
}

fn finishLoweredLoop(frame: *Frame, state: u32, spans: result_seed.Prefix) Error!u32 {
    const initial = @backingInt(frame.initial_value);

    const value = @backingInt(try resultConfig(frame, frame.initial_value, frame.changed_name).lower(
        frame.lowering,
        frame.output(),
        @fromBackingInt(state),
        spans,
    ));

    if (frame.fields != null) {
        if (frame.next.first) |first| return finishSkippedLoop(frame, initial, value, @backingInt(first), frame.changed_name);

        return @backingInt(try aggregate.finish(frame.lowering, &frame.body, @fromBackingInt(value)));
    }

    return if (frame.guard) |*guard| @backingInt(try guard.finish(frame.lowering, @fromBackingInt(value))) else value;
}

fn resultConfig(frame: *Frame, initial: node.ExpressionId, changed_name: []const u8) result_seed.Result {
    return .{
        .consumer = frame.consumer,
        .deep = frame.initial.deep,
        .context = &frame.context,
        .converted = frame.initial.state_scope,
        .type_id = frame.type_id,
        .by_value = frame.initial.by_value,
        .local = frame.initial.local,
        .selected_state = frame.initial.selected_state,
        .initial = initial,
        .changed_name = changed_name,
        .mode = frame.mode,
    };
}

fn finishSkippedLoop(frame: *Frame, initial: u32, value: u32, first: u32, changed_name: ?[]const u8) Error!u32 {
    const self = frame.lowering;
    var skipped = Frame.statements(self);
    const fallback = try resultConfig(frame, @fromBackingInt(initial), changed_name orelse &.{}).lower(self, &skipped, frame.seed, .{});

    return @backingInt(try aggregate.finishGuarded(self, &frame.body, @fromBackingInt(first), @fromBackingInt(value), fallback));
}

const Declaration = struct {
    name: []const u8,
    layout: node.ExpressionId,
    initial: node.ExpressionId,
    mutable: bool = true,
    tracking: ?[]const u8 = null,
};

fn declare(self: *Lower, body: *std.ArrayList(node.Statement), args: Declaration) Error!?[]const u8 {
    const declaration: node.Constant = .{ .name = args.name, .type_expr = args.layout, .value = args.initial };

    try body.append(self.allocator, if (args.mutable) .{ .variable = declaration } else .{ .constant = declaration });

    const name = args.tracking orelse return null;

    try body.append(self.allocator, .{ .variable = .{
        .name = name,
        .value = try self.builder.expression(.{ .boolean = false }),
    } });

    return name;
}

const Check = struct {
    condition: node.ExpressionId,
    after_step: bool,
    guarded_initial: bool = false,
};

fn lowerFrame(
    self: *Lower,
    prefix: node.Block,
    body: node.Block,
    check: Check,
) Lower.Error!node.Block {
    const nodes = self.builder.nodes;

    std.debug.assert(@as(usize, body.start) + body.len == nodes.statements.tags.items.len);

    const renewed = prefix.len != 0;
    const trailing = check.after_step or renewed or check.guarded_initial;
    var statements = body;
    var condition = check.condition;

    if (trailing) {
        const stop = std.math.cast(u32, self.builder.nodes.statements.tags.items.len + 1) orelse return error.OutOfMemory;
        const exit = try self.builder.expression(.{ .unary = .{ .operator = .not, .operand = check.condition } });

        _ = try self.builder.statements(&.{.{ .branch = .{
            .condition = exit,
            .yes = .{ .start = stop, .len = 1 },
            .no = .{},
        } }});

        _ = try self.builder.statements(&.{.break_loop});
        statements.len += 1;
        condition = try self.builder.expression(.{ .boolean = true });
    }

    var entered = try @import("../../node/blocks.zig").tail(self.allocator, self.builder.nodes, &.{prefix.start}, &.{prefix.len});

    _ = try self.builder.statements(&.{.{ .while_loop = .{ .condition = condition, .body = statements } }});
    entered.len += 1;

    if (!check.after_step and renewed) return self.builder.statements(&.{.{ .branch = .{
        .condition = check.condition,
        .yes = entered,
        .no = .{},
    } }});

    return entered;
}

pub const InitialGuard = struct {
    const Self = @This();
    const Guard = @FieldType(Initial, "guard");
    body: node.Block,
    condition: node.ExpressionId,
    result: node.ExpressionId,
    pub fn create(lowering: *Lower, body: *@import("../iteration_value/root.zig").Statements, iteration: ir.Iteration, selected: ?Consumer, initial: node.ExpressionId, guard: Guard) Lower.Error!Self {
        const outer = try lowering.builder.statements(body.items);

        body.clearRetainingCapacity();

        const name = lowering.builder.nodes.get(initial).identifier;
        const index = @backingInt(iteration.condition_parameter);
        const previous = lowering.names[index];
        lowering.names[index] = name;
        defer lowering.names[index] = previous;

        const view = state_scope.activate(lowering, .Iteration, .{ .iteration_value = null });

        defer view.restore();

        const condition = try lowering.expr(iteration.condition);

        const result = switch (guard) {
            .Consumer => try @import("../iteration_value/result.zig").lower(lowering, selected.?, initial),
            .Unit => try lowering.builder.expression(.unit),
            .None => unreachable,
        };

        return .{ .body = outer, .condition = condition, .result = result };
    }
    pub fn finish(self: *Self, lowering: *Lower, result: node.ExpressionId) Lower.Error!node.ExpressionId {
        const body = try @import("../../node/blocks.zig").tail(
            lowering.allocator,
            lowering.builder.nodes,
            &.{self.body.start},
            &.{self.body.len},
        );

        return aggregate.finishStored(lowering, body, result, .{ .condition = self.condition, .fallback = self.result });
    }
};
