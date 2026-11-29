const std = @import("std");
const ir = @import("zx").ir;
const Lower = @import("lower.zig");
const File = @This();

pub fn flat(lowering: *const @import("lower.zig"), id: ir.TypeId) bool {
    if (!@import("genz_options").generated_analysis) return @import("iteration_layout/types_seed.zig").flat(lowering.program, id);

    return Generated.query(lowering.layout_types[@backingInt(id)], .Flat);
}

pub fn aggregate(lowering: *const @import("lower.zig"), id: ir.TypeId) bool {
    if (!@import("genz_options").generated_analysis) return @import("iteration_layout/types_seed.zig").aggregate(lowering.program, id);

    return Generated.query(lowering.layout_types[@backingInt(id)], .Aggregate);
}

pub fn represented(lowering: *const @import("lower.zig"), id: ir.TypeId) bool {
    if (!@import("genz_options").generated_analysis) return @import("iteration_layout/types_seed.zig").represented(lowering.program, id);

    return Generated.query(lowering.layout_types[@backingInt(id)], .Represented);
}

pub fn eligible(allocator: std.mem.Allocator, program: ir.Program, iteration: ir.Iteration, functions: []const bool) std.mem.Allocator.Error!bool {
    return analyze(allocator, program, &.{ iteration.condition, iteration.body }, functions, false, null);
}

pub fn shallow(allocator: std.mem.Allocator, program: ir.Program, iteration: ir.Iteration) std.mem.Allocator.Error!bool {
    if (comptime !@import("genz_options").generated_analysis) return @import("iteration_layout/seed.zig").shallow(allocator, program, iteration);

    unreachable;
}

pub fn condition(allocator: std.mem.Allocator, program: ir.Program, iteration: ir.Iteration, functions: []const bool) std.mem.Allocator.Error!bool {
    return analyze(allocator, program, &.{iteration.condition}, functions, false, null);
}

pub fn forwarded(lowering: *const Lower, iteration: ir.Iteration) std.mem.Allocator.Error!?ir.ExprId {
    if (comptime !@import("genz_options").generated_analysis) return @import("iteration_layout/forwarded_seed.zig").select(lowering, iteration);

    unreachable;
}

pub fn abi(lowering: *const Lower, iteration: ir.Iteration, type_id: ir.TypeId) std.mem.Allocator.Error!bool {
    if (comptime !@import("genz_options").generated_analysis) {
        return @import("iteration_layout/types_seed.zig").scalarProduct(lowering.program, type_id) and
            try deep(lowering.allocator, lowering.program, iteration, lowering.identity_free_functions);
    }

    unreachable;
}

/// `safe` holds the `identity_free.functions` of the program.
pub fn deep(allocator: std.mem.Allocator, program: ir.Program, iteration: ir.Iteration, safe: []const bool) std.mem.Allocator.Error!bool {
    return analyze(allocator, program, &.{ iteration.condition, iteration.body }, safe, true, null);
}

/// `safe` holds the `identity_free.functions` of the program.
pub fn initialValue(allocator: std.mem.Allocator, program: ir.Program, value: ir.ExprId, safe: []const bool) std.mem.Allocator.Error!bool {
    return analyze(allocator, program, &.{value}, safe, true, null);
}

fn analyze(allocator: std.mem.Allocator, program: ir.Program, roots: []const ir.ExprId, functions: []const bool, deep_layout: bool, root: ?ir.TypeId) std.mem.Allocator.Error!bool {
    if (comptime !@import("genz_options").generated_analysis) return @import("iteration_layout/seed.zig").analyze(allocator, program, roots, functions, deep_layout, root);

    unreachable;
}

pub fn buffers(allocator: std.mem.Allocator, program: ir.Program, iteration: ir.Iteration, safe: []const bool, flags: []const @import("uniqueness/root.zig").Flags) std.mem.Allocator.Error!bool {
    if (comptime !@import("genz_options").generated_analysis) return false;

    _ = allocator;
    _ = program;
    _ = iteration;
    _ = safe;
    _ = flags;
    unreachable;
}

