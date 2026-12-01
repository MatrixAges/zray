const ir = @import("zx").ir;
const Lower = @import("../lower.zig");
const layout = @import("types_seed.zig");
const analysis = @import("seed.zig");
const consumers = @import("../iteration_consumer.zig");
const Mode = @import("../iteration.zig").Mode;
const Selection = @import("../iteration_layout.zig").SelectionPlan.Selection;

pub fn choose(self: *Lower, id: ir.ExprId, iteration: ir.Iteration, mode: Mode, consumer: ?consumers.Consumer, projected_output: bool) Lower.Error!Selection {
    const roots = &.{ iteration.condition, iteration.body };
    const pure = try analysis.analyze(self.allocator, self.program, roots, self.pure_functions, false, null);
    const local_calls = pure or try analysis.analyze(self.allocator, self.program, roots, self.local_functions, false, null);
    const type_id = self.program.expression(id).type_id;
    const deep_candidate = !self.state_active and (projected_output or mode == .discard) and pure and !layout.flat(self.program, type_id) and layout.represented(self.program, type_id);
    const deep = deep_candidate and try analysis.analyze(self.allocator, self.program, roots, self.identity_free_functions, true, null);
    const scalar_result = if (consumer) |selected| @import("../types.zig").Scalar.check(self.program.types, self.program.expression(selected.result).type_id) else false;
    const abi_state = !self.state_active and scalar_result and layout.scalarProduct(self.program, type_id) and try analysis.analyze(self.allocator, self.program, roots, self.identity_free_functions, true, null);
    const selected_state = !deep and !abi_state and self.state_plan.represented(self.program, type_id) and (self.state_active or local_calls);
    const stack = !deep and (selected_state or ((local_calls or try analysis.shallow(self.allocator, self.program, iteration)) and layout.aggregate(self.program, type_id)));

    if (mode == .value and !stack and layout.aggregate(self.program, type_id)) return .{ .representation = .dereference };
    if (mode == .consume and !stack and !deep) return .{ .representation = .reject };
    if (consumer) |selected| if (!deep and !consumers.projection(self.program, selected.result, selected.symbol)) return .{ .representation = .reject };

    return .{
        .representation = if (deep) .deep else if (selected_state) .state else if (stack) .stack else .plain,
        .pure = pure,
        .direct_initial = deep and try analysis.analyze(self.allocator, self.program, &.{iteration.initial}, self.identity_free_functions, true, null),
    };
}
