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
const Tuple = std.meta.Child(std.meta.Child(@FieldType(Input, "tuple")));

fn regular(lowering: *Lower, operation: Operation, plan: Regular) Error!node.ExpressionId {
    const tuple_argument = plan.argument == .ExternalTuple;

    const argument: Api.CallArgument = switch (plan.argument) {
        .ExternalTuple => .Value,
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

    const ast_writer = publication.Writer.init(lowering);
    const writer = ast_writer.bind();

    const store: Store = if (plan.stores) .{
        .writer = @ptrCast(&writer),
        .frame = @ptrCast(lowering),
        .mapping = operation.stores,
        .readable = lowering.program.functions.stores[function_id].readable,
        .store_count = lowering.program.stores.count(),
        .pending_name = lowering.pending_name,
    } else undefined;

    const tuple_expressions = if (tuple_argument)
        zx.columns.borrow(std.meta.Child(@FieldType(Tuple, "expressions")), @as(*const ir.ExpressionTable, &lowering.program.expressions))

    else
        undefined;

    const tuple_types = if (tuple_argument)
        ir.TypeTable.borrow(std.meta.Child(@FieldType(Tuple, "types")), lowering.program.types)

    else
        undefined;

    const tuple: Tuple = .{
        .expressions = &tuple_expressions,
        .types = &tuple_types,
        .active = lowering.state_active,
        .selected = lowering.state_plan.selected,
    };

    const input: Input = .{
        .frame = @ptrCast(lowering),
        .writer = @ptrCast(&writer),
        .target = &target,
        .operand = @backingInt(operation.argument),
        .operand_type = @backingInt(lowering.program.expression(operation.argument).type_id),
        .input_type = lowering.program.functions.input_types[function_id],
        .output_type = lowering.program.functions.output_types[function_id],
        .argument = argument,
        .tuple = if (tuple_argument) &tuple else null,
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

pub fn borrowed(allocator: std.mem.Allocator, lowering: *Lower, operation: Operation) Error!Ast.StateConversion {
    const output = try runValue(lowering, allocator, operation, true, false);

    return .{ .root = output.expression, .parts = output.parts, .last = output.last };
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

    const ast_writer = publication.Writer.init(lowering);
    const writer = ast_writer.bind();

    const input: Input = .{
        .frame = @ptrCast(lowering),
        .writer = @ptrCast(&writer),
        .target = &target,
        .operand = @backingInt(operation.argument),
        .operand_type = @backingInt(lowering.program.expression(operation.argument).type_id),
        .input_type = lowering.program.functions.input_types[function_id],
        .output_type = lowering.program.functions.output_types[function_id],
        .argument = argument,
        .tuple = null,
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
    const Operand = requests.Publisher.Operand;
    var publisher: requests.Publisher = .{ .lowering = lowering, .allocator = allocator };
    var operand: Operand.State = &publisher.operand.record;

    @field(publisher, Operand.slot) = &operand;

    const output = entry.executeIn(allocator, input, &publisher) catch |err| return publication.failure(err);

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
        .Value => Value.invocation(self, invocation),
        .Pointer => Value.pointerInvocation(self, invocation),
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

pub const Value = struct {
    const generated = @import("genz_options").generated_analysis;
    const executeValueCall = value;
    const seed = @import("../value_call/seed.zig");
    pub const analysis = @import("../value_call/analysis.zig");
    pub const functions = analysis.functions;
    pub const containsDescendant = analysis.containsDescendant;

    pub fn expression(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId {
        if (!generated) return seed.expression(self, id);

        return @import("../expressions/evaluate.zig").value(self, id);
    }

    pub fn invocation(self: *Lower, operation: Operation) Lower.Error!node.ExpressionId {
        if (!generated) return seed.invocation(self, operation);

        return executeValueCall(self, null, operation, false);
    }

    pub fn pointerInvocation(self: *Lower, operation: Operation) Lower.Error!node.ExpressionId {
        if (!generated) return seed.pointerInvocation(self, operation);

        return executeValueCall(self, null, operation, true);
    }
    pub fn borrowInvocation(self: *Lower, body: if (generated) *Sequence else *std.ArrayList(node.Statement), operation: Operation) Lower.Error!node.ExpressionId {
        if (!generated) return seed.borrowInvocation(self, body, operation);

        return executeValueCall(self, body, operation, false);
    }
};

pub const BorrowedArgument = struct {
    const StateConversion = Ast.StateConversion;
    const BorrowedOperand = Ast.BorrowedOperand;
    const generated = @import("genz_options").generated_analysis;

    pub fn borrow(self: *Lower, body: anytype, id: ir.ExprId) Error!node.ExpressionId {
        if (comptime !generated) return @import("../value_call/argument_seed.zig").borrow(self, body, id);

        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [512]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const output = try lowerArgument(memory.allocator(), self, @backingInt(id));

        for (output.parts) |span| try body.append(publication.unpackSpan(span));
        try body.append(publication.unpackSpan(output.last));

        return @fromBackingInt(output.root);
    }
    fn lowerOperand(allocator: std.mem.Allocator, self: *Lower, request: anytype) Error!BorrowedOperand {
        if (request.mode == .Local) {
            var body = self.builder.statementSequence(allocator);
            const local = try @import("../value_call/locals.zig").optionalCall(self, &body, @fromBackingInt(request.bound.?), @fromBackingInt(request.id), @fromBackingInt(request.boundary.?));

            return .{
                .root = if (local) |root| @backingInt(root) else 0,
                .parts = body.parts.items,
                .last = body.last,
                .prepared = local != null,
            };
        }

        const converted = switch (request.mode) {
            .Auto => try lowerArgument(allocator, self, request.id),
            .Object => try materializeBorrowedObject(allocator, self, request.id),
            .BindCall => try emitBorrowedCall(allocator, self, request.id, request.bound.?),
            .Local => unreachable,
        };

        return .{ .root = converted.root, .parts = converted.parts, .last = converted.last, .prepared = true };
    }
    pub fn Receipt(comptime routine: type) type {
        const slot_name = requestSlot(routine);
        const Bound = std.meta.Child(@FieldType(routine.zx_pending, slot_name));

        return struct {
            const Self = @This();
            pub const slot = slot_name;
            pub const State = Bound;

            record: std.meta.Child(State) = .{
                .operand_request = null,
                .root = 0,
                .parts = &.{},
                .last = 0,
                .prepared = false,
            },
            pub fn publish(self: *Self, allocator: std.mem.Allocator, lowering: *Lower, next: State) Error!State {
                const converted = try lowerOperand(allocator, lowering, next.operand_request.?);

                self.record = .{
                    .operand_request = null,
                    .root = converted.root,
                    .parts = converted.parts,
                    .last = converted.last,
                    .prepared = converted.prepared,
                };

                return &self.record;
            }
        };
    }
    fn requestSlot(comptime routine: type) []const u8 {
        inline for (@typeInfo(routine.zx_pending).@"struct".field_names) |slot| {
            const Shape = std.meta.Child(std.meta.Child(@FieldType(routine.zx_pending, slot)));

            if (@hasField(Shape, "operand_request")) return slot;
        }

        unreachable;
    }

    fn ArgumentHost(comptime routine: type) type {
        const Operand = Receipt(routine);
        const count = @typeInfo(routine.zx_pending).@"struct".field_names.len;

        return struct {
            const Self = @This();
            lowering: *Lower,
            allocator: std.mem.Allocator,
            operand: Operand = .{},
            store_0: *Operand.State = undefined,
            store_1: if (count == 2) *Operand.State else void = undefined,
            pub fn commit(self: *Self, pending: routine.zx_pending) Error!void {
                inline for (@typeInfo(routine.zx_pending).@"struct".field_names) |slot| {
                    if (@field(pending, slot)) |next| {
                        if (comptime std.mem.eql(u8, slot, Operand.slot)) {
                            @field(self, slot).* = try self.operand.publish(self.allocator, self.lowering, next);
                        } else {
                            try self.lowering.cache.put(self.lowering.allocator, @fromBackingInt(next.id), @fromBackingInt(next.value));
                        }
                    }
                }
            }
        };
    }

    fn lowerArgument(allocator: std.mem.Allocator, self: *Lower, id: u32) Error!StateConversion {
        const routine = @import("generated_materialize_borrowed_argument");
        const Materialization = std.meta.Child(routine.Input);
        const Routing = std.meta.Child(@FieldType(Materialization, "route"));
        const row = id;
        const expressions = &self.program.expressions;
        const callee = expressions.callee(row);

        const cache: std.meta.Child(@FieldType(Routing, "cache")) = .{
            .count = self.cache.state.count,
            .metadata = self.cache.state.metadata.items,
            .keys = self.cache.state.keys.items,
            .key = row,
        };

        const route: Routing = .{
            .cache = &cache,
            .kind = zx.columns.view(@FieldType(Routing, "kind"), expressions.kinds[row]),
            .callee = if (callee) |function| @backingInt(function) else null,
            .value_functions = self.value_functions,
            .constructed_outputs = self.constructed_outputs,
        };

        const operand: ?u32 = if (expressions.kinds[row] == .Call)
            @backingInt(self.program.expression(@fromBackingInt(id)).value.call.argument)
        else
            null;

        const items: []const u32 = if (expressions.kinds[row] == .Tuple)
            @ptrCast(self.program.expression(@fromBackingInt(id)).value.tuple)
        else
            &.{};

        const ast_writer = publication.Writer.init(self);
        const writer = ast_writer.bind();

        const input: Materialization = .{
            .lowering = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .route = &route,
            .id = row,
            .type_id = expressions.types[row],
            .operand = operand,
            .items = items,
            .state_active = self.state_active,
            .queries = zx.columns.slice(@FieldType(Materialization, "queries"), self.state_plan.queries),
        };

        const Operand = Receipt(routine);
        var host: ArgumentHost(routine) = .{ .lowering = self, .allocator = allocator };
        var state: Operand.State = &host.operand.record;

        @field(host, Operand.slot) = &state;

        const output = routine.executeIn(allocator, &input, &host) catch |err| return publication.failure(err);

        return .{ .root = output.root, .parts = output.parts, .last = output.last };
    }
    fn emitBorrowedCall(allocator: std.mem.Allocator, self: *Lower, id: u32, operand: u32) Error!StateConversion {
        const invocation = self.program.expression(@fromBackingInt(id)).value.call;
        const scope = @import("../state_value/root.zig").enterBorrowed(self);

        defer scope.restore();

        const cached = try self.cache.bind(self.allocator, invocation.argument, @fromBackingInt(operand));

        defer cached.restore();

        return borrowed(allocator, self, invocation);
    }
    fn materializeBorrowedObject(allocator: std.mem.Allocator, self: *Lower, id: u32) Error!StateConversion {
        const expression = self.program.expression(@fromBackingInt(id));
        const source = expression.value.object;
        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: @TypeOf(self.cache).SnapshotBuffer = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const temporary = memory.allocator();
        const saved = try self.cache.snapshot(temporary, source.evaluation);

        defer self.cache.restore(self.allocator, source.evaluation, saved);

        const routine = @import("generated_materialize_borrowed_object");
        const Materialization = std.meta.Child(routine.Input);
        const ast_writer = publication.Writer.init(self);
        const writer = ast_writer.bind();

        const input: Materialization = .{
            .lowering = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .type_id = @backingInt(expression.type_id),
            .evaluation = @ptrCast(source.evaluation),
            .fields = source.fields.values[0..source.fields.len],
            .field_indices = source.fields.indices[0..source.fields.len],
            .field_names = self.program.typeOf(expression.type_id).object.names,
            .state_active = self.state_active,
            .queries = zx.columns.slice(@FieldType(Materialization, "queries"), self.state_plan.queries),
            .expression_types = self.program.expressions.types,
            .cache_reads = self.cache_reads,
        };

        const Operand = Receipt(routine);
        var host: ArgumentHost(routine) = .{ .lowering = self, .allocator = allocator };
        var state: Operand.State = &host.operand.record;

        @field(host, Operand.slot) = &state;

        const output = routine.executeIn(allocator, &input, &host) catch |err| return publication.failure(err);

        return .{ .root = output.root, .parts = output.parts, .last = output.last };
    }
};
