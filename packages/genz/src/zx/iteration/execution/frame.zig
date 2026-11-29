const Owner = @This();
const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../../../node.zig");
const Lower = @import("../../lower.zig");
const Context = @import("../../iteration_value/root.zig");
const Consumer = @import("../../iteration_consumer.zig").Consumer;
const SeedParameters = @import("../parameters_seed.zig");
const Fields = @import("../fields/root.zig");
const Mode = @import("../../iteration.zig").Mode;
const state_scope = @import("../../state_value/root.zig").Scope;
const Represented = @typeInfo(@TypeOf(@import("../../state_value/root.zig").enter)).@"fn".return_type.?;
const InitialGuard = if (generated) void else @import("../seed.zig").InitialGuard;
const Initial = @import("../../iteration_layout.zig").SelectionPlan.Initial;
const Selection = @import("../../iteration_layout.zig").SelectionPlan.Selection;
const Step = @import("../step_seed.zig");
const generated = @import("genz_options").generated_analysis;
const Input = if (generated) std.meta.Child(@import("generated_lower_loop").Input) else void;
pub const UpdateScope = enum { None, Projected, Ordinary };

const StateInfo = if (generated) std.meta.Child(@FieldType(Input, "loop_state")) else struct {
    name: []const u8,
    reference: u32,
    forwarded: ?u32,
};

const Self = @This();

const Parameters = struct {
    previous: [2][]const u8 = undefined,
    flags: [5]bool = @splat(false),
    context: ?state_scope.Frame(.Iteration) = null,
};

lowering: *Lower,
previous: ?*Self = null,
id: ir.ExprId,
iteration: ir.Iteration,
mode: Mode,
consumer: ?Consumer,
body: Context.Statements,
loop: Context.Statements,
projected_body: Context.Statements,
skipped_body: Context.Statements,
name: []const u8 = undefined,
state: node.ExpressionId = undefined,
selection: Selection = undefined,
type_id: ir.TypeId = undefined,
initial: Initial = std.mem.zeroes(Initial),
context: Context = undefined,
initial_scope: ?state_scope.Frame(.Iteration) = null,
guard_name: ?[]const u8 = null,
initial_value: node.ExpressionId = undefined,
guard: ?InitialGuard = null,
representation: @typeInfo(Represented).error_union.payload = null,
seed: node.ExpressionId = undefined,
fields: ?Fields = null,
changed_name: []const u8 = &.{},
parameters: if (generated) Parameters else ?SeedParameters = if (generated) .{} else null,
initial_state: node.ExpressionId = undefined,
schedule: if (generated) void else Step.Plan = undefined,
step_scope: union(UpdateScope) {
    None,
    Projected: state_scope.Frame(.Projected),
    Ordinary: state_scope.Frame(.Deferred),
} = .None,
next: if (generated) void else Step.Values = undefined,
tracker: ?[]const u8 = undefined,
state_info: StateInfo = .{ .name = &.{}, .reference = 0, .forwarded = null },
pub fn create(lowering: *Lower, id: ir.ExprId, iteration: ir.Iteration, mode: Mode, consumer: ?Consumer) Self {
    return .{
        .lowering = lowering,
        .id = id,
        .iteration = iteration,
        .mode = mode,
        .consumer = consumer,
        .body = statements(lowering),
        .loop = statements(lowering),
        .projected_body = statements(lowering),
        .skipped_body = statements(lowering),
    };
}

pub fn statements(lowering: *Lower) Context.Statements {
    return if (generated) lowering.builder.statementSequence(lowering.workspace) else .empty;
}

pub fn output(self: *Self) *Context.Statements {
    return if (self.fields != null) &self.projected_body else &self.body;
}

pub fn openUpdate(frame: *Self, update: UpdateScope, delayed: bool) void {
    const self = frame.lowering;

    frame.step_scope = switch (update) {
        .Projected => .{ .Projected = state_scope.activate(self, .Projected, .{ .loop_fields = &frame.fields.? }) },
        .Ordinary => .{ .Ordinary = state_scope.activate(self, .Deferred, .{ .deferred_lists = delayed }) },
        .None => unreachable,
    };
}

pub fn restoreUpdate(self: *Self) void {
    const active: UpdateScope = self.step_scope;

    if (active != .None) self.closeLoopUpdate(active);
}

