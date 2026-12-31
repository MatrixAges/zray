const std = @import("std");
const ir = @import("../ir.zig");
const model = @import("model.zig");
const Storage = @import("storage.zig");
const Value = @FieldType(ir.Expression, "value");

pub fn expression(self: *Storage, allocator: std.mem.Allocator, input: ir.Expression) std.mem.Allocator.Error!u32 {
    var source = input;
    const retained = retainedOffset(self, source);

    try Storage.Capacity.expression(self, allocator, source);

    if (retained) |first| restoreRetained(self, &source, first);

    const row: struct { model.ExpressionKind, u32, u32 } = switch (source.value) {
        .none => .{ .None, 0, 0 },
        .unit => .{ .Unit, 0, 0 },
        .integer => |value| .{ .Integer, @truncate(value), @truncate(value >> 32) },
        .negative_integer => |value| .{ .NegativeInteger, @truncate(value), @truncate(value >> 32) },
        .float => |value| blk: {
            const bits: u64 = @bitCast(value);

            break :blk .{ .Float, @truncate(bits), @truncate(bits >> 32) };
        },
        .string => |value| blk: {
            const index: u32 = @intCast(self.strings.items.len);

            self.strings.appendAssumeCapacity(value);

            break :blk .{ .String, index, 0 };
        },
        .boolean => |value| .{ .Boolean, @intFromBool(value), 0 },
        .some => |value| .{ .Some, @backingInt(value), 0 },
        .capture => |value| .{ .Capture, @backingInt(value), 0 },
        .await_task => |value| .{ .AwaitTask, @backingInt(value), 0 },
        .cancel_task => |value| .{ .CancelTask, @backingInt(value), 0 },
        .optional_value => |value| .{ .OptionalValue, @backingInt(value), 0 },
        .enum_value => |value| .{ .EnumValue, value, 0 },
        .error_value => |value| .{ .ErrorValue, value, 0 },
        .reference => |value| .{ .Reference, @backingInt(value), 0 },
        .store_get => |value| .{ .StoreGet, value, 0 },
        .length => |value| .{ .Length, @backingInt(value), 0 },
        .field => |value| .{ .Field, @backingInt(value.target), value.index },
        .tuple_field => |value| .{ .TupleField, @backingInt(value.target), value.index },
        .index => |value| .{ .Index, @backingInt(value.target), @backingInt(value.index) },
        .unary => |value| .{ .Unary, @backingInt(value.operand), operator(model.UnaryOperator, value.operator) },
        .union_value => |value| .{ .UnionValue, value.variant, optionalId(value.payload) },
        .list => |items| .{ .List, appendIds(self, items), @intCast(items.len) },
        .tuple => |items| .{ .Tuple, appendIds(self, items), @intCast(items.len) },
        .template => |items| .{ .Template, appendIds(self, items), @intCast(items.len) },
        .map => |entries| .{ .Map, mapEntries(self, entries), @intCast(entries.len) },
        .binary => |value| .{ .Binary, appendWords(self, &.{ @backingInt(value.left), @backingInt(value.right) }), operator(model.BinaryOperator, value.operator) },
        .conditional => |value| .{ .Conditional, appendWords(self, &.{ @backingInt(value.yes), @backingInt(value.no) }), @backingInt(value.condition) },
        .list_update => |value| .{ .ListUpdate, appendWords(self, &.{ @backingInt(value.index), @backingInt(value.value) }), @backingInt(value.target) },
        .task => |value| .{ .Task, task(self, value), @intCast(value.captures.len) },
        .parallel => |items| .{ .Parallel, parallel(self, items), @intCast(items.len) },
        .list_operation => |value| .{ .ListOperation, collection(self, value), @intCast(value.arguments.len) },
        .system_op => |value| .{ .SystemOp, systemOp(self, value), @intCast(value.arguments.len) },
        .transform => |value| .{ .Transform, transform(self, value), @intCast(value.parameters.len) },
        .scope => |value| .{ .Scope, scope(self, value), @intCast(value.bindings.len) },
        .iteration => |value| .{ .Iteration, iteration(self, value), @intFromBool(value.postcondition) },
        .call => |value| .{ .Call, call(self, value), @intCast(value.stores.len) },
        .match_expr => |value| .{ .Match, match(self, value), @intCast(value.arms.len) },
        .object => |value| .{ .Object, object(self, value), @intCast(value.fields.len) },
        .union_match => |value| .{ .UnionMatch, unionMatch(self, value), @intCast(value.arms.len) },
        .mut_ref => |value| .{ .MutRef, @backingInt(value), 0 },
        .mut_project => |value| .{ .MutProject, mutProject(self, value), @intFromBool(value.key != null) },
        .mut_write => |value| .{ .MutWrite, @backingInt(value.target), @backingInt(value.value) },
    };

    return header(self, row[0], row[1], row[2], source.type_id, source.span);
}

