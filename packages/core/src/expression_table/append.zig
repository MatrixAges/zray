const std = @import("std");
const ir = @import("../ir.zig");
const model = @import("model.zig");
const Storage = @import("storage.zig");

pub fn expression(self: *Storage, allocator: std.mem.Allocator, input: ir.Expression) std.mem.Allocator.Error!u32 {
    var source = input;
    const retained = retainedOffset(self, source);

    try @import("storage.zig").Capacity.expression(self, allocator, source);
    if (retained) |first| restoreRetained(self, &source, first);

    const row: struct { model.ExpressionKind, usize } = switch (source.value) {
        .none => .{ .None, 0 },
        .unit => .{ .Unit, 0 },
        .integer => |value| blk: {
            const payload = self.integers.items.len;

            self.integers.appendAssumeCapacity(value);

            break :blk .{ .Integer, payload };
        },
        .negative_integer => |value| blk: {
            const payload = self.negative_integers.items.len;

            self.negative_integers.appendAssumeCapacity(value);

            break :blk .{ .NegativeInteger, payload };
        },
        .float => |value| blk: {
            const payload = self.floats.items.len;

            self.floats.appendAssumeCapacity(value);

            break :blk .{ .Float, payload };
        },
        .string => |value| blk: {
            const payload = self.strings.items.len;

            self.strings.appendAssumeCapacity(value);

            break :blk .{ .String, payload };
        },
        .boolean => |value| blk: {
            const payload = self.booleans.items.len;

            self.booleans.appendAssumeCapacity(value);

            break :blk .{ .Boolean, payload };
        },
        .some => |value| blk: {
            const payload = self.some.items.len;

            self.some.appendAssumeCapacity(@backingInt(value));

            break :blk .{ .Some, payload };
        },
        .capture => |value| blk: {
            const payload = self.captures.items.len;

            self.captures.appendAssumeCapacity(@backingInt(value));

            break :blk .{ .Capture, payload };
        },
        .await_task => |value| blk: {
            const payload = self.awaits.items.len;

            self.awaits.appendAssumeCapacity(@backingInt(value));

            break :blk .{ .AwaitTask, payload };
        },
        .cancel_task => |value| blk: {
            const payload = self.cancellations.items.len;

            self.cancellations.appendAssumeCapacity(@backingInt(value));

            break :blk .{ .CancelTask, payload };
        },
        .optional_value => |value| blk: {
            const payload = self.optional_values.items.len;

            self.optional_values.appendAssumeCapacity(@backingInt(value));

            break :blk .{ .OptionalValue, payload };
        },
        .enum_value => |value| blk: {
            const payload = self.enumerations.items.len;

            self.enumerations.appendAssumeCapacity(value);

            break :blk .{ .EnumValue, payload };
        },
        .error_value => |value| blk: {
            const payload = self.errors.items.len;

            self.errors.appendAssumeCapacity(value);

            break :blk .{ .ErrorValue, payload };
        },
        .reference => |value| blk: {
            const payload = self.references.items.len;

            self.references.appendAssumeCapacity(@backingInt(value));

            break :blk .{ .Reference, payload };
        },
        .store_get => |value| blk: {
            const payload = self.stores.items.len;

            self.stores.appendAssumeCapacity(value);

            break :blk .{ .StoreGet, payload };
        },
        .length => |value| blk: {
            const payload = self.lengths.items.len;

            self.lengths.appendAssumeCapacity(@backingInt(value));

            break :blk .{ .Length, payload };
        },
        .field => |value| blk: {
            const payload = self.projection_targets.items.len;

            self.projection_targets.appendAssumeCapacity(@backingInt(value.target));
            self.projection_indices.appendAssumeCapacity(value.index);

            break :blk .{ .Field, payload };
        },
        .tuple_field => |value| blk: {
            const payload = self.projection_targets.items.len;

            self.projection_targets.appendAssumeCapacity(@backingInt(value.target));
            self.projection_indices.appendAssumeCapacity(value.index);

            break :blk .{ .TupleField, payload };
        },
        .index => |value| blk: {
            const payload = self.index_targets.items.len;

            self.index_targets.appendAssumeCapacity(@backingInt(value.target));
            self.index_values.appendAssumeCapacity(@backingInt(value.index));

            break :blk .{ .Index, payload };
        },
        .unary => |value| blk: {
            const payload = self.unary_operands.items.len;

            self.unary_operators.appendAssumeCapacity(model.convertEnum(model.UnaryOperator, value.operator));
            self.unary_operands.appendAssumeCapacity(@backingInt(value.operand));

            break :blk .{ .Unary, payload };
        },
        .binary => |value| blk: {
            const payload = self.binary_left.items.len;

            self.binary_operators.appendAssumeCapacity(model.convertEnum(model.BinaryOperator, value.operator));
            self.binary_left.appendAssumeCapacity(@backingInt(value.left));
            self.binary_right.appendAssumeCapacity(@backingInt(value.right));

            break :blk .{ .Binary, payload };
        },
        .conditional => |value| blk: {
            const payload = self.conditional_conditions.items.len;

            self.conditional_conditions.appendAssumeCapacity(@backingInt(value.condition));
            self.conditional_yes.appendAssumeCapacity(@backingInt(value.yes));
            self.conditional_no.appendAssumeCapacity(@backingInt(value.no));

            break :blk .{ .Conditional, payload };
        },
        .list_update => |value| blk: {
            const payload = self.update_targets.items.len;

            self.update_targets.appendAssumeCapacity(@backingInt(value.target));
            self.update_indices.appendAssumeCapacity(@backingInt(value.index));
            self.update_values.appendAssumeCapacity(@backingInt(value.value));

            break :blk .{ .ListUpdate, payload };
        },
        .list => |value| .{ .List, @import("append.zig").Collections.sequence(self, value) },
        .tuple => |value| .{ .Tuple, @import("append.zig").Collections.sequence(self, value) },
        .template => |value| .{ .Template, @import("append.zig").Collections.sequence(self, value) },
        .list_operation => |value| .{ .ListOperation, @import("append.zig").Collections.collection(self, value) },
        .transform => |value| .{ .Transform, @import("append.zig").Collections.transform(self, value) },
        .task => |value| .{ .Task, @import("append.zig").Control.task(self, value) },
        .parallel => |value| .{ .Parallel, @import("append.zig").Control.parallel(self, value) },
        .iteration => |value| .{ .Iteration, @import("append.zig").Control.iteration(self, value) },
        .scope => |value| .{ .Scope, @import("append.zig").Aggregates.scope(self, value) },
        .call => |value| .{ .Call, @import("append.zig").Aggregates.call(self, value) },
        .match_expr => |value| .{ .Match, @import("append.zig").Aggregates.match(self, value) },
        .object => |value| .{ .Object, @import("append.zig").Aggregates.object(self, value) },
        .union_value => |value| .{ .UnionValue, @import("append.zig").Aggregates.unionValue(self, value) },
        .union_match => |value| .{ .UnionMatch, @import("append.zig").Aggregates.unionMatch(self, value) },
    };

    return header(self, row[0], row[1], source.type_id, source.span);
}