pub fn restoreSeed(self: *Self) void {
    self.restoreUpdate();

    if (self.initial_scope) |saved| saved.restore();
    if (self.parameters) |parameters| parameters.restore();
    if (self.representation) |saved| saved.restore();
}

pub fn release(self: *Self) void {
    self.restoreUpdate();

    if (self.initial_scope) |saved| saved.restore();

    self.restoreGuardName();
    self.skipped_body.deinit();
    self.projected_body.deinit();
    restoreParameterContext(self);

    if (self.parameters.flags[0]) {
        if (self.parameters.flags[1]) _ = self.lowering.state_symbols.remove(self.iteration.condition_parameter);
        if (self.parameters.flags[2]) _ = self.lowering.state_symbols.remove(self.iteration.parameter);
        if (self.parameters.flags[3]) _ = self.lowering.stack_symbols.remove(self.iteration.condition_parameter);
        if (self.parameters.flags[4]) _ = self.lowering.stack_symbols.remove(self.iteration.parameter);

        self.lowering.names[@backingInt(self.iteration.parameter)] = self.parameters.previous[1];
        self.lowering.names[@backingInt(self.iteration.condition_parameter)] = self.parameters.previous[0];
    }

    if (self.representation) |saved| saved.restore();

    self.loop.deinit();
    self.body.deinit();
}

pub fn restoreGuardName(self: *Self) void {
    if (self.guard_name) |previous| {
        self.lowering.names[@backingInt(self.iteration.condition_parameter)] = previous;

        self.guard_name = null;
    }
}

pub fn closeLoopUpdate(self: *Self, active: UpdateScope) void {
    switch (active) {
        .None => return,
        .Projected => self.step_scope.Projected.restore(),
        .Ordinary => {
            self.step_scope.Ordinary.restore();
            restoreParameterContext(self);
        },
    }

    self.step_scope = .None;
}

fn restoreParameterContext(self: *Self) void {
    if (generated) {
        if (self.parameters.context) |saved| {
            saved.restore();

            self.parameters.context = null;
        }
    } else if (self.parameters) |parameters| {
        parameters.restoreContext();
    }
}

