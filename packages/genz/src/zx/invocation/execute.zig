const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const Sequence = @import("../../node/blocks.zig").Sequence;
const publication = @import("../construction/publication.zig");
const Ast = @import("execution_abi").layouts.@"zig:ast_rows";
const Operation = @FieldType(@FieldType(ir.ExpressionRow, "value"), "call");
const entry = @import("generated_lower_invocation");
const Input = std.meta.Child(entry.Input);
const Error = Lower.Error;
const PlanInput = std.meta.Child(@FieldType(Input, "policy"));
const requests = @import("../functions/requests.zig");

pub fn planned(self: *Lower, invocation: Operation) Error!node.ExpressionId {
    return value(self, null, invocation, null);
}

pub fn value(lowering: *Lower, body: ?*Sequence, operation: Operation, pointer: ?bool) Error!node.ExpressionId {
    var scratch = std.heap.ArenaAllocator.init(lowering.workspace);
    var buffer: [512]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const output = try execute(lowering, memory.allocator(), operation, body != null, pointer);

    if (body) |sequence| {
        for (output.parts) |span| try sequence.append(publication.unpackSpan(span));
        try sequence.append(publication.unpackSpan(output.last));
    }

    return @fromBackingInt(output.expression);
}

pub fn borrowed(allocator: std.mem.Allocator, lowering: *Lower, operation: Operation) Error!Ast.StateConversion {
    const output = try execute(lowering, allocator, operation, true, false);

    return .{ .root = output.expression, .parts = output.parts, .last = output.last };
}

fn execute(self: *Lower, allocator: std.mem.Allocator, invocation: Operation, borrowed_argument: bool, pointer: ?bool) Error!entry.Output {
    const index = @backingInt(invocation.function);
    const functions = &self.program.functions;
    const input_type = functions.input_types[index];
    const output_type = functions.output_types[index];
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(PlanInput, "types")), self.program.types);
    const argument = @backingInt(invocation.argument);
    const cache = argumentCache(self, std.meta.Child(@FieldType(PlanInput, "cache")), invocation.argument);

    const source: PlanInput = .{
        .types = &types,
        .cache = &cache,
        .input = input_type,
        .output = output_type,
        .input_query = zx.columns.view(@FieldType(PlanInput, "input_query"), self.state_plan.queries[input_type]),
        .output_query = zx.columns.view(@FieldType(PlanInput, "output_query"), self.state_plan.queries[output_type]),
        .argument_kind = zx.columns.view(@FieldType(PlanInput, "argument_kind"), self.program.expressions.kinds[argument]),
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

    const ast_writer = publication.Writer.init(self);
    const writer = ast_writer.bind();
    const reference = requests.referenceSource(self, invocation.function, .regular);
    const ExpressionView = std.meta.Child(std.meta.Child(@FieldType(Input, "tuple_expressions")));
    const tuple = if (pointer == null and source.expand_tuple) zx.columns.borrow(ExpressionView, @as(*const ir.ExpressionTable, &self.program.expressions)) else undefined;

    const input: Input = .{
        .frame = @ptrCast(self),
        .writer = @ptrCast(&writer),
        .reference = zx.columns.pointer(@FieldType(Input, "reference"), &reference),
        .operand = argument,
        .operand_type = self.program.expressions.types[argument],
        .policy = &source,
        .tuple_expressions = if (pointer == null and source.expand_tuple) &tuple else null,
        .selected = self.state_plan.selected,
        .borrowed = borrowed_argument,
        .pointer = pointer,
        .store = if (pointer == null and invocation.stores.len != 0) &.{
            .writer = @ptrCast(&writer),
            .frame = @ptrCast(self),
            .mapping = invocation.stores,
            .readable = functions.stores[index].readable,
            .store_count = self.program.stores.count(),
            .pending_name = self.pending_name,
        } else null,
    };

    const Operand = requests.Publisher.Operand;
    var publisher: requests.Publisher = .{ .lowering = self, .allocator = allocator };
    var operand: Operand.State = &publisher.operand.record;

    @field(publisher, Operand.slot) = &operand;

    const output = entry.executeIn(allocator, &input, &publisher) catch |err| return publication.failure(err);

    self.uses_context = self.uses_context or output.uses_context;

    return output;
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
        const expressions = zx.columns.borrow(std.meta.Child(@FieldType(Materialization, "expressions")), @as(*const ir.ExpressionTable, &self.program.expressions));
        const cache = argumentCache(self, std.meta.Child(@FieldType(Materialization, "cache")), @fromBackingInt(id));
        const ast_writer = publication.Writer.init(self);
        const writer = ast_writer.bind();

        const input: Materialization = .{
            .lowering = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .expressions = &expressions,
            .cache = &cache,
            .value_functions = self.value_functions,
            .constructed_outputs = self.constructed_outputs,
            .id = id,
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