pub fn header(self: *Storage, kind: model.ExpressionKind, payload: usize, type_id: ir.TypeId, span: @FieldType(ir.Expression, "span")) u32 {
    const id: u32 = @intCast(self.kinds.items.len);

    self.kinds.appendAssumeCapacity(kind);
    self.payloads.appendAssumeCapacity(@intCast(payload));
    self.types.appendAssumeCapacity(@backingInt(type_id));
    self.span_start.appendAssumeCapacity(span.start);
    self.span_end.appendAssumeCapacity(span.end);

    return id;
}

fn retainedOffset(self: *const Storage, source: ir.Expression) ?usize {
    return switch (source.value) {
        .list, .tuple, .template => |values| locateRetained(self.sequence_items.items, values),
        .task => |value| locateRetained(self.task_captures.items, value.captures),
        .list_operation => |value| locateRetained(self.collection_arguments.items, value.arguments),
        .transform => |value| locateRetained(self.transform_parameters.items, value.parameters),
        .call => |value| locateRetained(self.call_stores.items, value.stores),
        .object => |value| locateRetained(self.object_evaluation_values.items, value.evaluation),
        else => null,
    };
}

fn restoreRetained(self: *const Storage, source: *ir.Expression, first: usize) void {
    switch (source.value) {
        .list => |values| source.value.list = retainedSlice(ir.ExprId, self.sequence_items.items, first, values.len),
        .tuple => |values| source.value.tuple = retainedSlice(ir.ExprId, self.sequence_items.items, first, values.len),
        .template => |values| source.value.template = retainedSlice(ir.ExprId, self.sequence_items.items, first, values.len),
        .task => |value| source.value.task.captures = retainedSlice(ir.SymbolId, self.task_captures.items, first, value.captures.len),
        .list_operation => |value| source.value.list_operation.arguments = retainedSlice(ir.ExprId, self.collection_arguments.items, first, value.arguments.len),
        .transform => |value| source.value.transform.parameters = retainedSlice(ir.SymbolId, self.transform_parameters.items, first, value.parameters.len),
        .call => |value| source.value.call.stores = self.call_stores.items[first..][0..value.stores.len],
        .object => |value| source.value.object.evaluation = retainedSlice(ir.ExprId, self.object_evaluation_values.items, first, value.evaluation.len),
        else => unreachable,
    }
}