pub const Generated = struct {
    const zx = @import("zx");

    pub const Type = if (@import("genz_options").generated_analysis)
        std.meta.Child(@FieldType(std.meta.Child(@import("generated_function_facts").Output), "layout_types"))

    else
        u8;

    pub const Property = if (@import("genz_options").generated_analysis)
        @FieldType(std.meta.Child(@import("generated_layout_query").Input), "property")
    else
        u8;

    pub fn query(value: Type, property: Property) bool {
        const values = comptime queries();

        return values[@backingInt(value)][@backingInt(property)];
    }

    fn queries() [@typeInfo(Type).@"enum".field_names.len][@typeInfo(Property).@"enum".field_names.len]bool {
        const generated = @import("generated_layout_query");
        var values: [@typeInfo(Type).@"enum".field_names.len][@typeInfo(Property).@"enum".field_names.len]bool = undefined;

        for (std.enums.values(Type)) |value| {
            for (std.enums.values(Property)) |property| {
                const input: std.meta.Child(generated.Input) = .{ .value = value, .property = property };

                values[@backingInt(value)][@backingInt(property)] = zx.columns.invoke(generated.executeValue, std.heap.page_allocator, &input) catch unreachable;
            }
        }

        return values;
    }
};

pub const SelectionPlan = struct {
    const zx = @import("zx");
    const layout = File;
    const consumers = @import("iteration_consumer.zig");
    const failure = @import("construction/publication.zig").failure;
    const generated = @import("genz_options").generated_analysis;
    const Mode = @import("iteration.zig").Mode;
    pub const Initial = if (generated) std.meta.Child(@FieldType(std.meta.Child(@import("generated_lower_loop").Input), "initial_plan")) else @import("iteration/initial_seed.zig").Plan;
    pub const Representation = enum { plain, stack, state, deep, buffered, dereference, reject };

    pub const Selection = if (generated) struct {
        representation: Representation,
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
    const Facts = if (generated) std.meta.Child(@FieldType(Input, "facts")) else void;
    const Types = if (generated) std.meta.Child(@FieldType(Input, "types")) else void;

    pub fn choose(self: *Lower, id: ir.ExprId, iteration: ir.Iteration, mode: Mode, consumer: ?consumers.Consumer, projected_output: bool) Lower.Error!Selection {
        if (comptime !generated) {
            return @import("iteration_layout/select_seed.zig").choose(self, id, iteration, mode, consumer, projected_output);
        }

        const type_id = self.program.expression(id).type_id;

        const facts: Facts = .{
            .mode = switch (mode) {
                .reference => .Reference,
                .value => .Value,
                .discard => .Discard,
                .consume => .Consume,
            },
            .state_active = self.state_active,
            .consumer = consumer != null,
            .projected_output = projected_output,
            .flat = layout.flat(self, type_id),
            .represented = layout.represented(self, type_id),
            .aggregate = layout.aggregate(self, type_id),
            .state_represented = self.state_plan.represented(self.program, type_id),
            .buffer_candidate = self.plan.get(id).buffered,
            .scalar_result = if (consumer) |selected| @import("types.zig").Scalar.check(self.program.types, self.program.expression(selected.result).type_id) else false,
            .pure = null,
            .local = null,
            .forwarded = null,
            .buffered = null,
            .deep = null,
            .abi = null,
            .shallow = null,
            .projection = if (consumer) |selected| consumers.projection(self.program, selected.result, selected.symbol) else false,
            .initial = null,
        };

        const types = ir.TypeTable.borrow(Types, self.program.types);
        const expressions: *const ir.ExpressionTable = &self.program.expressions;

        const input: Input = .{
            .types = &types,
            .expressions = zx.columns.pointer(@FieldType(Input, "expressions"), expressions),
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
            .type_id = @backingInt(type_id),
            .state_type = @backingInt(self.program.expression(iteration.initial).type_id),
            .symbol_count = self.program.symbols.count(),
            .facts = &facts,
            .postcondition = iteration.postcondition,
        };

        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const decision = zx.columns.invoke(entry.executeValue, memory.allocator(), &input) catch |err| return failure(err);

        return .{
            .representation = switch (decision.action) {
                .Plain => .plain,
                .Stack => .stack,
                .State => .state,
                .Deep => .deep,
                .Buffered => .buffered,
                .Dereference => .dereference,
                .Reject => .reject,
                else => unreachable,
            },
            .forwarded = if (decision.forwarded) |origin| @fromBackingInt(origin) else null,
            .plan = zx.columns.view(Initial, decision),
        };
    }
};
