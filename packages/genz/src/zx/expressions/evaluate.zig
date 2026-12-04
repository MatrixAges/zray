const std = @import("std");
const publication = @import("../construction/publication.zig");
const AstWriterStorage = publication.Writer;
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const Iteration = @import("../iteration_value/root.zig");
const regular_entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "LowerParallel", "lower_parallel");
const buffered_entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "LowerBuffered", "lower_buffered");
const value_entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "LowerValue", "lower_value");
const Probe = @import("../expression_map.zig").Probe;
pub const Api = @import("execution_abi").layouts.@"zig:lowering_host";

const Outcome = union(enum) {
    ready: node.ExpressionId,
    regular: Probe,
    term: struct { operation: Api.LowerTerm, id: ir.ExprId },
};

pub fn lower(self: *Lower, id: ir.ExprId, active: ?*Iteration, probe: Probe) Lower.Error!node.ExpressionId {
    var outcome = if (active) |context|
        try evaluate(buffered_entry, self, id, context, probe, null, false, false)
    else
        try evaluate(regular_entry, self, id, null, probe, null, false, false);

    if (outcome == .regular) {
        if (self.cache.read(id, self.cache_reads, outcome.regular)) |expression| return expression;

        outcome = try evaluate(regular_entry, self, id, null, .{}, null, false, false);
    }

    return switch (outcome) {
        .ready => |expression| expression,
        .term => |term| Terms.term(self, term.id, term.operation),
        .regular => unreachable,
    };
}

fn emptyInput(comptime T: type) T {
    const info = @typeInfo(T).@"struct";
    var result: T = undefined;

    inline for (info.field_names, info.field_types) |name, FType| {
        switch (@typeInfo(FType)) {
            .optional => @field(result, name) = null,
            .int, .float => @field(result, name) = 0,
            .bool => @field(result, name) = false,
            else => {},
        }
    }

    return result;
}

