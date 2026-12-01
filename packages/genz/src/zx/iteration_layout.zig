const std = @import("std");
const ir = @import("zx").ir;
const Lower = @import("lower.zig");

pub fn aggregate(lowering: *const Lower, id: ir.TypeId) bool {
    return @import("iteration_layout/types_seed.zig").aggregate(lowering.program, id);
}

pub fn represented(lowering: *const Lower, id: ir.TypeId) bool {
    return @import("iteration_layout/types_seed.zig").represented(lowering.program, id);
}

pub const Generated = struct {
    pub const Type = if (@import("genz_options").generated_analysis)
        std.meta.Child(@FieldType(SelectionPlan.Input, "layouts"))
    else
        u8;
};

pub const SelectionPlan = struct {
    const zx = @import("zx");
    const consumers = @import("iteration_consumer.zig");
    const failure = @import("construction/publication.zig").failure;
    const generated = @import("genz_options").generated_analysis;
    const Mode = @import("iteration.zig").Mode;
    pub const Initial = if (generated) std.meta.Child(@FieldType(std.meta.Child(@import("generated_lower_loop").Input), "initial_plan")) else @import("iteration/initial_seed.zig").Plan;
    pub const Representation = enum { plain, stack, state, deep, dereference, reject };

    pub const Selection = if (generated) struct {
        admission: @FieldType(std.meta.Child(entry.Output), "admission"),
        forwarded: ?ir.ExprId,
        plan: Initial,
    } else struct {
        representation: Representation,
        forwarded: ?ir.ExprId = null,
        pure: bool = false,
        direct_initial: bool = false,
    };

    const entry = if (generated) @import("generated_execute_loop_layout") else void;
    const Input = if (generated) std.meta.Child(entry.Input) else void;
    const Types = if (generated) std.meta.Child(@FieldType(Input, "types")) else void;

    pub fn choose(self: *Lower, id: ir.ExprId, iteration: ir.Iteration, mode: Mode, consumer: ?consumers.Consumer, projected_output: bool) Lower.Error!Selection {
        if (comptime !generated) {
            return @import("iteration_layout/select_seed.zig").choose(self, id, iteration, mode, consumer, projected_output);
        }

        const types = ir.TypeTable.borrow(Types, self.program.types);
        const expressions: *const ir.ExpressionTable = &self.program.expressions;

        const input: Input = .{
            .types = &types,
            .expressions = zx.columns.pointer(@FieldType(Input, "expressions"), expressions),
            .layouts = zx.columns.slice(@FieldType(Input, "layouts"), self.layout_types),
            .state_queries = zx.columns.slice(@FieldType(Input, "state_queries"), self.state_plan.queries),
            .function_inputs = zx.columns.slice(@FieldType(Input, "function_inputs"), self.program.functions.input_types),
            .function_outputs = zx.columns.slice(@FieldType(Input, "function_outputs"), self.program.functions.output_types),
            .pure_functions = self.pure_functions,
            .local_functions = self.local_functions,
            .value_functions = self.value_functions,
            .identity_free_functions = self.identity_free_functions,
            .flags = std.mem.sliceAsBytes(self.plan.flags),
            .condition = @backingInt(iteration.condition),
            .body = @backingInt(iteration.body),
            .initial = @backingInt(iteration.initial),
            .parameter = @backingInt(iteration.parameter),
            .condition_parameter = @backingInt(iteration.condition_parameter),
            .subject = @backingInt(id),
            .symbol_count = self.program.symbols.count(),
            .mode = @fromBackingInt(@intCast(@backingInt(mode))),
            .state_active = self.state_active,
            .fields_allowed = self.loop_fields == null and self.iteration_value == null and self.capture == null,
            .consumer = if (consumer) |selected| &.{ .symbol = @backingInt(selected.symbol), .result = @backingInt(selected.result) } else null,
            .postcondition = iteration.postcondition,
        };

        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const decision = zx.columns.invoke(entry.executeValue, memory.allocator(), &input) catch |err| return failure(err);

        return .{
            .admission = decision.admission,
            .forwarded = if (decision.forwarded) |origin| @fromBackingInt(origin) else null,
            .plan = zx.columns.view(Initial, decision),
        };
    }
};