pub fn header(self: *Storage, kind: model.ExpressionKind, lhs: u32, rhs: u32, type_id: ir.TypeId, span: @FieldType(ir.Expression, "span")) u32 {
    const id: u32 = @intCast(self.kinds.items.len);

    self.kinds.appendAssumeCapacity(kind);
    self.types.appendAssumeCapacity(@backingInt(type_id));
    self.lhs.appendAssumeCapacity(lhs);
    self.rhs.appendAssumeCapacity(rhs);
    self.spans.appendSliceAssumeCapacity(&.{ span.start, span.end });

    return id;
}

fn optionalId(value: anytype) u32 {
    return if (value) |id| @backingInt(id) else model.none_id;
}

fn operator(comptime Kind: type, value: anytype) u32 {
    return @backingInt(model.convertEnum(Kind, value));
}

fn appendWords(self: *Storage, values: []const u32) u32 {
    const first: u32 = @intCast(self.extra.items.len);

    self.extra.appendSliceAssumeCapacity(values);

    return first;
}

fn appendIds(self: *Storage, values: anytype) u32 {
    const first: u32 = @intCast(self.extra.items.len);

    for (values) |value| self.extra.appendAssumeCapacity(@backingInt(value));

    return first;
}

fn mapEntries(self: *Storage, entries: []const ir.MapEntry) u32 {
    const first: u32 = @intCast(self.extra.items.len);

    for (entries) |entry| {
        self.extra.appendAssumeCapacity(@backingInt(entry.key));
        self.extra.appendAssumeCapacity(@backingInt(entry.value));
    }

    return first;
}

fn task(self: *Storage, value: ir.Task) u32 {
    const first = appendWords(self, &.{@backingInt(value.body)});

    _ = appendIds(self, value.captures);

    return first;
}

fn parallel(self: *Storage, values: []const ir.ParallelBranch) u32 {
    const first: u32 = @intCast(self.extra.items.len);

    for (values) |value| self.extra.appendAssumeCapacity(@backingInt(value.task));
    for (values) |value| self.extra.appendAssumeCapacity(value.field orelse model.none_id);

    return first;
}

fn collection(self: *Storage, value: @FieldType(Value, "list_operation")) u32 {
    const first = appendWords(self, &.{ operator(model.CollectionKind, value.kind), @backingInt(value.target) });

    _ = appendIds(self, value.arguments);

    return first;
}

fn systemOp(self: *Storage, value: @FieldType(Value, "system_op")) u32 {
    const first = appendWords(self, &.{ operator(model.SystemOpKind, value.kind), value.flags });

    _ = appendIds(self, value.arguments);

    return first;
}

fn transform(self: *Storage, value: ir.Transform) u32 {
    const first = appendWords(self, &.{
        operator(model.TransformKind, value.kind),
        @backingInt(value.target),
        @backingInt(value.body),
        optionalId(value.initial),
    });

    _ = appendIds(self, value.parameters);

    return first;
}

fn scope(self: *Storage, value: ir.Scope) u32 {
    const first = appendWords(self, &.{@backingInt(value.result)});

    for (value.bindings) |binding| self.extra.appendAssumeCapacity(optionalId(binding.symbol));
    for (value.bindings) |binding| self.extra.appendAssumeCapacity(@backingInt(binding.value));
    for (value.bindings) |binding| self.extra.appendAssumeCapacity(@intFromBool(binding.borrow));

    return first;
}

