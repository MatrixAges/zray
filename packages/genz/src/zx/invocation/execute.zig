const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const publication = @import("../construction/publication.zig");
const Ast = @import("execution_abi").layouts.@"zig:ast_rows";
const Operation = @FieldType(@FieldType(ir.ExpressionRow, "value"), "call");
const entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "LowerInvocation", "lower_invocation");
const Input = zx.facade.DerefOne(entry.Input);
const Local = zx.facade.DerefOptionalField(Input, "local");
const Error = Lower.Error;
const PlanInput = zx.facade.DerefField(Input, "source");
const StoreSource = zx.facade.DerefField(Input, "store");

pub fn value(lowering: *Lower, operation: anytype, pointer: ?bool) Error!node.ExpressionId {
    const mark = lowering.expr_scratch.checkpoint();

    defer if (lowering.expr_scratch.queryCapacity() > (512 << 10)) lowering.expr_scratch.rewind(mark) else lowering.expr_scratch.rewindRetainingCapacity(mark);

    const output = (try execute(lowering, lowering.expr_scratch.allocator(), operation, false, pointer)).?;

    return @fromBackingInt(output.root);
}

pub fn iteration(context: *@import("../iteration_value/root.zig"), allocator: std.mem.Allocator, writer: *const Ast.AstWriter, id: ir.ExprId, value_call: bool) Error!node.ExpressionId {
    const self = context.lowering;
    const workflow = zx.facade.Operation(@import("generated_execution_genz_facade"), "LowerIterationCall", "lower_iteration_call");
    const Request = zx.facade.DerefOne(workflow.Input);
    const Source = zx.facade.DerefField(Request, "source");
    const Borrow = zx.facade.DerefField(Source, "borrow");
    const Resolved = zx.facade.DerefOptionalField(Request, "resolved");
    const types = ir.TypeTable.borrow(zx.facade.DerefField(Borrow, "types"), self.program.types);
    const expressions = zx.columns.borrow(zx.facade.DerefField(Source, "expressions"), @as(*const ir.ExpressionTable, &self.program.expressions));
    const borrow_val: Borrow = .{ .types = zx.facade.ref(@FieldType(Borrow, "types"), &types), .layouts = zx.columns.slice(@FieldType(Borrow, "layouts"), self.layout_types) };

    const source: Source = .{
        .frame = @ptrCast(self),
        .writer = zx.columns.pointer(@FieldType(Source, "writer"), writer),
        .call_id = @backingInt(id),
        .value_call = value_call,
        .inline_lists = context.inline_lists,
        .expressions = zx.facade.ref(@FieldType(Source, "expressions"), &expressions),
        .borrow = zx.facade.ref(@FieldType(Source, "borrow"), &borrow_val),
    };

    var request: Request = .{ .source = zx.facade.ref(@FieldType(Request, "source"), &source), .operand_value = null, .resolved = null };
    const planned = workflow.executeCanonical(allocator, request) catch |err| return publication.failure(err);

    request.operand_value = @backingInt(try self.expr(@fromBackingInt(planned.operand.?)));
    const prepared = (workflow.executeCanonical(allocator, request) catch |err| return publication.failure(err)).prepared.?;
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
    const resolved_val: Resolved = .{ .prepared = prepared, .result = @backingInt(called) };

    request.resolved = zx.facade.ref(@FieldType(Request, "resolved"), &resolved_val);

    const result = (workflow.executeCanonical(allocator, request) catch |err| return publication.failure(err)).result.?;

    if (result.conversion_span) |span| try context.declarations.append(publication.unpackSpan(span));

    return @fromBackingInt(result.root);
}

