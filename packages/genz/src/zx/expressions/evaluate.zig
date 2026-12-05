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
const ValueMode = @typeInfo(@FieldType(std.meta.Child(regular_entry.Input), "value_mode")).optional.child;
const Probe = @import("../expression_map.zig").Probe;
pub const Api = @import("execution_abi").layouts.@"zig:lowering_host";

const Mode = struct {
    collection_layout: ?node.ExpressionId = null,
    collection_removed: bool = false,
    union_layout: bool = false,
    object_layout: bool = false,
    value_mode: ?ValueMode = null,
    match_layout: ?bool = null,
};

const Outcome = union(enum) {
    ready: node.ExpressionId,
    regular: Probe,
    term: struct { operation: Api.LowerTerm, id: ir.ExprId },
};

pub fn lower(self: *Lower, id: ir.ExprId, active: ?*Iteration, probe: Probe) Lower.Error!node.ExpressionId {
    var outcome = if (active) |context|
        try evaluate(buffered_entry, self, id, context, probe, .{})
    else
        try evaluate(regular_entry, self, id, null, probe, .{});

    if (outcome == .regular) {
        if (self.cache.read(id, self.cache_reads, outcome.regular)) |expression| return expression;

        outcome = try evaluate(regular_entry, self, id, null, .{}, .{});
    }

    return switch (outcome) {
        .ready => |expression| expression,
        .term => |term| Terms.term(self, term.id, term.operation),
        .regular => unreachable,
    };
}

pub fn consumeConsumer(self: *Lower, allocator: std.mem.Allocator, source: anytype) Lower.Error!?u32 {
    const entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "ExecuteSimd", "execute_simd");
    const Request = std.meta.Child(entry.Input);
    const Progress = std.meta.Child(@typeInfo(@FieldType(Request, "consumer")).optional.child);
    const Resolved = std.meta.Child(@typeInfo(@FieldType(Progress, "resolved")).optional.child);
    const ast_writer = AstWriterStorage.init(self);
    const writer = ast_writer.bind();
    var resolved: ?*const Resolved = null;
    var progress: Resolved = undefined;

    while (true) {
        const cache = &self.cache;

        var request: Request = .{
            .simd = null,
            .receipt = null,
            .host = &.{ .frame = @ptrCast(self), .writer = @ptrCast(&writer) },
            .consumer = &.{
                .source = zx.columns.pointer(@FieldType(Progress, "source"), source),
                .facts = &.{
                    .count = cache.count,
                    .current_gen = cache.current_gen,
                    .gens = cache.gens.items,
                    .values = cache.values.items,
                    .store_mode = @fromBackingInt(@backingInt(self.program.store_mode)),
                    .store_count = self.program.stores.count(),
                    .capture = self.capture != null,
                },
                .resolved = resolved,
            },
        };

        const response = try runExchange(entry, self, allocator, &request, null);
        const outcome = response.consumer.?;
        const pending = outcome.pending orelse return outcome.root;
        const attempt = pending.attempt;
        const result = try @import("../iteration.zig").consume(self, @fromBackingInt(attempt.value), .{ .symbol = @fromBackingInt(attempt.symbol), .result = @fromBackingInt(attempt.result), .layout = attempt.layout });
        progress = .{ .cursor = pending.cursor, .choice = pending.choice, .root = if (result) |v| @backingInt(v) else null };
        resolved = &progress;
    }
}

fn refreshViews(self: *Lower, state_view: anytype, stack_view: anytype, cache_view: anytype) void {
    if (@TypeOf(state_view) != @TypeOf(null)) state_view.* = self.state_symbols.view(std.meta.Child(@TypeOf(state_view)));
    if (@TypeOf(stack_view) != @TypeOf(null)) stack_view.* = self.stack_symbols.view(std.meta.Child(@TypeOf(stack_view)));
    if (@TypeOf(cache_view) != @TypeOf(null)) cache_view.* = self.cache.view(std.meta.Child(@TypeOf(cache_view)));
}