fn iteration(self: *Storage, value: ir.Iteration) u32 {
    return appendWords(self, &.{
        @backingInt(value.initial),
        @backingInt(value.condition_parameter),
        @backingInt(value.parameter),
        optionalId(value.environment_symbol),
        @backingInt(value.condition),
        @backingInt(value.body),
    });
}

fn call(self: *Storage, value: @FieldType(Value, "call")) u32 {
    const first = appendWords(self, &.{ @backingInt(value.function), @backingInt(value.argument) });

    _ = appendWords(self, value.stores);

    return first;
}

fn match(self: *Storage, value: ir.Match) u32 {
    const first = appendWords(self, &.{ optionalId(value.subject), @backingInt(value.fallback) });

    for (value.arms) |arm| self.extra.appendAssumeCapacity(@backingInt(arm.condition));
    for (value.arms) |arm| self.extra.appendAssumeCapacity(@backingInt(arm.result));

    return first;
}

fn object(self: *Storage, value: @FieldType(Value, "object")) u32 {
    const first = appendWords(self, &.{@intCast(value.evaluation.len)});

    for (value.fields) |field| self.extra.appendAssumeCapacity(field.index);
    for (value.fields) |field| self.extra.appendAssumeCapacity(@backingInt(field.value));

    _ = appendIds(self, value.evaluation);

    return first;
}

fn unionMatch(self: *Storage, value: ir.UnionMatch) u32 {
    const first = appendWords(self, &.{ @backingInt(value.subject), optionalId(value.fallback) });

    for (value.arms) |arm| self.extra.appendAssumeCapacity(arm.variant);
    for (value.arms) |arm| self.extra.appendAssumeCapacity(optionalId(arm.symbol));
    for (value.arms) |arm| self.extra.appendAssumeCapacity(@backingInt(arm.result));

    return first;
}

fn mutProject(self: *Storage, value: @FieldType(Value, "mut_project")) u32 {
    if (value.key) |key| {
        return appendWords(self, &.{ @backingInt(value.place), @backingInt(key), optionalId(value.default_value) });
    }

    return appendWords(self, &.{@backingInt(value.place)});
}

fn retainedOffset(self: *const Storage, source: ir.Expression) ?usize {
    return switch (source.value) {
        .list, .tuple, .template => |values| locateRetained(self.extra.items, values),
        .task => |value| locateRetained(self.extra.items, value.captures),
        .list_operation => |value| locateRetained(self.extra.items, value.arguments),
        .system_op => |value| locateRetained(self.extra.items, value.arguments),
        .transform => |value| locateRetained(self.extra.items, value.parameters),
        .call => |value| locateRetained(self.extra.items, value.stores),
        .object => |value| locateRetained(self.extra.items, value.evaluation),
        else => null,
    };
}

fn restoreRetained(self: *const Storage, source: *ir.Expression, first: usize) void {
    switch (source.value) {
        .list => |values| source.value.list = retainedSlice(ir.ExprId, self.extra.items, first, values.len),
        .tuple => |values| source.value.tuple = retainedSlice(ir.ExprId, self.extra.items, first, values.len),
        .template => |values| source.value.template = retainedSlice(ir.ExprId, self.extra.items, first, values.len),
        .task => |value| source.value.task.captures = retainedSlice(ir.SymbolId, self.extra.items, first, value.captures.len),
        .list_operation => |value| source.value.list_operation.arguments = retainedSlice(ir.ExprId, self.extra.items, first, value.arguments.len),
        .system_op => |value| source.value.system_op.arguments = retainedSlice(ir.ExprId, self.extra.items, first, value.arguments.len),
        .transform => |value| source.value.transform.parameters = retainedSlice(ir.SymbolId, self.extra.items, first, value.parameters.len),
        .call => |value| source.value.call.stores = self.extra.items[first..][0..value.stores.len],
        .object => |value| source.value.object.evaluation = retainedSlice(ir.ExprId, self.extra.items, first, value.evaluation.len),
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
    if (@typeInfo(Id).@"enum".tag_type != u32) @compileError("Incompatible retained ID representation");

    return @ptrCast(values[first..][0..count]);
}