pub const Preparation = struct {
    const Frame = Owner;
    const aggregate = @import("../../aggregate.zig");
    const selection = @import("../../iteration_layout.zig").SelectionPlan;
    const seed_parameters = @import("../parameters_seed.zig");
    const initial = @import("../initial_seed.zig");
    const scope = @import("../../state_value/root.zig").Scope;
    const step = @import("../step_seed.zig");
    const Admission = if (generated) @FieldType(std.meta.Child(@import("generated_lower_loop").Input), "admission") else enum { Proceed, Dereference, Reject };
    const Error = Lower.Error;

    pub fn beginLoweredLoop(frame: *Frame) Error!Admission {
        const self = frame.lowering;
        const projected = if (frame.consumer) |selected| try @import("../../iteration_value/result.zig").candidate(self.allocator, self.program, selected) else false;
        frame.name = try self.fresh("state");
        frame.state = try self.builder.identifier(frame.name);
        frame.selection = try selection.choose(self, frame.id, frame.iteration, frame.mode, frame.consumer, projected);

        if (frame.selection.representation != .dereference and frame.selection.representation != .reject) {
            frame.type_id = @fromBackingInt(self.program.expressions.types[@backingInt(frame.id)]);

            frame.initial = if (generated) frame.selection.plan else initial.plan(.{
                .representation = frame.selection.representation,
                .mode = frame.mode,
                .state_active = self.state_active,
                .direct_initial = frame.selection.direct_initial,
                .postcondition = frame.iteration.postcondition,
                .consumer = frame.consumer != null,
                .pure = frame.selection.pure,
                .forwarded = frame.selection.forwarded != null,
            });

            frame.context = .{ .lowering = self, .declarations = &frame.body, .inline_lists = frame.initial.buffered };

            frame.state_info = .{
                .name = frame.name,
                .reference = @backingInt(frame.state),
                .forwarded = if (frame.selection.forwarded) |call| @backingInt(call) else null,
            };
        }

        return switch (frame.selection.representation) {
            .dereference => .Dereference,
            .reject => .Reject,
            else => .Proceed,
        };
    }

    pub fn setLoopInitialScope(frame: *Frame, active: bool) void {
        if (active) {
            frame.initial_scope = scope.activate(frame.lowering, .Iteration, .{ .iteration_value = &frame.context });
        } else {
            frame.initial_scope.?.restore();

            frame.initial_scope = null;
        }
    }

    pub fn saveLoopInitial(frame: *Frame, value: u32) Error!void {
        frame.initial_value = if (frame.initial.local) try aggregate.bind(frame.lowering, &frame.body, @fromBackingInt(value)) else @fromBackingInt(value);

        if (frame.initial.guard != .None) {
            frame.guard = try @import("../seed.zig").InitialGuard.create(
                frame.lowering,
                &frame.body,
                frame.iteration,
                frame.consumer,
                frame.initial_value,
                frame.initial.guard,
            );
        }
    }

    pub fn prepareLoopState(frame: *Frame) Error!void {
        if (frame.initial.state_scope) try enterLoopRepresentation(frame);

        _ = try createLoopSeed(frame);

        if (frame.initial.project_fields) try prepareLoopFields(frame);
        if (frame.initial.track) frame.changed_name = try frame.lowering.fresh("state_changed");
    }
    pub fn enterLoopRepresentation(frame: *Frame) Error!void {
        frame.representation = try @import("../../state_value/root.zig").enter(frame.lowering);
    }

    fn createLoopSeed(frame: *Frame) Error![]const u8 {
        const lowering = frame.lowering;
        const name = try lowering.fresh("loop_seed");
        frame.seed = try lowering.builder.identifier(name);

        return name;
    }
    pub fn prepareLoopFields(frame: *Frame) Error!void {
        frame.fields = try @import("../fields/root.zig").Preparation.prepare(frame.lowering, frame.iteration, frame.type_id, &frame.body, frame.seed);
    }

    pub fn openLoopParameters(frame: *Frame) Error!void {
        frame.parameters = try seed_parameters.enter(frame.lowering, frame.iteration, frame.initial.parameters, frame.name, &frame.context);
    }

    pub fn addLoopParameterMembers(frame: *Frame, condition: bool, step_parameter: bool) Error!void {
        const lowering = frame.lowering;

        const symbols = switch (frame.initial.parameters) {
            .Plain => unreachable,
            .State => &lowering.state_symbols,
            .Stack => &lowering.stack_symbols,
            .Deep => &frame.context.symbols,
        };

        const ids = [_]ir.SymbolId{ frame.iteration.condition_parameter, frame.iteration.parameter };
        const first = @intFromBool(!condition);
        const end = ids.len - @intFromBool(!step_parameter);

        try symbols.addMany(lowering.allocator, ids[first..end]);
    }
    pub fn openLoopParameterContext(frame: *Frame) void {
        frame.parameters.context = scope.activate(frame.lowering, .Iteration, .{ .iteration_value = &frame.context });
    }
    pub fn prepareLoopUpdate(frame: *Frame) Error!void {
        const initial_value = @backingInt(frame.initial_value);

        const value = switch (frame.initial.storage) {
            .Keep => initial_value,
            .Dereference => @backingInt(try frame.lowering.dereference(frame.initial_value)),
            .Deep => @backingInt(try @import("../../iteration_value/conversion.zig").convert(&frame.context, frame.type_id, frame.initial_value, false)),
            .State, .StateValue => @backingInt(try @import("../../state_value/conversion.zig").convert(frame.lowering, &frame.body, frame.type_id, frame.initial_value, if (frame.initial.storage == .StateValue) .value_layout else .value)),
            .Clip => @backingInt(try @import("../../state_value/ownership.zig").clip(frame.lowering, &frame.body, frame.iteration.initial, frame.initial_value)),
        };

        frame.initial_state = @fromBackingInt(value);

        frame.schedule = step.plan(.{
            .condition = @backingInt(frame.iteration.condition),
            .body = @backingInt(frame.iteration.body),
            .forwarded = if (frame.selection.forwarded) |call| @backingInt(call) else null,
            .postcondition = frame.iteration.postcondition,
            .projected = frame.fields != null,
            .selected_state = frame.initial.selected_state,
            .layout = frame.initial.layout,
            .discard = frame.mode == .discard,
        });
    }
};
