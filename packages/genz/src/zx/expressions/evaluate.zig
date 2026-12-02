const std = @import("std");
const publication = @import("../construction/publication.zig");
const AstWriterStorage = publication.Writer;
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const Iteration = @import("../iteration_value/root.zig");
const regular_entry = @import("generated_lower_parallel");
const buffered_entry = @import("generated_lower_buffered");
const value_entry = @import("generated_lower_value");
const Probe = @import("../expression_map.zig").Probe;

pub const Api = @import("execution_abi").layouts.@"zig:lowering_host";

pub inline fn borrow(frame: *anyopaque) *Lower {
    return @ptrCast(@alignCast(frame));
}

const CachePublisher = struct {
    lowering: *Lower,
    pub fn commit(self: CachePublisher, pending: anytype) Lower.Error!void {
        const entry = pending.store_0 orelse return;

        try self.lowering.cache.put(self.lowering.allocator, @fromBackingInt(entry.id), @fromBackingInt(entry.value));
    }
};

const BufferedHost = struct {
    context: *Iteration,
    previous: @FieldType(Iteration, "argument") = null,
    binding: @FieldType(Iteration, "argument_binding") = null,
    pub fn commit(self: *BufferedHost, pending: buffered_entry.zx_pending) Lower.Error!void {
        inline for (@typeInfo(buffered_entry.zx_pending).@"struct".field_names) |slot| {
            if (@field(pending, slot)) |change| {
                if (comptime @hasField(std.meta.Child(@TypeOf(change)), "operand")) {
                    const context = self.context;
                    const operand: ir.ExprId = @fromBackingInt(change.operand);
                    const argument_value: node.ExpressionId = @fromBackingInt(change.value);
                    self.binding = try context.lowering.cache.bind(context.lowering.allocator, operand, argument_value);
                    self.previous = context.argument;
                    context.argument = .{ .id = operand, .value = argument_value };
                } else {
                    try self.context.declarations.append(publication.unpackSpan(change.span));
                }
            }
        }
    }

    fn restore(self: *const BufferedHost) void {
        if (self.binding) |binding| {
            binding.restore();

            self.context.argument = self.previous;
        }
    }
};

pub fn lower(self: *Lower, id: ir.ExprId, active: ?*Iteration, probe: Probe) Lower.Error!node.ExpressionId {
    if (active) |context| return evaluate(buffered_entry, self, id, context, probe);

    return evaluate(regular_entry, self, id, null, probe);
}

fn evaluate(comptime entry: type, self: *Lower, id: ir.ExprId, active: ?*Iteration, probe: Probe) Lower.Error!node.ExpressionId {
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

    var input: Input = undefined;

    input.frame = @ptrCast(self);
    input.writer = @ptrCast(&writer);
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

        var host: BufferedHost = .{ .context = context };

        defer host.restore();

        const output = entry.executeIn(allocator, &input, &host) catch |err| return publication.failure(err);

        if (output.reused) try context.reads.increment(self.allocator, id);
        if (output.used_symbol) |symbol| self.used[symbol] = true;

        return @fromBackingInt(output.expression);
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

        const output = try @import("../tasks/worker.zig").launchIn(entry, self, allocator, &input);

        self.uses_context = self.uses_context or output.uses_context;
        self.uses_io = self.uses_io or output.uses_io;

        if (output.used_symbol) |symbol| self.used[symbol] = true;

        return @fromBackingInt(output.expression);
    }
}

pub fn value(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId {
    const Input = std.meta.Child(value_entry.Input);
    const Expressions = std.meta.Child(@FieldType(Input, "expressions"));
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), self.program.types);
    const expressions = zx.columns.borrow(Expressions, @as(*const ir.ExpressionTable, &self.program.expressions));
    const ast_writer = AstWriterStorage.init(self);
    const writer = ast_writer.bind();

    const input: Input = .{
        .frame = @ptrCast(self),
        .writer = @ptrCast(&writer),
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
    };

    return invokeBuffered(self, value_entry, &input, 512);
}

pub fn invokeBuffered(self: *Lower, comptime entry: type, input: entry.Input, comptime capacity: usize) Lower.Error!node.ExpressionId {
    return executeBuffered(self, entry, input, capacity, .{});
}

fn executeBuffered(self: *Lower, comptime entry: type, input: entry.Input, comptime capacity: usize, arguments: anytype) Lower.Error!node.ExpressionId {
    _ = capacity;

    const mark = self.expr_scratch.checkpoint();

    defer self.expr_scratch.rewindRetainingCapacity(mark);

    return @fromBackingInt(@call(.auto, entry.executeIn, .{ self.expr_scratch.allocator(), input } ++ arguments) catch |err| return publication.failure(err));
}