fn execute(self: *Lower, allocator: std.mem.Allocator, request: anytype, borrowed_argument: bool, pointer: ?bool) Error!?Ast.StateConversion {
    const by_id = @TypeOf(request) == ir.ExprId;
    const direct = @TypeOf(request) != ir.ExprId and @TypeOf(request) != Local;
    const functions = &self.program.functions;
    const types = ir.TypeTable.borrow(zx.facade.DerefField(PlanInput, "types"), self.program.types);
    const SignaturesView = zx.facade.DerefField(PlanInput, "signatures");
    const SignaturesExtField = @FieldType(SignaturesView, "external");
    var signatures_view: SignaturesView = undefined;
    var signatures_ext: zx.facade.DerefOne(SignaturesExtField) = undefined;

    ir.FunctionTable.bind(SignaturesView, &signatures_view, &signatures_ext, functions);

    const cache_view = self.cache.view(zx.facade.DerefField(PlanInput, "cache"));
    const Ownership = zx.facade.DerefField(PlanInput, "ownership");

    const ownership_val: Ownership = .{
        .selected = if (self.state_active) self.state_plan.selected else &.{},
        .counts = if (self.state_active) self.slot_counts else &.{},
        .first = if (self.state_active) self.plan.slot_first else &.{},
        .transfers = if (self.state_active) self.plan.transfers else &.{},
    };

    const source: PlanInput = .{
        .types = zx.facade.ref(@FieldType(PlanInput, "types"), &types),
        .cache = zx.facade.ref(@FieldType(PlanInput, "cache"), &cache_view),
        .signatures = zx.facade.ref(@FieldType(PlanInput, "signatures"), &signatures_view),
        .queries = zx.columns.slice(@FieldType(PlanInput, "queries"), self.state_plan.queries),
        .ownership = zx.facade.ref(@FieldType(PlanInput, "ownership"), &ownership_val),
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
    const ExpressionView = zx.facade.DerefField(Input, "expressions");
    const Environment = zx.facade.DerefField(Input, "environment");
    const OpInput = zx.facade.DerefOptionalField(Input, "operation");
    const expr_view = zx.columns.borrow(ExpressionView, @as(*const ir.ExpressionTable, &self.program.expressions));

    const env_val: Environment = .{
        .modules = self.function_modules,
        .self_function = if (self.self_function) |id| @backingInt(id) else null,
        .local_regular = self.local_regular_function,
    };

    const op_val: OpInput = if (direct) .{
        .function = @backingInt(request.function),
        .operand = @backingInt(request.argument),
        .mapping = request.stores,
        .bind = if (@hasField(@TypeOf(request), "bind")) request.bind else null,
    } else undefined;

    const store_val: StoreSource = .{
        .functions = zx.columns.slice(@FieldType(StoreSource, "functions"), functions.stores),
        .paths = self.program.stores.paths,
        .pending_name = self.pending_name,
    };

    var input: Input = .{
        .@"resume" = null,
        .frame = @ptrCast(self),
        .writer = zx.columns.pointer(@FieldType(Input, "writer"), &writer),
        .environment = zx.facade.ref(@FieldType(Input, "environment"), &env_val),
        .source = zx.facade.ref(@FieldType(Input, "source"), &source),
        .expressions = zx.facade.ref(@FieldType(Input, "expressions"), &expr_view),
        .operation = if (direct) zx.facade.ref(@FieldType(Input, "operation"), &op_val) else null,
        .expression = if (by_id) @backingInt(request) else null,
        .local = if (@TypeOf(request) == Local) zx.facade.ref(@FieldType(Input, "local"), &request) else null,
        .element_storage = self.state_plan.element_storage,
        .unboxed = self.state_plan.unboxed,
        .borrowed_types = self.state_plan.borrowed,
        .caller_borrow_input = self.borrow_input,
        .caller_borrowed_symbols = self.borrowed_symbols,
        .borrowed = borrowed_argument,
        .pointer = pointer,
        .scratch = if (by_id) self.scratchFor(request) else null,
        .store = zx.facade.ref(@FieldType(Input, "store"), &store_val),
        .materialize = null,
    };

    const Resume = zx.facade.DerefOptionalField(Input, "resume");
    const Receipt = zx.facade.DerefField(Resume, "receipt");
    const initial = entry.executeCanonical(allocator, input) catch |err| return publication.failure(err);

    const outcome = if (initial.work) |work| resumed: {
        const receipt = try @import("../expressions/requests.zig").resolve(self, allocator, work, Receipt);
        const resumed_val: Resume = .{ .plan = initial.plan.?, .receipt = zx.facade.ref(@FieldType(Resume, "receipt"), &receipt) };
        input.@"resume" = zx.facade.ref(@FieldType(Input, "resume"), &resumed_val);

        break :resumed entry.executeCanonical(allocator, input) catch |err| return publication.failure(err);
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
    const Run = zx.facade.DerefOptionalField(Input, "materialize");
    const Materialization = zx.facade.DerefField(Run, "source");
    const Resolution = zx.facade.DerefOptionalField(Run, "resolution");
    const Object = zx.facade.DerefOptionalField(Materialization, "object");

    fn resolveValue(self: *Lower, allocator: std.mem.Allocator, request: anytype, comptime Result: type) Error!Result {
        const converted: ?StateConversion = switch (request.mode) {
            .Local => try execute(self, allocator, Local{
                .value = request.id,
                .boundary = request.boundary.?,
                .symbol = request.bound.?,
                .used = self.used,
                .flags = std.mem.sliceAsBytes(self.plan.flags),
                .scalar = self.entry_flags.scalar,
                .tasks = self.entry_flags.tasks,
            }, true, false),
            .Auto => try materialize(allocator, self, request.id, null),
            .Object => blk: {
                const evaluation = self.program.expression(@fromBackingInt(request.id)).value.object.evaluation;
                var buffer: @TypeOf(self.cache).SnapshotBuffer = undefined;
                var memory = std.heap.BufferFirstAllocator.init(&buffer, allocator);
                const saved = try self.cache.snapshot(memory.allocator(), evaluation);

                defer self.cache.restore(self.allocator, evaluation, saved);

                const types = zx.columns.borrow(zx.facade.DerefField(Object, "types"), @as(*const ir.TypeTable, &self.program.types));
                const object: Object = .{ .evaluation = @ptrCast(evaluation), .types = zx.facade.ref(@FieldType(Object, "types"), &types), .cache_reads = self.cache_reads };

                break :blk try materialize(allocator, self, request.id, &object);
            },
            .BindCall => blk: {
                const invocation = self.program.expression(@fromBackingInt(request.id)).value.call;
                const scope = @import("../state_value/root.zig").enterBorrowed(self);

                defer scope.restore();

                const cached = try self.cache.bind(self.allocator, invocation.argument, @fromBackingInt(request.bound.?));

                defer cached.restore();

                break :blk (try execute(self, allocator, @as(ir.ExprId, @fromBackingInt(request.id)), true, false)).?;
            },
        };

        return if (converted) |c| .{ .root = c.root, .parts = c.parts, .last = c.last, .prepared = true } else .{ .root = 0, .parts = &.{}, .last = 0, .prepared = false };
    }
    pub fn resolve(self: *Lower, allocator: std.mem.Allocator, request: anytype, comptime Result: type) Error!*const Result {
        const result = try allocator.create(Result);
        result.* = try resolveValue(self, allocator, request, Result);

        return result;
    }
    fn materialize(allocator: std.mem.Allocator, self: *Lower, id: u32, object: ?*const Object) Error!StateConversion {
        const expressions = zx.columns.borrow(zx.facade.DerefField(Materialization, "expressions"), @as(*const ir.ExpressionTable, &self.program.expressions));
        const ast_writer = publication.Writer.init(self);
        const writer = ast_writer.bind();
        const cache_view = self.cache.view(zx.facade.DerefField(Materialization, "cache"));

        const input: Materialization = .{
            .lowering = @ptrCast(self),
            .writer = zx.columns.pointer(@FieldType(Materialization, "writer"), &writer),
            .expressions = zx.facade.ref(@FieldType(Materialization, "expressions"), &expressions),
            .cache = zx.facade.ref(@FieldType(Materialization, "cache"), &cache_view),
            .value_functions = self.value_functions,
            .constructed_outputs = self.constructed_outputs,
            .id = id,
            .state_active = self.state_active,
            .queries = zx.columns.slice(@FieldType(Materialization, "queries"), self.state_plan.queries),
            .object = if (object) |obj| zx.facade.ref(@FieldType(Materialization, "object"), obj) else null,
        };

        var request: Run = .{ .source = zx.facade.ref(@FieldType(Run, "source"), &input), .resolution = null };
        var dispatch: Input = undefined;
        dispatch.materialize = zx.facade.ref(@FieldType(Input, "materialize"), &request);

        var resolution: Resolution = undefined;
        var outcome = (entry.executeCanonical(allocator, dispatch) catch |err| return publication.failure(err)).materialized.?;
        const Result = zx.facade.DerefField(Resolution, "receipt");
        // The bind-call continuation can borrow a receipt across the next resume.
        var receipts: [2]Result = undefined;
        var slot: usize = 0;

        while (outcome.work != null or outcome.expression != null) {
            receipts[slot] = if (outcome.work) |work| try resolveValue(self, allocator, work, Result) else .{
                .root = @backingInt(try @import("../expressions/operand.zig").lower(self, outcome.expression.?)),
                .parts = &.{},
                .last = 0,
                .prepared = true,
            };

            resolution = .{ .pending = outcome.pending, .receipt = zx.facade.ref(@FieldType(Resolution, "receipt"), &receipts[slot]) };
            request.resolution = zx.facade.ref(@FieldType(Run, "resolution"), &resolution);
            dispatch.materialize = zx.facade.ref(@FieldType(Input, "materialize"), &request);
            outcome = (entry.executeCanonical(allocator, dispatch) catch |err| return publication.failure(err)).materialized.?;
            slot ^= 1;
        }

        const output = outcome.value.?;

        return .{ .root = output.root, .parts = output.parts, .last = output.last };
    }
};