fn evaluate(comptime entry: type, self: *Lower, id: ir.ExprId, active: ?*Iteration, probe: Probe, collection_layout: ?node.ExpressionId, collection_removed: bool, union_layout: bool) Lower.Error!Outcome {
    const Input = std.meta.Child(entry.Input);
    const References = std.meta.Child(@FieldType(Input, "references"));
    const Member = std.meta.Child(@FieldType(References, "stack"));
    const Splice = std.meta.Child(@FieldType(Input, "splice"));
    const ActiveCache = std.meta.Child(@typeInfo(@FieldType(Splice, "iteration")).optional.child);
    const ast_writer = AstWriterStorage.init(self);
    const writer = ast_writer.bind();
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), self.program.types);

    const references: References = .{
        .names = self.names,
        .stack = &self.stack_symbols.view(Member),
        .state = &self.state_symbols.view(Member),
        .active = self.state_active,
        .public_value_output = self.public_value_output,
        .thread = self.thread_state,
    };

    const splice: Splice = .{
        .regular = &self.cache.view(std.meta.Child(@FieldType(Splice, "regular"))),
        .iteration = if (self.iteration_value) |context| &context.cache.view(ActiveCache) else null,
    };

    var input = emptyInput(Input);

    input.frame = @ptrCast(self);
    input.writer = &writer;
    input.references = &references;
    input.splice = &splice;
    input.types = &types;
    input.id = @backingInt(id);
    input.expressions = &zx.columns.borrow(std.meta.Child(@FieldType(Input, "expressions")), @as(*const ir.ExpressionTable, &self.program.expressions));

    const mark = self.expr_scratch.checkpoint();

    defer self.expr_scratch.rewindRetainingCapacity(mark);

    const allocator = self.expr_scratch.allocator();

    if (comptime entry == buffered_entry) {
        const context = active.?;
        const Buffered = std.meta.Child(@FieldType(Input, "buffered"));

        input.buffered = &.{
            .layouts = zx.columns.slice(@FieldType(Buffered, "layouts"), self.layout_types),
            .inline_lists = context.inline_lists,
            .symbols = &context.symbols.view(std.meta.Child(@FieldType(Buffered, "symbols"))),
            .probe = &probe.view(std.meta.Child(@FieldType(Buffered, "probe"))),
            .argument_id = if (context.argument) |argument| @backingInt(argument.id) else null,
            .argument_value = if (context.argument) |argument| @backingInt(argument.value) else null,
            .store_backed = self.placement.store_backed,
        };

        input.cache = splice.iteration.?;
        input.value_functions = self.value_functions;
        input.condition = null;
        input.unpacked = null;

        var output = try @import("exchange.zig").run(entry, self, allocator, &input, null);

        if (output.request) |request| {
            if (request.regular) |prior| return .{ .regular = .{ .checked = prior.checked, .value = prior.value } };
            if (request.term) |term| return .{ .term = .{ .operation = term.operation, .id = @fromBackingInt(term.id) } };

            if (request.call) |value_call| {
                return .{ .ready = try Terms.invocation.iteration(context, allocator, &writer, id, value_call) };
            }

            if (request.branches) |branches| {
                const condition = try self.expr(@fromBackingInt(branches.@"test"));
                const yes = try self.expr(@fromBackingInt(branches.yes));
                const no = try self.expr(@fromBackingInt(branches.no));
                input.condition = &.{ .condition = @backingInt(condition), .yes = @backingInt(yes), .no = @backingInt(no) };
                output = entry.executeIn(allocator, &input) catch |err| return publication.failure(err);
            } else {
                const prior = request.unpack.?;

                input.unpacked = @backingInt(try self.regularWithCache(id, .{ .checked = prior.checked, .value = prior.value }));
                output = entry.executeIn(allocator, &input) catch |err| return publication.failure(err);
            }
        }

        const ready = output.ready.?;

        if (ready.declarations) |span| try context.declarations.append(publication.unpackSpan(span));
        if (ready.reused) try context.reads.increment(self.allocator, id);
        if (ready.used_symbol) |symbol| self.used[symbol] = true;

        return .{ .ready = @fromBackingInt(ready.expression) };
    } else {
        const Store = std.meta.Child(@FieldType(Input, "store"));
        const Conversion = @import("../state_value/conversion.zig").Emission;
        var conversion_types: Conversion.Types = undefined;
        var conversion_tables: Conversion.Tables = undefined;
        const conversion = Conversion.borrowSource(self, &writer, &conversion_types, &conversion_tables);

        input.conversion = zx.columns.pointer(@FieldType(Input, "conversion"), &conversion);

        input.store = &.{
            .queries = zx.columns.slice(@FieldType(Store, "queries"), self.state_plan.queries),
            .active = self.state_active,
            .count = self.program.stores.count(),
            .mode = zx.columns.view(@FieldType(Store, "mode"), self.program.store_mode),
            .ephemeral_getters = self.placement.ephemeral_getters,
        };

        input.projection = &.{
            .field_names = self.program.types.field_names,
            .selected = self.state_plan.selected,
            .unboxed = self.state_plan.unboxed,
            .element_storage = self.state_plan.element_storage,
            .value_functions = self.value_functions,
            .flags = std.mem.sliceAsBytes(self.plan.flags),
            .iteration = self.iteration_value != null,
            .loop_fields = if (self.loop_fields) |fields| &.{ .states = fields.states, .borrowed = fields.borrowed } else null,
        };

        input.functions = &zx.columns.borrow(std.meta.Child(@FieldType(Input, "functions")), @as(*const ir.FunctionTable, &self.program.functions));
        input.native_names = self.program.native_modules.import_names;

        input.update = &.{
            .first = self.plan.slot_first,
            .transfers = self.plan.transfers,
            .store_backed = self.placement.store_backed,
            .deferred_lists = self.deferred_lists,
            .iteration = self.iteration_value != null or self.loop_fields != null,
            .may_grow = self.may_grow,
            .shared = self.shared_types,
        };

        const CollectionLoop = std.meta.Child(std.meta.Child(@FieldType(Input, "collection_loop")));

        const collection_loop: CollectionLoop = if (self.loop_fields) |fields| .{
            .type_id = fields.type_id,
            .seed = fields.seed,
            .capacity = if (fields.capacity) |limit| &.{ .operation = limit.operation, .source = limit.source } else null,
        } else undefined;

        input.collection_loop = if (self.loop_fields != null) &collection_loop else null;
        input.collection_layout = if (collection_layout) |target| @backingInt(target) else null;
        input.collection_removed = collection_removed;
        input.union_layout = union_layout;
        input.named = self.type_names != null;
        input.comparisons = @ptrCast(self.comparisons.items);

        const output = try @import("regular.zig").regular(entry, self, allocator, &input);

        self.uses_context = self.uses_context or output.uses_context;
        self.uses_io = self.uses_io or output.uses_io;

        if (output.comparison) |child| try self.comparisons.append(self.allocator, @fromBackingInt(child));
        if (output.used_symbol) |symbol| self.used[symbol] = true;
        if (output.term) |term| return .{ .term = .{ .operation = term.operation, .id = @fromBackingInt(term.id) } };

        return .{ .ready = @fromBackingInt(output.expression.?) };
    }
}