fn locateRetained(backing: []const u32, values: anytype) ?usize {
    if (values.len == 0) return null;
    if (@sizeOf(@typeInfo(@TypeOf(values)).pointer.child) != @sizeOf(u32)) @compileError("Incompatible retained ID slice");

    const start = @intFromPtr(backing.ptr);
    const pointer = @intFromPtr(values.ptr);

    if (pointer < start or (pointer - start) % @sizeOf(u32) != 0) return null;

    const first = (pointer - start) / @sizeOf(u32);

    if (first > backing.len or values.len > backing.len - first) return null;

    return first;
}

fn retainedSlice(comptime Id: type, values: []const u32, first: usize, count: usize) []const Id {
    if (@sizeOf(Id) != @sizeOf(u32) or @alignOf(Id) != @alignOf(u32)) @compileError("Incompatible retained ID representation");

    return @as([*]const Id, @ptrCast(values.ptr))[first..][0..count];
}

pub const Aggregates = struct {
    pub fn scope(self: *Storage, value: ir.Scope) usize {
        const payload = scopeHeader(self, value.result, value.bindings.len);

        for (value.bindings) |binding| {
            self.scope_symbols.appendAssumeCapacity(if (binding.symbol) |symbol| @backingInt(symbol) else null);
            self.scope_values.appendAssumeCapacity(@backingInt(binding.value));
            self.scope_borrows.appendAssumeCapacity(binding.borrow);
        }

        return payload;
    }

    pub fn scopeHeader(self: *Storage, result: ir.ExprId, count: usize) usize {
        const payload = self.scope_results.items.len;

        self.scope_results.appendAssumeCapacity(@backingInt(result));
        self.scope_first.appendAssumeCapacity(@intCast(self.scope_symbols.items.len));
        self.scope_count.appendAssumeCapacity(@intCast(count));

        return payload;
    }

    pub fn call(self: *Storage, value: @FieldType(@FieldType(ir.Expression, "value"), "call")) usize {
        const payload = self.call_functions.items.len;

        self.call_functions.appendAssumeCapacity(@backingInt(value.function));
        self.call_arguments.appendAssumeCapacity(@backingInt(value.argument));
        self.call_store_first.appendAssumeCapacity(@intCast(self.call_stores.items.len));
        self.call_store_count.appendAssumeCapacity(@intCast(value.stores.len));
        self.call_stores.appendSliceAssumeCapacity(value.stores);

        return payload;
    }

    pub fn match(self: *Storage, value: ir.Match) usize {
        const payload = matchHeader(self, value.subject, value.fallback, value.arms.len);

        for (value.arms) |arm| {
            self.match_conditions.appendAssumeCapacity(@backingInt(arm.condition));
            self.match_results.appendAssumeCapacity(@backingInt(arm.result));
        }

        return payload;
    }

    pub fn matchHeader(self: *Storage, subject: ?ir.ExprId, fallback: ir.ExprId, count: usize) usize {
        const payload = self.match_subjects.items.len;

        self.match_subjects.appendAssumeCapacity(if (subject) |id| @backingInt(id) else null);
        self.match_fallbacks.appendAssumeCapacity(@backingInt(fallback));
        self.match_first.appendAssumeCapacity(@intCast(self.match_conditions.items.len));
        self.match_count.appendAssumeCapacity(@intCast(count));

        return payload;
    }

    pub fn object(self: *Storage, value: @FieldType(@FieldType(ir.Expression, "value"), "object")) usize {
        const payload = objectHeader(self, value.fields.len, value.evaluation.len);

        for (value.fields) |field| {
            self.object_field_indices.appendAssumeCapacity(field.index);
            self.object_field_values.appendAssumeCapacity(@backingInt(field.value));
        }

        for (value.evaluation) |evaluation| self.object_evaluation_values.appendAssumeCapacity(@backingInt(evaluation));

        return payload;
    }
    pub fn objectHeader(self: *Storage, fields: usize, evaluation: usize) usize {
        const payload = self.object_first.items.len;

        self.object_first.appendAssumeCapacity(@intCast(self.object_field_indices.items.len));
        self.object_count.appendAssumeCapacity(@intCast(fields));
        self.object_evaluation_first.appendAssumeCapacity(@intCast(self.object_evaluation_values.items.len));
        self.object_evaluation_count.appendAssumeCapacity(@intCast(evaluation));

        return payload;
    }

    pub fn unionValue(self: *Storage, value: ir.UnionValue) usize {
        const payload = self.union_variants.items.len;

        self.union_variants.appendAssumeCapacity(value.variant);
        self.union_payloads.appendAssumeCapacity(if (value.payload) |id| @backingInt(id) else null);

        return payload;
    }

    pub fn unionMatch(self: *Storage, value: ir.UnionMatch) usize {
        const payload = self.union_match_subjects.items.len;

        self.union_match_subjects.appendAssumeCapacity(@backingInt(value.subject));
        self.union_match_fallbacks.appendAssumeCapacity(if (value.fallback) |id| @backingInt(id) else null);
        self.union_match_first.appendAssumeCapacity(@intCast(self.union_match_variants.items.len));
        self.union_match_count.appendAssumeCapacity(@intCast(value.arms.len));

        for (value.arms) |arm| {
            self.union_match_variants.appendAssumeCapacity(arm.variant);
            self.union_match_symbols.appendAssumeCapacity(if (arm.symbol) |id| @backingInt(id) else null);
            self.union_match_results.appendAssumeCapacity(@backingInt(arm.result));
        }

        return payload;
    }
};

