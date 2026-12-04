const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const publication = @import("../construction/publication.zig");
const Ast = @import("execution_abi").layouts.@"zig:ast_rows";
const Operation = @FieldType(@FieldType(ir.ExpressionRow, "value"), "call");
const entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "LowerInvocation", "lower_invocation");
const Input = std.meta.Child(entry.Input);
const Local = std.meta.Child(std.meta.Child(@FieldType(Input, "local")));
const Error = Lower.Error;
const PlanInput = std.meta.Child(@FieldType(Input, "source"));
const StoreSource = std.meta.Child(@FieldType(Input, "store"));

pub fn value(lowering: *Lower, operation: anytype, pointer: ?bool) Error!node.ExpressionId {
    const mark = lowering.expr_scratch.checkpoint();

    defer if (lowering.expr_scratch.queryCapacity() > (512 << 10)) lowering.expr_scratch.rewind(mark) else lowering.expr_scratch.rewindRetainingCapacity(mark);

    const output = (try execute(lowering, lowering.expr_scratch.allocator(), operation, false, pointer)).?;

    return @fromBackingInt(output.root);
}

pub fn iteration(context: *@import("../iteration_value/root.zig"), allocator: std.mem.Allocator, writer: *const Ast.AstWriter, id: ir.ExprId, value_call: bool) Error!node.ExpressionId {
    const self = context.lowering;
    const workflow = zx.facade.Operation(@import("generated_execution_genz_facade"), "LowerIterationCall", "lower_iteration_call");
    const Request = std.meta.Child(workflow.Input);
    const Source = std.meta.Child(@FieldType(Request, "source"));
    const Borrow = std.meta.Child(@FieldType(Source, "borrow"));
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Borrow, "types")), self.program.types);

    const source: Source = .{
        .frame = @ptrCast(self),
        .writer = writer,
        .call_id = @backingInt(id),
        .value_call = value_call,
        .inline_lists = context.inline_lists,
        .expressions = &zx.columns.borrow(std.meta.Child(@FieldType(Source, "expressions")), @as(*const ir.ExpressionTable, &self.program.expressions)),
        .borrow = &.{ .types = &types, .layouts = zx.columns.slice(@FieldType(Borrow, "layouts"), self.layout_types) },
    };

    var request: Request = .{ .source = &source, .operand_value = null, .resolved = null };
    const planned = workflow.executeIn(allocator, &request) catch |err| return publication.failure(err);

    request.operand_value = @backingInt(try self.expr(@fromBackingInt(planned.operand.?)));
    const prepared = (workflow.executeIn(allocator, &request) catch |err| return publication.failure(err)).prepared.?;
    const operand: ir.ExprId = @fromBackingInt(prepared.operand);
    const argument_value: node.ExpressionId = @fromBackingInt(prepared.value);
    const binding = try self.cache.bind(self.allocator, operand, argument_value);
    const previous = context.argument;
    context.argument = .{ .id = operand, .value = argument_value };

    defer {
        binding.restore();

        context.argument = previous;
    }

    const called = if (value_call) try value(self, id, false) else try self.regular(id);

    request.resolved = &.{ .prepared = prepared, .result = @backingInt(called) };
    const result = (workflow.executeIn(allocator, &request) catch |err| return publication.failure(err)).result.?;

    if (result.conversion_span) |span| try context.declarations.append(publication.unpackSpan(span));

    return @fromBackingInt(result.root);
}

fn execute(self: *Lower, allocator: std.mem.Allocator, request: anytype, borrowed_argument: bool, pointer: ?bool) Error!?Ast.StateConversion {
    const by_id = @TypeOf(request) == ir.ExprId;
    const direct = @TypeOf(request) != ir.ExprId and @TypeOf(request) != Local;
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

    var input: Input = .{
        .@"resume" = null,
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
            .bind = if (@hasField(@TypeOf(request), "bind")) request.bind else null,
        } else null,
        .expression = if (by_id) @backingInt(request) else null,
        .local = if (@TypeOf(request) == Local) &request else null,
        .selected = self.state_plan.selected,
        .unboxed = self.state_plan.unboxed,
        .borrowed = borrowed_argument,
        .pointer = pointer,
        .scratch = if (by_id) self.scratchFor(request) else null,
        .store = &.{
            .functions = zx.columns.slice(@FieldType(StoreSource, "functions"), functions.stores),
            .paths = self.program.stores.paths,
            .pending_name = self.pending_name,
        },
    };

    const Resume = std.meta.Child(@typeInfo(@FieldType(Input, "resume")).optional.child);
    const Receipt = std.meta.Child(@FieldType(Resume, "receipt"));
    const initial = entry.executeIn(allocator, &input) catch |err| return publication.failure(err);

    const outcome = if (initial.work) |work| resumed: {
        const receipt = try @import("../expressions/requests.zig").resolve(self, allocator, work, Receipt);
        input.@"resume" = &.{ .plan = initial.plan.?, .receipt = &receipt };

        break :resumed entry.executeIn(allocator, &input) catch |err| return publication.failure(err);
    } else initial;

    const output = outcome.invocation orelse return null;

    self.uses_context = self.uses_context or output.uses_context;

    return zx.columns.view(Ast.StateConversion, output.value);
}

