const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const Sequence = @import("../../node/blocks.zig").Sequence;
const publication = @import("../construction/publication.zig");
const Ast = @import("execution_abi").layouts.@"zig:ast_rows";
const evaluation = @import("../expressions/evaluate.zig");
const Operation = @FieldType(@FieldType(ir.ExpressionRow, "value"), "call");
const entry = @import("generated_lower_invocation");
const Input = std.meta.Child(entry.Input);
const value_planner = @import("generated_value_call_plan");
const Error = Lower.Error;
const Api = evaluation.Api;
const Target = std.meta.Child(@FieldType(Input, "target"));
const Reference = @FieldType(Target, "reference");
const requests = @import("../functions/requests.zig");
const Store = std.meta.Child(std.meta.Child(@FieldType(Input, "store")));

fn regular(lowering: *Lower, operation: Operation, plan: Regular) Error!node.ExpressionId {
    const argument: Api.CallArgument = switch (plan.argument) {
        .ExternalTuple => .Tuple,
        .ScalarBorrow => .Borrow,
        .StateBorrow, .StatePointer, .Value => .Value,
    };

    const function_id = @backingInt(operation.function);
    const function = requests.referenceSource(lowering, operation.function, .regular);

    const target: Target = .{
        .reference = zx.columns.pointer(Reference, &function),
        .io = plan.io,
        .process = plan.process,
        .value = null,
    };

    const store: Store = if (plan.stores) .{
        .writer = @ptrCast(lowering),
        .frame = @ptrCast(lowering),
        .mapping = operation.stores,
        .readable = lowering.program.functions.stores[function_id].readable,
        .store_count = lowering.program.stores.count(),
        .pending_name = lowering.pending_name,
    } else undefined;

    const input: Input = .{
        .frame = @ptrCast(lowering),
        .writer = @ptrCast(lowering),
        .target = &target,
        .operand = @backingInt(operation.argument),
        .operand_type = @backingInt(lowering.program.expression(operation.argument).type_id),
        .input_type = lowering.program.functions.input_types[function_id],
        .output_type = lowering.program.functions.output_types[function_id],
        .argument = argument,
        .adapt = switch (plan.argument) {
            .StateBorrow => .Borrow,
            .StatePointer => .Pointer,
            else => null,
        },
        .clip = false,
        .store = if (plan.stores) &store else null,
        .convert = if (plan.convert_output) .Value else null,
        .finish = true,
        .unwrap_empty = true,
    };

    var scratch = std.heap.ArenaAllocator.init(lowering.workspace);
    var buffer: [512]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const output = try run(lowering, memory.allocator(), &input);

    return @fromBackingInt(output.expression);
}

pub fn value(lowering: *Lower, body: ?*Sequence, operation: Operation, pointer: bool) Error!node.ExpressionId {
    var scratch = std.heap.ArenaAllocator.init(lowering.workspace);
    var buffer: [512]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const output = try runValue(lowering, memory.allocator(), operation, body != null, pointer);

    if (body) |sequence| {
        for (output.parts) |span| try sequence.append(publication.unpackSpan(span));
        try sequence.append(publication.unpackSpan(output.last));
    }

    return @fromBackingInt(output.expression);
}

pub fn borrowed(allocator: std.mem.Allocator, lowering: *Lower, operation: Operation) Error!*const Ast.StateConversion {
    const output = try runValue(lowering, allocator, operation, true, false);
    const result = try allocator.create(Ast.StateConversion);
    result.* = .{ .root = output.expression, .parts = output.parts, .last = output.last };

    return result;
}

fn runValue(lowering: *Lower, allocator: std.mem.Allocator, operation: Operation, borrowed_argument: bool, pointer: bool) Error!entry.Output {
    const plan = valuePlan(lowering, operation, borrowed_argument, pointer);
    const function_id = @backingInt(operation.function);
    const function = requests.referenceSource(lowering, operation.function, if (plan.variant == .Regular) .regular else .value);

    const argument: Api.CallArgument = switch (plan.argument) {
        .BorrowObject => .Borrow,
        .StackObject => .Stack,
        .Value => .Value,
    };

    const target: Target = .{
        .reference = zx.columns.pointer(Reference, &function),
        .io = false,
        .process = false,
        .value = &.{
            .result = @fromBackingInt(@backingInt(plan.result)),
            .legacy = plan.legacy,
            .legacy_deref = plan.legacy_deref,
        },
    };

    const input: Input = .{
        .frame = @ptrCast(lowering),
        .writer = @ptrCast(lowering),
        .target = &target,
        .operand = @backingInt(operation.argument),
        .operand_type = @backingInt(lowering.program.expression(operation.argument).type_id),
        .input_type = lowering.program.functions.input_types[function_id],
        .output_type = lowering.program.functions.output_types[function_id],
        .argument = argument,
        .adapt = switch (plan.input_mode) {
            .Keep => null,
            .Borrow => .Borrow,
            .Value => .Value,
        },
        .clip = plan.clip,
        .store = null,
        .convert = switch (plan.return_mode) {
            .Keep => null,
            .Borrow => .Borrow,
            .Layout => .Layout,
            .Pointer => .Pointer,
            .Construct => .Construct,
        },
        .finish = !borrowed_argument,
        .unwrap_empty = false,
    };

    return run(lowering, allocator, &input);
}

