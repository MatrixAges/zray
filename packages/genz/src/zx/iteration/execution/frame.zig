const Owner = @This();
const std = @import("std");
const ir = @import("zx").ir;
const Lower = @import("../../lower.zig");
const Context = @import("../../iteration_value/root.zig");
const Consumer = @import("../../iteration.zig").Consumer;
const Mode = @import("../../iteration.zig").Mode;
const state_scope = @import("../../state_value/root.zig").Scope;
const Represented = @typeInfo(@TypeOf(@import("../../state_value/root.zig").enter)).@"fn".return_type.?;
pub const Initial = @import("../../iteration.zig").Initial;
pub const UpdateScope = enum { None, Projected, Ordinary };
const Self = @This();

const Parameters = struct {
    previous: [2][]const u8 = undefined,
    flags: [5]bool = @splat(false),
    mutable: [2]bool = @splat(false),
    context: ?state_scope.Frame(.Iteration) = null,
};

lowering: *Lower,
id: ir.ExprId,
iteration: ir.Iteration,
mode: Mode,
consumer: ?Consumer,
body: Context.Statements,
initial: Initial = std.mem.zeroes(Initial),
context: Context = undefined,
initial_scope: ?state_scope.Frame(.Iteration) = null,
guard_name: ?[]const u8 = null,
representation: @typeInfo(Represented).error_union.payload = null,
fields: ?@import("../../iteration.zig").Projection = null,
parameters: Parameters = .{},
step_scope: union(UpdateScope) {
    None,
    Projected: state_scope.Frame(.Projected),
    Ordinary: state_scope.Frame(.Deferred),
} = .None,
pub fn create(lowering: *Lower, id: ir.ExprId, iteration: ir.Iteration, mode: Mode, consumer: ?Consumer) Self {
    return .{
        .lowering = lowering,
        .id = id,
        .iteration = iteration,
        .mode = mode,
        .consumer = consumer,
        .body = statements(lowering),
    };
}

pub fn statements(lowering: *Lower) Context.Statements {
    return lowering.builder.statementSequence(lowering.workspace);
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

pub fn release(self: *Self) void {
    self.restoreUpdate();

    if (self.initial_scope) |saved| saved.restore();

    self.restoreGuardName();
    restoreParameterContext(self);

    if (self.parameters.flags[0]) {
        if (self.parameters.flags[1]) _ = self.lowering.state_symbols.remove(self.iteration.condition_parameter);
        if (self.parameters.flags[2]) _ = self.lowering.state_symbols.remove(self.iteration.parameter);
        if (self.parameters.flags[3]) _ = self.lowering.stack_symbols.remove(self.iteration.condition_parameter);
        if (self.parameters.flags[4]) _ = self.lowering.stack_symbols.remove(self.iteration.parameter);

        self.lowering.names[@backingInt(self.iteration.parameter)] = self.parameters.previous[1];
        self.lowering.names[@backingInt(self.iteration.condition_parameter)] = self.parameters.previous[0];

        const cond_idx = @backingInt(self.iteration.condition_parameter);
        const step_idx = @backingInt(self.iteration.parameter);

        if (cond_idx < self.lowering.mutable_symbols.len) self.lowering.mutable_symbols[cond_idx] = self.parameters.mutable[0];
        if (step_idx < self.lowering.mutable_symbols.len) self.lowering.mutable_symbols[step_idx] = self.parameters.mutable[1];
    }

    if (self.representation) |saved| saved.restore();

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
    if (self.parameters.context) |saved| {
        saved.restore();

        self.parameters.context = null;
    }
}

pub const Preparation = struct {
    const Frame = Owner;
    const scope = @import("../../state_value/root.zig").Scope;
    const Error = Lower.Error;

    pub fn setLoopInitialScope(frame: *Frame, active: bool) void {
        if (active) {
            frame.initial_scope = scope.activate(frame.lowering, .Iteration, .{ .iteration_value = &frame.context });
        } else {
            frame.initial_scope.?.restore();

            frame.initial_scope = null;
        }
    }

    pub fn enterLoopRepresentation(frame: *Frame) Error!void {
        frame.representation = try @import("../../state_value/root.zig").enter(frame.lowering);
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
};