pub const Collections = struct {
    pub fn sequence(self: *Storage, values: []const ir.ExprId) usize {
        const payload = sequenceHeader(self, values.len);

        for (values) |value| self.sequence_items.appendAssumeCapacity(@backingInt(value));

        return payload;
    }
    pub fn sequenceHeader(self: *Storage, count: usize) usize {
        const payload = self.sequence_first.items.len;

        self.sequence_first.appendAssumeCapacity(@intCast(self.sequence_items.items.len));
        self.sequence_count.appendAssumeCapacity(@intCast(count));

        return payload;
    }

    pub fn collection(self: *Storage, value: @FieldType(@FieldType(ir.Expression, "value"), "list_operation")) usize {
        const payload = collectionHeader(self, value.kind, value.target, value.arguments.len);

        for (value.arguments) |argument| self.collection_arguments.appendAssumeCapacity(@backingInt(argument));

        return payload;
    }

    const Collection = @FieldType(@FieldType(ir.Expression, "value"), "list_operation");

    pub fn collectionHeader(self: *Storage, kind: @FieldType(Collection, "kind"), target: ir.ExprId, count: usize) usize {
        const payload = self.collection_kinds.items.len;

        self.collection_kinds.appendAssumeCapacity(model.convertEnum(model.CollectionKind, kind));
        self.collection_targets.appendAssumeCapacity(@backingInt(target));
        self.collection_first.appendAssumeCapacity(@intCast(self.collection_arguments.items.len));
        self.collection_count.appendAssumeCapacity(@intCast(count));

        return payload;
    }

    pub fn transform(self: *Storage, value: ir.Transform) usize {
        const payload = transformHeader(self, value);

        for (value.parameters) |parameter| self.transform_parameters.appendAssumeCapacity(@backingInt(parameter));

        return payload;
    }
    pub fn transformHeader(self: *Storage, value: ir.Transform) usize {
        const payload = self.transform_kinds.items.len;

        self.transform_kinds.appendAssumeCapacity(model.convertEnum(model.TransformKind, value.kind));
        self.transform_targets.appendAssumeCapacity(@backingInt(value.target));
        self.transform_bodies.appendAssumeCapacity(@backingInt(value.body));
        self.transform_initials.appendAssumeCapacity(if (value.initial) |initial| @backingInt(initial) else null);
        self.transform_first.appendAssumeCapacity(@intCast(self.transform_parameters.items.len));
        self.transform_count.appendAssumeCapacity(@intCast(value.parameters.len));

        return payload;
    }
};