fn run(lowering: *Lower, allocator: std.mem.Allocator, input: entry.Input) Error!entry.Output {
    const publisher: requests.Publisher = .{ .lowering = lowering };
    const output = entry.executeIn(allocator, input, publisher) catch |err| return publication.failure(err);

    lowering.uses_context = lowering.uses_context or output.uses_context;

    return output;
}

const RegularArgument = if (@import("genz_options").generated_analysis)
    @FieldType(std.meta.Child(@import("generated_lower_planned_call").Output), "argument")

else
    enum { Value, ExternalTuple, ScalarBorrow, StateBorrow, StatePointer };

const Regular = struct {
    argument: RegularArgument,
    convert_output: bool,
    stores: bool,
    io: bool,
    process: bool,
};

pub fn planned(self: *Lower, invocation: Operation) Error!node.ExpressionId {
    const planner = @import("generated_lower_planned_call");
    const PlanInput = std.meta.Child(planner.Input);
    const Types = std.meta.Child(@FieldType(PlanInput, "types"));
    const Cache = std.meta.Child(@FieldType(PlanInput, "cache"));
    const index = @backingInt(invocation.function);
    const functions = &self.program.functions;
    const input_type = functions.input_types[index];
    const output_type = functions.output_types[index];
    const types: Types = .{ .kinds = self.program.types.kinds, .first = self.program.types.first };

    const cache: Cache = .{
        .count = self.cache.state.count,
        .metadata = self.cache.state.metadata.items,
        .keys = self.cache.state.keys.items,
        .key = @backingInt(invocation.argument),
    };

    const source: PlanInput = .{
        .types = &types,
        .cache = &cache,
        .input = input_type,
        .output = output_type,
        .input_query = zx.columns.view(@FieldType(PlanInput, "input_query"), self.state_plan.queries[input_type]),
        .output_query = zx.columns.view(@FieldType(PlanInput, "output_query"), self.state_plan.queries[output_type]),
        .argument_kind = zx.columns.view(@FieldType(PlanInput, "argument_kind"), self.program.expressions.kinds[@backingInt(invocation.argument)]),
        .expand_tuple = functions.native_modules[index] != null and functions.native_tuples[index],
        .active = self.state_active,
        .allows_allocation = self.allows_allocation,
        .function = index,
        .value_functions = self.value_functions,
        .constructed_outputs = self.constructed_outputs,
        .pure_functions = self.pure_functions,
        .local_functions = self.local_functions,
        .fresh_outputs = self.fresh_outputs,
        .io_functions = self.io_functions,
        .process_functions = self.process_functions,
        .stores = invocation.stores.len,
    };

    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [512]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const decision = planner.executeValue(memory.allocator(), &source) catch |err| return switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        else => unreachable,
    };

    return switch (decision.route) {
        .Value => @import("../value_call/root.zig").invocation(self, invocation),
        .Pointer => @import("../value_call/root.zig").pointerInvocation(self, invocation),
        .Regular, .RegularRepresented => regular(self, invocation, .{
            .argument = decision.argument,
            .convert_output = decision.convert_output,
            .stores = decision.stores,
            .io = decision.io,
            .process = decision.process,
        }),
    };
}

fn valuePlan(self: *const Lower, call: Operation, borrowed_argument: bool, pointer: bool) @typeInfo(@typeInfo(@TypeOf(value_planner.executeValue)).@"fn".return_type.?).error_union.payload {
    const PlanInput = std.meta.Child(value_planner.Input);
    const index = @backingInt(call.function);
    const input_type = self.program.functions.input_types[index];
    const output_type = self.program.functions.output_types[index];
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(PlanInput, "types")), self.program.types);
    const cached = argumentCache(self, std.meta.Child(@FieldType(PlanInput, "cache")), call.argument);

    const input: PlanInput = .{
        .types = &types,
        .cache = &cached,
        .input = input_type,
        .output = output_type,
        .input_query = zx.columns.view(@FieldType(PlanInput, "input_query"), self.state_plan.queries[input_type]),
        .output_query = zx.columns.view(@FieldType(PlanInput, "output_query"), self.state_plan.queries[output_type]),
        .argument_kind = zx.columns.view(@FieldType(PlanInput, "argument_kind"), self.program.expressions.kinds[@backingInt(call.argument)]),
        .active = self.state_active,
        .allows_allocation = self.allows_allocation,
        .borrowed = borrowed_argument,
        .pointer = pointer,
    };

    var fixed = std.heap.FixedBufferAllocator.init(&.{});

    return zx.columns.invoke(value_planner.executeValue, fixed.allocator(), &input) catch @panic("invalid value call policy");
}

fn argumentCache(self: *const Lower, comptime CacheView: type, id: ir.ExprId) CacheView {
    return .{
        .count = self.cache.state.count,
        .metadata = self.cache.state.metadata.items,
        .keys = self.cache.state.keys.items,
        .key = @backingInt(id),
    };
}
