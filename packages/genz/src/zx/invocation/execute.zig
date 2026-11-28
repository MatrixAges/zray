const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const Sequence = @import("../../node/blocks.zig").Sequence;
const publication = @import("../construction/publication.zig");
const Ast = @import("execution_abi").layouts.@"zig:ast_rows";
const evaluation = @import("../expressions/evaluate.zig");
const Regular = @import("../regular_call/root.zig").Plan;
const Operation = @FieldType(@FieldType(ir.ExpressionRow, "value"), "call");
const entry = @import("generated_lower_invocation");
const Input = std.meta.Child(entry.Input);
const Error = Lower.Error;
const Api = evaluation.Api;
const Target = std.meta.Child(@FieldType(Input, "target"));
const Store = std.meta.Child(std.meta.Child(@FieldType(Input, "store")));

pub fn regular(lowering: *Lower, operation: Operation, plan: Regular) Error!node.ExpressionId {
    const argument: Api.CallArgument = switch (plan.argument) {
        .ExternalTuple => .Tuple,
        .ScalarBorrow => .Borrow,
        .StateBorrow, .StatePointer, .Value => .Value,
    };

    const function_id = @backingInt(operation.function);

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
        .target = &.{ .function_id = function_id, .io = plan.io, .process = plan.process, .value = null },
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
    const plan = @import("../value_call/policy.zig").invocation(lowering, operation, borrowed_argument, pointer);
    const function_id = @backingInt(operation.function);

    const argument: Api.CallArgument = switch (plan.argument) {
        .BorrowObject => .Borrow,
        .StackObject => .Stack,
        .Value => .Value,
    };

    const target: Target = .{
        .function_id = function_id,
        .io = false,
        .process = false,
        .value = &.{
            .regular = plan.variant == .Regular,
            .result = @intCast(@backingInt(plan.result)),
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
    const output = entry.executeIn(allocator, input) catch |err| return publication.failure(err);

    lowering.uses_context = lowering.uses_context or output.uses_context;

    return output;
}

pub fn emitLoweredCall(allocator: std.mem.Allocator, frame: *anyopaque, target: *const Ast.CallTarget, value_id: u32, store: ?u32) Error!*const Ast.StatementValue {
    const self = evaluation.borrow(frame);
    const function: ir.FunctionId = @fromBackingInt(target.function_id);
    const argument: node.ExpressionId = @fromBackingInt(value_id);
    const result = try allocator.create(Ast.StatementValue);

    result.* = if (target.value) |plan| try @import("../value_call/emission.zig").publish(self, .{
        .function = function,
        .value = argument,
        .plan = plan,
    }) else .{
        .root = @backingInt(try @import("../regular_call/emission.zig").lower(self, .{
            .function = function,
            .value = argument,
            .store = if (store) |id| @fromBackingInt(id) else null,
            .io = target.io,
            .process = target.process,
        })),
        .span = 0,
    };

    return result;
}