pub const Control = struct {
    pub fn task(self: *Storage, value: ir.Task) usize {
        const payload = self.task_bodies.items.len;

        self.task_bodies.appendAssumeCapacity(@backingInt(value.body));
        self.task_capture_first.appendAssumeCapacity(@intCast(self.task_captures.items.len));
        self.task_capture_count.appendAssumeCapacity(@intCast(value.captures.len));
        for (value.captures) |capture| self.task_captures.appendAssumeCapacity(@backingInt(capture));

        return payload;
    }
    pub fn parallel(self: *Storage, values: []const ir.ParallelBranch) usize {
        const payload = self.parallel_first.items.len;

        self.parallel_first.appendAssumeCapacity(@intCast(self.parallel_tasks.items.len));
        self.parallel_count.appendAssumeCapacity(@intCast(values.len));

        for (values) |value| {
            self.parallel_tasks.appendAssumeCapacity(@backingInt(value.task));
            self.parallel_fields.appendAssumeCapacity(value.field);
        }

        return payload;
    }

    pub fn iteration(self: *Storage, value: ir.Iteration) usize {
        const payload = self.iteration_initials.items.len;

        self.iteration_initials.appendAssumeCapacity(@backingInt(value.initial));
        self.iteration_condition_parameters.appendAssumeCapacity(@backingInt(value.condition_parameter));
        self.iteration_parameters.appendAssumeCapacity(@backingInt(value.parameter));
        self.iteration_environment_symbols.appendAssumeCapacity(if (value.environment_symbol) |id| @backingInt(id) else null);
        self.iteration_conditions.appendAssumeCapacity(@backingInt(value.condition));
        self.iteration_bodies.appendAssumeCapacity(@backingInt(value.body));
        self.iteration_postconditions.appendAssumeCapacity(value.postcondition);

        return payload;
    }
};
