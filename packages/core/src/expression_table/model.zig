const std = @import("std");
const schema = @import("../ir/schema.zig");
const Layout = schema.Expressions;

pub const ExpressionKind = if (schema.generated) schema.Columns.ExpressionKind else enum {
    Integer,
    NegativeInteger,
    Float,
    String,
    Boolean,
    None,
    Unit,
    Some,
    Capture,
    Task,
    AwaitTask,
    CancelTask,
    Parallel,
    OptionalValue,
    EnumValue,
    ErrorValue,
    Reference,
    StoreGet,
    Field,
    Index,
    Length,
    List,
    Tuple,
    TupleField,
    Template,
    ListOperation,
    Transform,
    Scope,
    Iteration,
    ListUpdate,
    Call,
    Unary,
    Binary,
    Conditional,
    Match,
    Object,
};

pub const CollectionKind = if (schema.generated) schema.Columns.CollectionKind else enum {
    Push,
    Pop,
    Sort,
    Reverse,
    Splice,
    Concat,
    Slice,
};

pub const TransformKind = if (schema.generated) schema.Columns.TransformKind else enum {
    Map,
    Filter,
    Reduce,
    Every,
    Some,
    Sort,
};

pub const UnaryOperator = if (schema.generated) schema.Columns.UnaryOperator else enum {
    Negate,
    Not,
};

pub const BinaryOperator = if (schema.generated) schema.Columns.BinaryOperator else enum {
    Coalesce,
    Add,
    Subtract,
    Multiply,
    Divide,
    Remainder,
    Equal,
    NotEqual,
    Less,
    LessEqual,
    Greater,
    GreaterEqual,
    LogicalAnd,
    LogicalOr,
};