pub const Value = struct {
    const executeValueCall = value;
    pub const analysis = @import("../value_call/analysis.zig");
    pub const expression = @import("../expressions/evaluate.zig").value;

    pub fn pointerInvocation(self: *Lower, operation: anytype) Lower.Error!node.ExpressionId {
        return executeValueCall(self, operation, true);
    }
};

pub const BorrowedArgument = struct {
    const StateConversion = Ast.StateConversion;
    const materialization = zx.facade.Operation(@import("generated_execution_genz_facade"), "MaterializeBorrowedArgument", "materialize_borrowed_argument");
    const Run = std.meta.Child(materialization.Input);
    const Materialization = std.meta.Child(@FieldType(Run, "source"));
    const Resolution = std.meta.Child(@typeInfo(@FieldType(Run, "resolution")).optional.child);
    const Object = std.meta.Child(std.meta.Child(@FieldType(Materialization, "object")));

    fn lowerOperand(allocator: std.mem.Allocator, self: *Lower, request: anytype) Error!?StateConversion {
        if (request.mode == .Local) {
            const local: Local = .{
                .value = request.id,
                .boundary = request.boundary.?,
                .symbol = request.bound.?,
                .used = self.used,
                .flags = std.mem.sliceAsBytes(self.plan.flags),
                .scalar = self.entry_flags.scalar,
                .tasks = self.entry_flags.tasks,
            };

            return execute(self, allocator, local, true, false);
        }

        return switch (request.mode) {
            .Auto => try materialize(allocator, self, request.id, null),
            .Object => try materializeBorrowedObject(allocator, self, request.id),
            .BindCall => try emitBorrowedCall(allocator, self, request.id, request.bound.?),
            .Local => unreachable,
        };
    }

    fn resolveValue(self: *Lower, allocator: std.mem.Allocator, request: anytype, comptime Result: type) Error!Result {
        const converted = try lowerOperand(allocator, self, request);

        return if (converted) |conversion|
            .{ .root = conversion.root, .parts = conversion.parts, .last = conversion.last, .prepared = true }

        else
            .{ .root = 0, .parts = &.{}, .last = 0, .prepared = false };
    }

    pub fn resolve(self: *Lower, allocator: std.mem.Allocator, request: anytype, comptime Result: type) Error!*const Result {
        const receipt = try resolveValue(self, allocator, request, Result);
        const result = try allocator.create(Result);

        result.* = receipt;

        return result;
    }
    fn materialize(allocator: std.mem.Allocator, self: *Lower, id: u32, object: ?*const Object) Error!StateConversion {
        var arena = zx.Arena.initSmall(self.expr_scratch.child);

        defer arena.deinit();

        var buffer: [4096]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        const temporary = memory.allocator();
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

        var request: Run = .{ .source = &input, .resolution = null };
        var resolution: Resolution = undefined;
        var outcome = materialization.executeIn(temporary, &request) catch |err| return publication.failure(err);
        const Result = std.meta.Child(@FieldType(Resolution, "receipt"));
        // The bind-call continuation can borrow a receipt across the next resume.
        var receipts: [2]Result = undefined;
        var slot: usize = 0;

        while (outcome.work != null or outcome.expression != null) {
            receipts[slot] = if (outcome.work) |work| try resolveValue(self, temporary, work, Result) else expression: {
                const root = try @import("../expressions/operand.zig").lower(self, outcome.expression.?);

                break :expression .{ .root = @backingInt(root), .parts = &.{}, .last = 0, .prepared = true };
            };

            resolution = .{ .pending = outcome.pending, .receipt = &receipts[slot] };
            request.resolution = &resolution;
            outcome = materialization.executeIn(temporary, &request) catch |err| return publication.failure(err);
            slot ^= 1;
        }

        const output = outcome.value.?;

        return .{ .root = output.root, .parts = try allocator.dupe(u64, output.parts), .last = output.last };
    }
    fn emitBorrowedCall(allocator: std.mem.Allocator, self: *Lower, id: u32, operand: u32) Error!StateConversion {
        const invocation = self.program.expression(@fromBackingInt(id)).value.call;
        const scope = @import("../state_value/root.zig").enterBorrowed(self);

        defer scope.restore();

        const cached = try self.cache.bind(self.allocator, invocation.argument, @fromBackingInt(operand));

        defer cached.restore();

        return (try execute(self, allocator, @as(ir.ExprId, @fromBackingInt(id)), true, false)).?;
    }
    fn materializeBorrowedObject(allocator: std.mem.Allocator, self: *Lower, id: u32) Error!StateConversion {
        const evaluation = self.program.expression(@fromBackingInt(id)).value.object.evaluation;
        var buffer: @TypeOf(self.cache).SnapshotBuffer = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&buffer, allocator);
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
