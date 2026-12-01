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
const PlanInput = std.meta.Child(@FieldType(Input, "source"));
const StoreSource = std.meta.Child(@FieldType(Input, "store"));
const requests = @import("../functions/requests.zig");

pub fn value(lowering: *Lower, body: ?*Sequence, operation: anytype, pointer: ?bool) Error!node.ExpressionId {
    var scratch = std.heap.ArenaAllocator.init(lowering.workspace);
    var buffer: [512]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const output = (try execute(lowering, memory.allocator(), operation, body != null, pointer)).?;

    if (body) |sequence| {
        for (output.parts) |span| try sequence.append(publication.unpackSpan(span));
        try sequence.append(publication.unpackSpan(output.last));
    }

    return @fromBackingInt(output.root);
}

fn execute(self: *Lower, allocator: std.mem.Allocator, request: anytype, borrowed_argument: bool, pointer: ?bool) Error!?Ast.StateConversion {
    const local = @hasField(@TypeOf(request), "local");
    const direct = @TypeOf(request) == Operation;
    const functions = &self.program.functions;
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(PlanInput, "types")), self.program.types);

    const source: PlanInput = .{
        .types = &types,
        .cache = &self.cache.view(std.meta.Child(@FieldType(PlanInput, "cache"))),
        .signatures = &zx.columns.borrow(std.meta.Child(@FieldType(PlanInput, "signatures")), @as(*const ir.FunctionTable, functions)),
        .queries = zx.columns.slice(@FieldType(PlanInput, "queries"), self.state_plan.queries),
        .active = self.state_active,
        .allows_allocation = self.allows_allocation,
        .value_functions = self.value_functions,
        .constructed_outputs = self.constructed_outputs,
        .pure_functions = self.pure_functions,
        .local_functions = self.local_functions,
        .fresh_outputs = self.fresh_outputs,
        .io_functions = self.io_functions,
        .process_functions = self.process_functions,
    };

    const ast_writer = publication.Writer.init(self);
    const writer = ast_writer.bind();
    const ExpressionView = std.meta.Child(@FieldType(Input, "expressions"));

    const input: Input = .{
        .frame = @ptrCast(self),
        .writer = @ptrCast(&writer),
        .environment = &.{
            .modules = self.function_modules,
            .self_function = if (self.self_function) |id| @backingInt(id) else null,
            .local_regular = self.local_regular_function,
        },
        .source = &source,
        .expressions = &zx.columns.borrow(ExpressionView, @as(*const ir.ExpressionTable, &self.program.expressions)),
        .operation = if (direct) &.{
            .function = @backingInt(request.function),
            .operand = @backingInt(request.argument),
            .mapping = request.stores,
        } else null,
        .expression = if (direct or local) null else @backingInt(request.id),
        .local = if (local) &request.local else null,
        .selected = self.state_plan.selected,
        .borrowed = borrowed_argument,
        .pointer = pointer,
        .scratch = if (direct or local) null else self.scratchFor(request.id),
        .store = &.{
            .functions = zx.columns.slice(@FieldType(StoreSource, "functions"), functions.stores),
            .paths = self.program.stores.paths,
            .pending_name = self.pending_name,
        },
    };

    const Operand = requests.Publisher.Operand;
    var publisher: requests.Publisher = .{ .lowering = self, .allocator = allocator };
    var operand: Operand.State = &publisher.operand.record;

    @field(publisher, Operand.slot) = &operand;

    const output = (entry.executeIn(allocator, &input, &publisher) catch |err| return publication.failure(err)) orelse return null;

    self.uses_context = self.uses_context or output.uses_context;

    return zx.columns.view(Ast.StateConversion, output.value);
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
    const materialization = @import("generated_materialize_borrowed_argument");
    const Materialization = std.meta.Child(materialization.Input);
    const Object = std.meta.Child(std.meta.Child(@FieldType(Materialization, "object")));
    pub const borrow = @import("../value_call/argument_seed.zig").borrow;

    fn lowerOperand(allocator: std.mem.Allocator, self: *Lower, request: anytype) Error!BorrowedOperand {
        if (request.mode == .Local) {
            const Local = std.meta.Child(std.meta.Child(@FieldType(Input, "local")));

            const local: Local = .{
                .value = request.id,
                .boundary = request.boundary.?,
                .symbol = request.bound.?,
                .used = self.used,
                .flags = std.mem.sliceAsBytes(self.plan.flags),
                .scalar = self.entry_flags.scalar,
                .tasks = self.entry_flags.tasks,
            };

            const output = (try execute(self, allocator, .{ .local = local }, true, false)) orelse
                return .{ .root = 0, .parts = &.{}, .last = 0, .prepared = false };

            return .{ .root = output.root, .parts = output.parts, .last = output.last, .prepared = true };
        }

        const converted = switch (request.mode) {
            .Auto => try materialize(allocator, self, request.id, null),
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
    fn materialize(allocator: std.mem.Allocator, self: *Lower, id: u32, object: ?*const Object) Error!StateConversion {
        const expressions = zx.columns.borrow(std.meta.Child(@FieldType(Materialization, "expressions")), @as(*const ir.ExpressionTable, &self.program.expressions));
        const ast_writer = publication.Writer.init(self);
        const writer = ast_writer.bind();

        const input: Materialization = .{
            .lowering = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .expressions = &expressions,
            .cache = &self.cache.view(std.meta.Child(@FieldType(Materialization, "cache"))),
            .value_functions = self.value_functions,
            .constructed_outputs = self.constructed_outputs,
            .id = id,
            .state_active = self.state_active,
            .queries = zx.columns.slice(@FieldType(Materialization, "queries"), self.state_plan.queries),
            .object = object,
        };

        const Operand = Receipt(materialization);
        var host: ArgumentHost(materialization) = .{ .lowering = self, .allocator = allocator };
        var state: Operand.State = &host.operand.record;

        @field(host, Operand.slot) = &state;

        const output = materialization.executeIn(allocator, &input, &host) catch |err| return publication.failure(err);

        return .{ .root = output.root, .parts = output.parts, .last = output.last };
    }
    fn emitBorrowedCall(allocator: std.mem.Allocator, self: *Lower, id: u32, operand: u32) Error!StateConversion {
        const invocation = self.program.expression(@fromBackingInt(id)).value.call;
        const scope = @import("../state_value/root.zig").enterBorrowed(self);

        defer scope.restore();

        const cached = try self.cache.bind(self.allocator, invocation.argument, @fromBackingInt(operand));

        defer cached.restore();

        return (try execute(self, allocator, .{ .id = @as(ir.ExprId, @fromBackingInt(id)) }, true, false)).?;
    }
    fn materializeBorrowedObject(allocator: std.mem.Allocator, self: *Lower, id: u32) Error!StateConversion {
        const evaluation = self.program.expression(@fromBackingInt(id)).value.object.evaluation;
        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: @TypeOf(self.cache).SnapshotBuffer = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const saved = try self.cache.snapshot(memory.allocator(), evaluation);

        defer self.cache.restore(self.allocator, evaluation, saved);

        const types = zx.columns.borrow(std.meta.Child(@FieldType(Object, "types")), @as(*const ir.TypeTable, &self.program.types));

        const object: Object = .{
            .evaluation = @ptrCast(evaluation),
            .types = &types,
            .cache_reads = self.cache_reads,
        };

        return materialize(allocator, self, id, &object);
    }
};