fn runResume(comptime entry: type, self: *Lower, allocator: std.mem.Allocator, input: *std.meta.Child(entry.Input), state_view: anytype, stack_view: anytype, cache_view: anytype) Lower.Error!entry.Output {
    const Resume = std.meta.Child(std.meta.Child(@FieldType(std.meta.Child(entry.Input), "resume")));
    const Receipt = std.meta.Child(@FieldType(Resume, "receipt"));
    var receipt: Receipt = undefined;
    var outcome = entry.executeIn(allocator, input) catch |err| return publication.failure(err);

    while (outcome.work) |work| {
        receipt = try @import("requests.zig").resolve(self, allocator, work, Receipt);

        refreshViews(self, state_view, stack_view, cache_view);

        input.@"resume" = &.{ .state = outcome, .receipt = &receipt };

        outcome = entry.executeIn(allocator, input) catch |err| return publication.failure(err);
    }

    return outcome;
}

pub fn runExchange(comptime entry: type, self: *Lower, allocator: std.mem.Allocator, input: *std.meta.Child(entry.Input), initial: ?entry.Output) Lower.Error!entry.Output {
    return runExchangeWithViews(entry, self, allocator, input, initial, null, null, null);
}

fn runExchangeWithViews(comptime entry: type, self: *Lower, allocator: std.mem.Allocator, input: *std.meta.Child(entry.Input), initial: ?entry.Output, state_view: anytype, stack_view: anytype, cache_view: anytype) Lower.Error!entry.Output {
    var output = initial orelse entry.executeIn(allocator, input) catch |err| return publication.failure(err);

    while (output.work) |work| {
        const id: ir.ExprId = @fromBackingInt(work.child);
        const layout = if (@hasField(std.meta.Child(@TypeOf(work)), "layout")) work.layout else false;
        const resolved = if (layout) try value(self, id) else try self.expr(id);

        refreshViews(self, state_view, stack_view, cache_view);

        input.receipt = &.{ .work = work, .value = @backingInt(resolved) };
        output = entry.executeIn(allocator, input) catch |err| return publication.failure(err);
    }

    return output;
}