pub fn value(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId {
    return valueMode(self, id, .normal);
}

pub fn capture(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId {
    return valueMode(self, id, .capture);
}

pub fn tuple(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId {
    return valueMode(self, id, .tuple);
}

fn valueMode(self: *Lower, id: ir.ExprId, mode: enum { normal, capture, tuple }) Lower.Error!node.ExpressionId {
    const Input = std.meta.Child(value_entry.Input);
    const Expressions = std.meta.Child(@FieldType(Input, "expressions"));
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), self.program.types);
    const expressions = zx.columns.borrow(Expressions, @as(*const ir.ExpressionTable, &self.program.expressions));
    const ast_writer = AstWriterStorage.init(self);
    const writer = ast_writer.bind();

    var input: Input = .{
        .frame = @ptrCast(self),
        .writer = &writer,
        .expressions = &expressions,
        .functions = &zx.columns.borrow(std.meta.Child(@FieldType(Input, "functions")), @as(*const ir.FunctionTable, &self.program.functions)),
        .native_names = self.program.native_modules.import_names,
        .types = &types,
        .id = @backingInt(id),
        .active = self.state_active,
        .cache = &self.cache.view(std.meta.Child(@FieldType(Input, "cache"))),
        .flags = std.mem.sliceAsBytes(self.plan.flags),
        .selected = self.state_plan.selected,
        .unboxed = self.state_plan.unboxed,
        .queries = zx.columns.slice(@FieldType(Input, "queries"), self.state_plan.queries),
        .value_functions = self.value_functions,
        .dereference = null,
        .forced_capture = mode == .capture,
        .forced_tuple = mode == .tuple,
        .captured = null,
        .conditional = null,
        .receipt = null,
    };

    const mark = self.expr_scratch.checkpoint();

    defer self.expr_scratch.rewindRetainingCapacity(mark);

    const result = try @import("value.zig").run(value_entry, self, id, self.expr_scratch.allocator(), &input);

    if (result.term) |term| return Terms.term(self, id, term);

    return @fromBackingInt(result.expression.?);
}

pub fn invokeBuffered(self: *Lower, comptime entry: type, input: entry.Input) Lower.Error!node.ExpressionId {
    const mark = self.expr_scratch.checkpoint();

    defer self.expr_scratch.rewindRetainingCapacity(mark);

    return @fromBackingInt(entry.executeIn(self.expr_scratch.allocator(), input) catch |err| return publication.failure(err));
}

fn lowerMatch(self: *Lower, id: ir.ExprId, layout: bool) Lower.Error!node.ExpressionId {
    const subject = self.program.expression(id).value.match_expr.subject;
    const previous = if (subject) |key| self.cache.get(key) else null;

    defer if (subject) |key| {
        if (self.cache.get(key) != previous) self.cache.restoreEntry(self.allocator, key, previous);
    };

    const entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "LowerMatchResult", "lower_match_result");
    const Input = std.meta.Child(entry.Input);
    const Source = std.meta.Child(@FieldType(Input, "source"));
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Source, "types")), self.program.types);
    const ast_writer = AstWriterStorage.init(self);
    const writer = ast_writer.bind();

    const source: Source = .{
        .frame = @ptrCast(self),
        .writer = &writer,
        .expressions = &zx.columns.borrow(std.meta.Child(@FieldType(Source, "expressions")), @as(*const ir.ExpressionTable, &self.program.expressions)),
        .types = &types,
        .id = @backingInt(id),
        .layout = layout,
    };

    const mark = self.expr_scratch.checkpoint();

    defer self.expr_scratch.rewindRetainingCapacity(mark);

    const allocator = self.expr_scratch.allocator();
    var input: Input = .{ .source = &source, .subject = null, .spans = &.{}, .fallback = null, .progress = null };

    if (subject) |key| {
        input.subject = @backingInt(try self.expr(key));
        const result = entry.executeIn(allocator, &input) catch |err| return publication.failure(err);
        const bound = result.subject.?;

        try self.cache.put(self.allocator, key, @fromBackingInt(bound.reference));

        input.subject = null;
        input.spans = bound.spans;
    }

    const fallback = self.program.expression(id).value.match_expr.fallback;
    input.fallback = @backingInt(if (layout) try value(self, fallback) else try self.expr(fallback));

    var emitted = entry.executeIn(allocator, &input) catch |err| return publication.failure(err);

    while (emitted.work) |work| {
        const children = work.children;
        const left: ir.ExprId = @fromBackingInt(children.left);
        const first = if (children.layout) try value(self, left) else try self.expr(left);
        const right = if (children.right) |child| @backingInt(try self.expr(@fromBackingInt(child))) else null;

        input.progress = &.{ .plan = work.plan, .cursor = work.cursor, .resolved = &.{ .left = @backingInt(first), .right = right } };
        emitted = entry.executeIn(allocator, &input) catch |err| return publication.failure(err);
    }

    return @fromBackingInt(emitted.expression.?);
}