pub const Table = struct {
    pub fn count(self: Table) usize {
        return self.kinds.len;
    }

    pub fn at(self: Table, index: usize) @import("row.zig").Expression {
        return @import("row.zig").Reader.expression(&self, index);
    }

    pub fn get(self: Table, id: @import("../ir.zig").ExprId) @import("row.zig").Expression {
        return self.at(@backingInt(id));
    }
    /// The function the expression at `index` calls, read without decoding the rest of its row.
    pub fn callee(self: Table, index: usize) ?@import("../ir.zig").FunctionId {
        return if (self.kinds[index] == .Call) @fromBackingInt(self.call_functions[self.payloads[index]]) else null;
    }
    /// Whether the expression at `index` starts, awaits or cancels tasks.
    pub fn concurrent(self: Table, index: usize) bool {
        return switch (self.kinds[index]) {
            .Task, .AwaitTask, .CancelTask, .Parallel => true,
            else => false,
        };
    }

    pub const validStructure = @import("model.zig").Validation.structure;

    pub fn fromValues(allocator: @import("std").mem.Allocator, values: []const @import("../ir.zig").Expression) @import("std").mem.Allocator.Error!Table {
        var storage: @import("storage.zig") = .{};

        errdefer storage.deinit(allocator);

        for (values) |value| _ = try storage.append(allocator, value);

        return storage.finish(allocator);
    }

    awaits: schema.column(Layout, "awaits", []const u32) = &.{},
    binary_left: schema.column(Layout, "binary_left", []const u32) = &.{},
    binary_operators: schema.column(Layout, "binary_operators", []const BinaryOperator) = &.{},
    binary_right: schema.column(Layout, "binary_right", []const u32) = &.{},
    booleans: schema.column(Layout, "booleans", []const bool) = &.{},
    call_arguments: schema.column(Layout, "call_arguments", []const u32) = &.{},
    call_functions: schema.column(Layout, "call_functions", []const u32) = &.{},
    call_store_count: schema.column(Layout, "call_store_count", []const u32) = &.{},
    call_store_first: schema.column(Layout, "call_store_first", []const u32) = &.{},
    call_stores: schema.column(Layout, "call_stores", []const u32) = &.{},
    cancellations: schema.column(Layout, "cancellations", []const u32) = &.{},
    captures: schema.column(Layout, "captures", []const u32) = &.{},
    collection_arguments: schema.column(Layout, "collection_arguments", []const u32) = &.{},
    collection_count: schema.column(Layout, "collection_count", []const u32) = &.{},
    collection_first: schema.column(Layout, "collection_first", []const u32) = &.{},
    collection_kinds: schema.column(Layout, "collection_kinds", []const CollectionKind) = &.{},
    collection_targets: schema.column(Layout, "collection_targets", []const u32) = &.{},
    conditional_conditions: schema.column(Layout, "conditional_conditions", []const u32) = &.{},
    conditional_no: schema.column(Layout, "conditional_no", []const u32) = &.{},
    conditional_yes: schema.column(Layout, "conditional_yes", []const u32) = &.{},
    enumerations: schema.column(Layout, "enumerations", []const u32) = &.{},
    errors: schema.column(Layout, "errors", []const u32) = &.{},
    floats: schema.column(Layout, "floats", []const f64) = &.{},
    index_targets: schema.column(Layout, "index_targets", []const u32) = &.{},
    index_values: schema.column(Layout, "index_values", []const u32) = &.{},
    integers: schema.column(Layout, "integers", []const u64) = &.{},
    iteration_bodies: schema.column(Layout, "iteration_bodies", []const u32) = &.{},
    iteration_condition_parameters: schema.column(Layout, "iteration_condition_parameters", []const u32) = &.{},
    iteration_conditions: schema.column(Layout, "iteration_conditions", []const u32) = &.{},
    iteration_environment_symbols: schema.column(Layout, "iteration_environment_symbols", []const ?u32) = &.{},
    iteration_initials: schema.column(Layout, "iteration_initials", []const u32) = &.{},
    iteration_parameters: schema.column(Layout, "iteration_parameters", []const u32) = &.{},
    iteration_postconditions: schema.column(Layout, "iteration_postconditions", []const bool) = &.{},
    kinds: schema.column(Layout, "kinds", []const ExpressionKind) = &.{},
    lengths: schema.column(Layout, "lengths", []const u32) = &.{},
    match_conditions: schema.column(Layout, "match_conditions", []const u32) = &.{},
    match_count: schema.column(Layout, "match_count", []const u32) = &.{},
    match_fallbacks: schema.column(Layout, "match_fallbacks", []const u32) = &.{},
    match_first: schema.column(Layout, "match_first", []const u32) = &.{},
    match_results: schema.column(Layout, "match_results", []const u32) = &.{},
    match_subjects: schema.column(Layout, "match_subjects", []const ?u32) = &.{},
    negative_integers: schema.column(Layout, "negative_integers", []const u64) = &.{},
    object_count: schema.column(Layout, "object_count", []const u32) = &.{},
    object_evaluation_count: schema.column(Layout, "object_evaluation_count", []const u32) = &.{},
    object_evaluation_first: schema.column(Layout, "object_evaluation_first", []const u32) = &.{},
    object_evaluation_values: schema.column(Layout, "object_evaluation_values", []const u32) = &.{},
    object_field_indices: schema.column(Layout, "object_field_indices", []const u32) = &.{},
    object_field_values: schema.column(Layout, "object_field_values", []const u32) = &.{},
    object_first: schema.column(Layout, "object_first", []const u32) = &.{},
    optional_values: schema.column(Layout, "optional_values", []const u32) = &.{},
    parallel_count: schema.column(Layout, "parallel_count", []const u32) = &.{},
    parallel_fields: schema.column(Layout, "parallel_fields", []const ?u32) = &.{},
    parallel_first: schema.column(Layout, "parallel_first", []const u32) = &.{},
    parallel_tasks: schema.column(Layout, "parallel_tasks", []const u32) = &.{},
    payloads: schema.column(Layout, "payloads", []const u32) = &.{},
    projection_indices: schema.column(Layout, "projection_indices", []const u32) = &.{},
    projection_targets: schema.column(Layout, "projection_targets", []const u32) = &.{},
    references: schema.column(Layout, "references", []const u32) = &.{},
    scope_borrows: schema.column(Layout, "scope_borrows", []const bool) = &.{},
    scope_count: schema.column(Layout, "scope_count", []const u32) = &.{},
    scope_first: schema.column(Layout, "scope_first", []const u32) = &.{},
    scope_results: schema.column(Layout, "scope_results", []const u32) = &.{},
    scope_symbols: schema.column(Layout, "scope_symbols", []const ?u32) = &.{},
    scope_values: schema.column(Layout, "scope_values", []const u32) = &.{},
    sequence_count: schema.column(Layout, "sequence_count", []const u32) = &.{},
    sequence_first: schema.column(Layout, "sequence_first", []const u32) = &.{},
    sequence_items: schema.column(Layout, "sequence_items", []const u32) = &.{},
    some: schema.column(Layout, "some", []const u32) = &.{},
    span_end: schema.column(Layout, "span_end", []const u64) = &.{},
    span_start: schema.column(Layout, "span_start", []const u64) = &.{},
    stores: schema.column(Layout, "stores", []const u32) = &.{},
    strings: schema.column(Layout, "strings", []const []const u8) = &.{},
    task_bodies: schema.column(Layout, "task_bodies", []const u32) = &.{},
    task_capture_count: schema.column(Layout, "task_capture_count", []const u32) = &.{},
    task_capture_first: schema.column(Layout, "task_capture_first", []const u32) = &.{},
    task_captures: schema.column(Layout, "task_captures", []const u32) = &.{},
    transform_bodies: schema.column(Layout, "transform_bodies", []const u32) = &.{},
    transform_count: schema.column(Layout, "transform_count", []const u32) = &.{},
    transform_first: schema.column(Layout, "transform_first", []const u32) = &.{},
    transform_initials: schema.column(Layout, "transform_initials", []const ?u32) = &.{},
    transform_kinds: schema.column(Layout, "transform_kinds", []const TransformKind) = &.{},
    transform_parameters: schema.column(Layout, "transform_parameters", []const u32) = &.{},
    transform_targets: schema.column(Layout, "transform_targets", []const u32) = &.{},
    types: schema.column(Layout, "types", []const u32) = &.{},
    unary_operands: schema.column(Layout, "unary_operands", []const u32) = &.{},
    unary_operators: schema.column(Layout, "unary_operators", []const UnaryOperator) = &.{},
    update_indices: schema.column(Layout, "update_indices", []const u32) = &.{},
    update_targets: schema.column(Layout, "update_targets", []const u32) = &.{},
    update_values: schema.column(Layout, "update_values", []const u32) = &.{},
};