fn evaluate(comptime entry: type, self: *Lower, id: ir.ExprId, active: ?*Iteration, probe: Probe, mode: Mode) Lower.Error!Outcome {
    const Input = std.meta.Child(entry.Input);
    const References = std.meta.Child(@FieldType(Input, "references"));
    const Member = std.meta.Child(@FieldType(References, "stack"));
    const Splice = std.meta.Child(@FieldType(Input, "splice"));
    const ActiveCache = std.meta.Child(@typeInfo(@FieldType(Splice, "iteration")).optional.child);
    const ast_writer = AstWriterStorage.init(self);
    const writer = ast_writer.bind();
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), self.program.types);
    var regular_cache = self.cache.view(std.meta.Child(@FieldType(Splice, "regular")));
    var iter_cache = if (self.iteration_value) |context| context.cache.view(ActiveCache) else undefined;
    var stack_view = self.stack_symbols.view(Member);
    var state_view = self.state_symbols.view(Member);
    const references: References = .{ .names = self.names, .stack = &stack_view, .state = &state_view, .active = self.state_active, .public_value_output = self.public_value_output, .thread = self.thread_state };
    const splice: Splice = .{ .regular = &regular_cache, .iteration = if (self.iteration_value != null) &iter_cache else null };
    var input: Input = undefined;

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
        input.buffered = &.{ .layouts = zx.columns.slice(@FieldType(Buffered, "layouts"), self.layout_types), .inline_lists = context.inline_lists, .symbols = &context.symbols.view(std.meta.Child(@FieldType(Buffered, "symbols"))), .probe = &probe.view(std.meta.Child(@FieldType(Buffered, "probe"))), .argument_id = if (context.argument) |a| @backingInt(a.id) else null, .argument_value = if (context.argument) |a| @backingInt(a.value) else null, .store_backed = self.placement.store_backed };
        input.cache = splice.iteration.?;
        input.value_functions = self.value_functions;
        input.receipt = null;
        input.condition = null;
        input.unpacked = null;

        var output = try runExchangeWithViews(entry, self, allocator, &input, null, &state_view, &stack_view, &regular_cache);

        if (output.request) |request| {
            if (request.regular) |prior| return .{ .regular = .{ .checked = prior.checked, .value = prior.value } };
            if (request.term) |term| return .{ .term = .{ .operation = term.operation, .id = @fromBackingInt(term.id) } };
            if (request.call) |value_call| return .{ .ready = try Terms.invocation.iteration(context, allocator, &writer, id, value_call) };

            if (request.branches) |b| {
                input.condition = &.{ .condition = @backingInt(try self.expr(@fromBackingInt(b.@"test"))), .yes = @backingInt(try self.expr(@fromBackingInt(b.yes))), .no = @backingInt(try self.expr(@fromBackingInt(b.no))) };
            } else {
                const prior = request.unpack.?;

                input.unpacked = @backingInt(try self.regularWithCache(id, .{ .checked = prior.checked, .value = prior.value }));
            }

            refreshViews(self, &state_view, &stack_view, &regular_cache);

            iter_cache = context.cache.view(ActiveCache);
            output = entry.executeIn(allocator, &input) catch |err| return publication.failure(err);
        }

        const ready = output.ready.?;

        if (ready.declarations) |span| try context.declarations.append(publication.unpackSpan(span));

        if (ready.reused) {
            if (context.reads.len == 0) {
                context.reads = try self.workspace.alloc(u64, self.program.expressions.count());

                @memset(context.reads, 0);
            }

            context.reads[@backingInt(id)] += 1;
        }

        if (ready.used_symbol) |symbol| self.used[symbol] = true;

        return .{ .ready = @fromBackingInt(ready.expression) };
    } else {
        const row = self.program.expression(id);
        const is_object = mode.value_mode == null and mode.match_layout == null and row.value == .object;
        const eval_keys = if (is_object) row.value.object.evaluation else &.{};
        const saved_cache = if (is_object) try self.cache.snapshot(allocator, eval_keys) else &.{};

        defer if (is_object) self.cache.restore(self.allocator, eval_keys, saved_cache);

        const match_subject = if (mode.match_layout != null) row.value.match_expr.subject else null;
        const previous_match = if (match_subject) |key| self.cache.get(key) else null;

        defer if (match_subject) |key| {
            if (self.cache.get(key) != previous_match) self.cache.restoreEntry(self.allocator, key, previous_match);
        };

        const allow_thread_return = self.thread_return;

        if (is_object) self.thread_return = false;

        defer self.thread_return = allow_thread_return;

        const Store = std.meta.Child(@FieldType(Input, "store"));
        const Conversion = @import("../state_value/conversion.zig").Emission;
        var conversion_types: Conversion.Types = undefined;
        var conversion_tables: Conversion.Tables = undefined;
        const conversion = Conversion.borrowSource(self, &writer, &conversion_types, &conversion_tables);
        const CollectionLoop = std.meta.Child(std.meta.Child(@FieldType(Input, "collection_loop")));
        const collection_loop: CollectionLoop = if (self.loop_fields) |f| .{ .type_id = f.type_id, .seed = f.seed, .capacity = if (f.capacity) |limit| &.{ .operation = limit.operation, .source = limit.source } else null } else undefined;

        input.conversion = zx.columns.pointer(@FieldType(Input, "conversion"), &conversion);
        input.store = &.{ .queries = zx.columns.slice(@FieldType(Store, "queries"), self.state_plan.queries), .active = self.state_active, .count = self.program.stores.count(), .mode = zx.columns.view(@FieldType(Store, "mode"), self.program.store_mode), .ephemeral_getters = self.placement.ephemeral_getters };
        input.projection = &.{ .field_names = self.program.types.field_names, .selected = self.state_plan.selected, .unboxed = self.state_plan.unboxed, .element_storage = self.state_plan.element_storage, .value_functions = self.value_functions, .flags = std.mem.sliceAsBytes(self.plan.flags), .iteration = self.iteration_value != null, .loop_fields = if (self.loop_fields) |f| &.{ .states = f.states, .borrowed = f.borrowed } else null };
        const FunctionsView = std.meta.Child(@FieldType(Input, "functions"));
        const FunctionsExtField = @FieldType(FunctionsView, "external");
        var functions_view: FunctionsView = undefined;
        var functions_ext: if (@typeInfo(FunctionsExtField) == .pointer) std.meta.Child(FunctionsExtField) else FunctionsExtField = undefined;

        ir.FunctionTable.bind(FunctionsView, &functions_view, &functions_ext, &self.program.functions);

        input.functions = &functions_view;
        input.native_names = self.program.native_modules.import_names;
        input.update = &.{ .first = self.plan.slot_first, .transfers = self.plan.transfers, .store_backed = self.placement.store_backed, .deferred_lists = self.deferred_lists, .iteration = self.iteration_value != null or self.loop_fields != null, .may_grow = self.may_grow, .shared = self.shared_types };
        input.collection_loop = if (self.loop_fields != null) &collection_loop else null;
        input.collection_layout = if (mode.collection_layout) |target| @backingInt(target) else null;
        input.collection_removed = mode.collection_removed;
        input.union_layout = mode.union_layout;
        input.named = self.type_names != null;
        input.comparisons = @ptrCast(self.comparisons.items);
        input.object = &.{ .layout_only = mode.object_layout, .thread_return = allow_thread_return, .projection_layout = if (self.loop_fields) |f| f.layout else null, .symbol_types = self.program.symbols.types, .borrowed = self.state_plan.borrowed, .cache_reads = self.cache_reads };
        input.value_mode = mode.value_mode;
        input.match_layout = mode.match_layout;
        input.@"resume" = null;
        const output = try runResume(entry, self, allocator, &input, &state_view, &stack_view, &regular_cache);

        self.uses_context = self.uses_context or output.uses_context;
        self.uses_io = self.uses_io or output.uses_io;

        if (output.comparison) |child| try self.comparisons.append(self.allocator, @fromBackingInt(child));
        if (output.used_symbol) |symbol| self.used[symbol] = true;
        if (output.term) |term| return .{ .term = .{ .operation = term.operation, .id = @fromBackingInt(term.id) } };

        return .{ .ready = @fromBackingInt(output.expression.?) };
    }
}