fn lowerMatch(self: *Lower, id: ir.ExprId, layout: bool) Lower.Error!node.ExpressionId {
    const subject = self.program.expression(id).value.match_expr.subject;
    const previous = if (subject) |key| self.cache.get(key) else null;

    defer if (subject) |key| {
        if (self.cache.get(key) != previous) self.cache.restoreEntry(self.allocator, key, previous);
    };

    const entry = @import("generated_lower_match_result");
    const Input = std.meta.Child(entry.Input);
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), self.program.types);
    const ast_writer = AstWriterStorage.init(self);
    const writer = ast_writer.bind();

    const input: Input = .{
        .frame = @ptrCast(self),
        .writer = @ptrCast(&writer),
        .expressions = &zx.columns.borrow(std.meta.Child(@FieldType(Input, "expressions")), @as(*const ir.ExpressionTable, &self.program.expressions)),
        .types = &types,
        .id = @backingInt(id),
        .layout = layout,
    };

    const publisher: CachePublisher = .{ .lowering = self };

    return executeBuffered(self, entry, &input, std.heap.page_size_min, .{publisher});
}

pub const Native = struct {
    const Error = Lower.Error;
    const aggregate = @import("../aggregate.zig");
    const collections = @import("../collections/workflow.zig");
    const scope = @import("../scope.zig");
    const mode_types = @import("../iteration_value/types.zig");
    const invocation = @import("../invocation/execute.zig");

    pub fn lowerExpression(frame: *anyopaque, id: u32, checked: bool, cached: ?u32, access: ?Api.ExpressionAccess, capture: ?*const Api.OperandCapture) Error!u32 {
        const self = borrow(frame);
        const expression: ir.ExprId = @fromBackingInt(id);
        const probe: Probe = .{ .checked = checked, .value = cached };

        if (access) |mode| return @backingInt(switch (mode) {
            .Regular => try self.regularWithCache(expression, probe),
            .Value => try value(self, expression),
            .ThreadReturn => blk: {
                const prior = self.thread_return;

                self.thread_return = true;
                defer self.thread_return = prior;

                break :blk try value(self, expression);
            },
        });

        const previous = self.capture;

        if (capture) |boundary| {
            self.capture = .{
                .name = boundary.name,
                .label = boundary.label,
                .failure = @fromBackingInt(boundary.failure),
            };
        }

        defer if (capture != null) {
            self.capture = previous;
        };

        return @backingInt(try self.exprWithCache(expression, probe));
    }
    pub fn lowerTerm(frame: *anyopaque, id: u32, operation: Api.LowerTerm) Error!u32 {
        const self = borrow(frame);
        const expression: ir.ExprId = @fromBackingInt(id);
        const row = self.program.expression(expression);

        return @backingInt(switch (operation) {
            .Match, .ValueMatch => try lowerMatch(self, expression, operation == .ValueMatch),
            .UnionValue, .ValueUnionValue => try @import("../tagged_union.zig").value(self, expression, operation == .ValueUnionValue),
            .UnionMatch, .ValueUnionMatch => try @import("../tagged_union.zig").matchExpr(self, expression, operation == .ValueUnionMatch),
            .Object => try aggregate.object(self, expression, row.value.object),
            .ValueObject => try aggregate.objectValue(self, expression),
            .BufferedList, .BufferedAggregate => try Iteration.Literals.lower(self.iteration_value.?, expression, row),
            .Collection => try collections.run(self, expression, null, false),
            .CollectionLayout => try collections.run(self, expression, try self.layoutExpr(row.type_id), false),
            .BufferedCollection => try collections.run(self, expression, try mode_types.get(self.iteration_value.?, row.type_id), false),
            .RemovedCollection => try collections.run(self, expression, null, true),
            .Transform => try @import("../transform.zig").lower(self, expression, row.value.transform),
            .Scope => try scope.lower(self, row.value.scope),
            .ValueScope => try scope.lowerValue(self, row.value.scope),
            .BufferedScope => try scope.GeneratedScope.iteration(self.iteration_value.?, row.value.scope),
            .Iteration => try @import("../iteration.zig").lower(self, expression, row.value.iteration),
            .ValueIteration => try @import("../iteration.zig").lowerValue(self, expression, row.value.iteration),
            .DiscardIteration => try @import("../iteration.zig").discard(self, expression),
            .Call, .ValueCall => try invocation.value(self, expression, if (operation == .ValueCall) false else null),
        });
    }
};