comptime {
    schema.checkTable(Layout, Table);
}

pub fn convertEnum(comptime Target: type, source: anytype) Target {
    inline for (@typeInfo(@TypeOf(source)).@"enum".field_names) |name| {
        if (source == @field(@TypeOf(source), name)) return @field(Target, pascal(name));
    }

    unreachable;
}

fn pascal(comptime name: []const u8) []const u8 {
    comptime var result: []const u8 = "";
    comptime var uppercase = true;

    inline for (name) |character| {
        if (character == '_') {
            uppercase = true;
        } else {
            result = result ++ .{if (uppercase) std.ascii.toUpper(character) else character};
            uppercase = false;
        }
    }

    return result;
}

pub const Validation = struct {
    pub fn structure(table: Table) bool {
        @setEvalBranchQuota(100_000);

        inline for (@typeInfo(Table).@"struct".field_names) |name| {
            if (@field(table, name).len > std.math.maxInt(u32)) return false;
        }

        if (table.kinds.len != table.types.len or table.kinds.len != table.span_start.len or table.kinds.len != table.span_end.len or table.kinds.len != table.payloads.len) return false;
        if (table.sequence_first.len != table.sequence_count.len) return false;
        if (table.projection_targets.len != table.projection_indices.len) return false;
        if (table.index_targets.len != table.index_values.len) return false;
        if (table.task_bodies.len != table.task_capture_first.len or table.task_bodies.len != table.task_capture_count.len) return false;
        if (table.parallel_first.len != table.parallel_count.len) return false;
        if (table.parallel_tasks.len != table.parallel_fields.len) return false;
        if (table.collection_kinds.len != table.collection_targets.len or table.collection_kinds.len != table.collection_first.len or table.collection_kinds.len != table.collection_count.len) return false;
        if (table.transform_kinds.len != table.transform_targets.len or table.transform_kinds.len != table.transform_bodies.len or table.transform_kinds.len != table.transform_initials.len or table.transform_kinds.len != table.transform_first.len or table.transform_kinds.len != table.transform_count.len) return false;
        if (table.scope_results.len != table.scope_first.len or table.scope_results.len != table.scope_count.len) return false;
        if (table.scope_symbols.len != table.scope_values.len or table.scope_symbols.len != table.scope_borrows.len) return false;
        if (table.iteration_initials.len != table.iteration_condition_parameters.len or table.iteration_initials.len != table.iteration_parameters.len or table.iteration_initials.len != table.iteration_environment_symbols.len or table.iteration_initials.len != table.iteration_conditions.len or table.iteration_initials.len != table.iteration_bodies.len or table.iteration_initials.len != table.iteration_postconditions.len) return false;
        if (table.update_targets.len != table.update_indices.len or table.update_targets.len != table.update_values.len) return false;
        if (table.call_functions.len != table.call_arguments.len or table.call_functions.len != table.call_store_first.len or table.call_functions.len != table.call_store_count.len) return false;
        if (table.unary_operators.len != table.unary_operands.len) return false;
        if (table.binary_operators.len != table.binary_left.len or table.binary_operators.len != table.binary_right.len) return false;
        if (table.conditional_conditions.len != table.conditional_yes.len or table.conditional_conditions.len != table.conditional_no.len) return false;
        if (table.match_subjects.len != table.match_fallbacks.len or table.match_subjects.len != table.match_first.len or table.match_subjects.len != table.match_count.len) return false;
        if (table.match_conditions.len != table.match_results.len) return false;
        if (table.object_first.len != table.object_count.len or table.object_first.len != table.object_evaluation_first.len or table.object_first.len != table.object_evaluation_count.len) return false;
        if (table.object_field_indices.len != table.object_field_values.len) return false;

        for (table.span_start, table.span_end) |start, end| {
            if (start > std.math.maxInt(usize) or end > std.math.maxInt(usize)) return false;
        }

        if (!segments(table.sequence_first, table.sequence_count, table.sequence_items.len)) return false;
        if (!segments(table.task_capture_first, table.task_capture_count, table.task_captures.len)) return false;
        if (!segments(table.parallel_first, table.parallel_count, table.parallel_tasks.len)) return false;
        if (!segments(table.collection_first, table.collection_count, table.collection_arguments.len)) return false;
        if (!segments(table.transform_first, table.transform_count, table.transform_parameters.len)) return false;
        if (!segments(table.scope_first, table.scope_count, table.scope_values.len)) return false;
        if (!segments(table.call_store_first, table.call_store_count, table.call_stores.len)) return false;
        if (!segments(table.match_first, table.match_count, table.match_conditions.len)) return false;
        if (!segments(table.object_first, table.object_count, table.object_field_values.len)) return false;
        if (!segments(table.object_evaluation_first, table.object_evaluation_count, table.object_evaluation_values.len)) return false;

        var counts: [31]usize = @splat(0);
        const lengths = [_]usize{ table.integers.len, table.negative_integers.len, table.floats.len, table.strings.len, table.booleans.len, table.some.len, table.captures.len, table.task_bodies.len, table.awaits.len, table.cancellations.len, table.parallel_first.len, table.optional_values.len, table.enumerations.len, table.errors.len, table.references.len, table.stores.len, table.projection_targets.len, table.index_targets.len, table.lengths.len, table.sequence_first.len, table.collection_kinds.len, table.transform_kinds.len, table.scope_results.len, table.iteration_initials.len, table.update_targets.len, table.call_functions.len, table.unary_operands.len, table.binary_left.len, table.conditional_conditions.len, table.match_subjects.len, table.object_first.len };

        for (table.kinds, table.payloads) |kind, payload| {
            const family: usize = switch (kind) {
                .None, .Unit => {
                    if (payload != 0) return false;

                    continue;
                },
                .Integer => 0,
                .NegativeInteger => 1,
                .Float => 2,
                .String => 3,
                .Boolean => 4,
                .Some => 5,
                .Capture => 6,
                .Task => 7,
                .AwaitTask => 8,
                .CancelTask => 9,
                .Parallel => 10,
                .OptionalValue => 11,
                .EnumValue => 12,
                .ErrorValue => 13,
                .Reference => 14,
                .StoreGet => 15,
                .Field, .TupleField => 16,
                .Index => 17,
                .Length => 18,
                .List, .Tuple, .Template => 19,
                .ListOperation => 20,
                .Transform => 21,
                .Scope => 22,
                .Iteration => 23,
                .ListUpdate => 24,
                .Call => 25,
                .Unary => 26,
                .Binary => 27,
                .Conditional => 28,
                .Match => 29,
                .Object => 30,
            };

            if (payload != counts[family] or payload >= lengths[family]) return false;

            counts[family] += 1;
        }

        return std.mem.eql(usize, &counts, &lengths);
    }
    fn segments(first: []const u32, count: []const u32, length: usize) bool {
        var next: usize = 0;

        for (first, count) |start, size| {
            if (start != next or size > length - next) return false;

            next += size;
        }

        return next == length;
    }
};