pub fn value(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId { return valueMode(self, id, .Normal); }
pub fn capture(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId { return valueMode(self, id, .Capture); }
pub fn tuple(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId { return valueMode(self, id, .Tuple); }
pub fn objectValue(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId { return (try evaluate(regular_entry, self, id, null, .{}, .{ .object_layout = true })).ready; }

fn valueMode(self: *Lower, id: ir.ExprId, mode: ValueMode) Lower.Error!node.ExpressionId {
    return switch (try evaluate(regular_entry, self, id, null, .{}, .{ .value_mode = mode })) {
        .ready => |expression| expression,
        .term => |term| Terms.term(self, term.id, term.operation),
        .regular => unreachable,
    };
}

const Terms = struct {
    const scope = @import("../scope.zig");
    const invocation = @import("../invocation/execute.zig");

    fn collection(self: *Lower, id: ir.ExprId, layout: ?node.ExpressionId, removed_only: bool) Lower.Error!node.ExpressionId { return (try evaluate(regular_entry, self, id, null, .{}, .{ .collection_layout = layout, .collection_removed = removed_only })).ready; }

    fn term(self: *Lower, expression: ir.ExprId, operation: Api.LowerTerm) Lower.Error!node.ExpressionId {
        const row = self.program.expression(expression);

        return switch (operation) {
            .Match, .ValueMatch => (try evaluate(regular_entry, self, expression, null, .{}, .{ .match_layout = operation == .ValueMatch })).ready,
            .UnionValue, .ValueUnionValue, .UnionMatch, .ValueUnionMatch => (try evaluate(regular_entry, self, expression, null, .{}, .{ .union_layout = operation == .ValueUnionValue or operation == .ValueUnionMatch })).ready,
            .Object, .ValueObject => (try evaluate(regular_entry, self, expression, null, .{}, .{ .object_layout = operation == .ValueObject })).ready,
            .BufferedList, .BufferedAggregate => try Iteration.Literals.lower(self.iteration_value.?, expression, row),
            .Collection => try collection(self, expression, null, false),
            .CollectionLayout => try collection(self, expression, try self.layoutExpr(row.type_id), false),
            .BufferedCollection => try collection(self, expression, @fromBackingInt(try @import("../types.zig").materializeType(self, @backingInt(row.type_id), .ActiveIterationType)), false),
            .RemovedCollection => try collection(self, expression, null, true),
            .Transform => try @import("../transform/execution.zig").lower(self, expression, row.value.transform),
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