const Terms = struct {
    const Error = Lower.Error;
    const aggregate = @import("../aggregate.zig");
    const scope = @import("../scope.zig");
    const mode_types = @import("../iteration_value/types.zig");
    const invocation = @import("../invocation/execute.zig");

    fn collection(self: *Lower, id: ir.ExprId, layout: ?node.ExpressionId, removed_only: bool) Error!node.ExpressionId {
        return (try evaluate(regular_entry, self, id, null, .{}, layout, removed_only, false)).ready;
    }
    fn term(self: *Lower, expression: ir.ExprId, operation: Api.LowerTerm) Error!node.ExpressionId {
        const row = self.program.expression(expression);

        return switch (operation) {
            .Match, .ValueMatch => try lowerMatch(self, expression, operation == .ValueMatch),
            .UnionValue, .ValueUnionValue, .UnionMatch, .ValueUnionMatch => (try evaluate(regular_entry, self, expression, null, .{}, null, false, operation == .ValueUnionValue or operation == .ValueUnionMatch)).ready,
            .Object => try aggregate.object(self, expression, row.value.object),
            .ValueObject => try aggregate.objectValue(self, expression),
            .BufferedList, .BufferedAggregate => try Iteration.Literals.lower(self.iteration_value.?, expression, row),
            .Collection => try collection(self, expression, null, false),
            .CollectionLayout => try collection(self, expression, try self.layoutExpr(row.type_id), false),
            .BufferedCollection => try collection(self, expression, try mode_types.get(self.iteration_value.?, row.type_id), false),
            .RemovedCollection => try collection(self, expression, null, true),
            .Transform => try @import("../transform.zig").lower(self, expression, row.value.transform),
            .Scope => try scope.lower(self, row.value.scope),
            .ValueScope => try scope.lowerValue(self, row.value.scope),
            .BufferedScope => try scope.GeneratedScope.iteration(self.iteration_value.?, row.value.scope),
            .Iteration => try @import("../iteration.zig").lower(self, expression, row.value.iteration),
            .ValueIteration => try @import("../iteration.zig").lowerValue(self, expression, row.value.iteration),
            .DiscardIteration => try @import("../iteration.zig").discard(self, expression),
            .Call, .ValueCall => try invocation.value(self, expression, if (operation == .ValueCall) false else null),
        };
    }
};
