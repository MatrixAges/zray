const Layouts = @import("../ir.zig").Layouts;
const std = @import("std");

pub const ExpressionKind = if (Layouts != void) Layouts.ExpressionKind else enum {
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
    UnionValue,
    UnionMatch,
};

pub const CollectionKind = if (Layouts != void) Layouts.CollectionKind else enum {
    Push,
    Pop,
    Sort,
    Reverse,
    Splice,
    Concat,
    Slice,
};

pub const TransformKind = if (Layouts != void) Layouts.TransformKind else enum {
    Map,
    Filter,
    Reduce,
    Every,
    Some,
    Sort,
};

pub const UnaryOperator = if (Layouts != void) Layouts.UnaryOperator else enum {
    Negate,
    Not,
};

pub const BinaryOperator = if (Layouts != void) Layouts.BinaryOperator else enum {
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

    awaits: []const u32 = &.{},
    binary_left: []const u32 = &.{},
    binary_operators: []const BinaryOperator = &.{},
    binary_right: []const u32 = &.{},
    booleans: []const bool = &.{},
    call_arguments: []const u32 = &.{},
    call_functions: []const u32 = &.{},
    call_store_count: []const u32 = &.{},
    call_store_first: []const u32 = &.{},
    call_stores: []const u32 = &.{},
    cancellations: []const u32 = &.{},
    captures: []const u32 = &.{},
    collection_arguments: []const u32 = &.{},
    collection_count: []const u32 = &.{},
    collection_first: []const u32 = &.{},
    collection_kinds: []const CollectionKind = &.{},
    collection_targets: []const u32 = &.{},
    conditional_conditions: []const u32 = &.{},
    conditional_no: []const u32 = &.{},
    conditional_yes: []const u32 = &.{},
    enumerations: []const u32 = &.{},
    errors: []const u32 = &.{},
    floats: []const f64 = &.{},
    index_targets: []const u32 = &.{},
    index_values: []const u32 = &.{},
    integers: []const u64 = &.{},
    iteration_bodies: []const u32 = &.{},
    iteration_condition_parameters: []const u32 = &.{},
    iteration_conditions: []const u32 = &.{},
    iteration_environment_symbols: []const ?u32 = &.{},
    iteration_initials: []const u32 = &.{},
    iteration_parameters: []const u32 = &.{},
    iteration_postconditions: []const bool = &.{},
    kinds: []const ExpressionKind = &.{},
    lengths: []const u32 = &.{},
    match_conditions: []const u32 = &.{},
    match_count: []const u32 = &.{},
    match_fallbacks: []const u32 = &.{},
    match_first: []const u32 = &.{},
    match_results: []const u32 = &.{},
    match_subjects: []const ?u32 = &.{},
    negative_integers: []const u64 = &.{},
    object_count: []const u32 = &.{},
    object_evaluation_count: []const u32 = &.{},
    object_evaluation_first: []const u32 = &.{},
    object_evaluation_values: []const u32 = &.{},
    object_field_indices: []const u32 = &.{},
    object_field_values: []const u32 = &.{},
    object_first: []const u32 = &.{},
    optional_values: []const u32 = &.{},
    parallel_count: []const u32 = &.{},
    parallel_fields: []const ?u32 = &.{},
    parallel_first: []const u32 = &.{},
    parallel_tasks: []const u32 = &.{},
    payloads: []const u32 = &.{},
    projection_indices: []const u32 = &.{},
    projection_targets: []const u32 = &.{},
    references: []const u32 = &.{},
    scope_borrows: []const bool = &.{},
    scope_count: []const u32 = &.{},
    scope_first: []const u32 = &.{},
    scope_results: []const u32 = &.{},
    scope_symbols: []const ?u32 = &.{},
    scope_values: []const u32 = &.{},
    sequence_count: []const u32 = &.{},
    sequence_first: []const u32 = &.{},
    sequence_items: []const u32 = &.{},
    some: []const u32 = &.{},
    span_end: []const u64 = &.{},
    span_start: []const u64 = &.{},
    stores: []const u32 = &.{},
    strings: []const []const u8 = &.{},
    task_bodies: []const u32 = &.{},
    task_capture_count: []const u32 = &.{},
    task_capture_first: []const u32 = &.{},
    task_captures: []const u32 = &.{},
    transform_bodies: []const u32 = &.{},
    transform_count: []const u32 = &.{},
    transform_first: []const u32 = &.{},
    transform_initials: []const ?u32 = &.{},
    transform_kinds: []const TransformKind = &.{},
    transform_parameters: []const u32 = &.{},
    transform_targets: []const u32 = &.{},
    types: []const u32 = &.{},
    unary_operands: []const u32 = &.{},
    unary_operators: []const UnaryOperator = &.{},
    union_match_count: []const u32 = &.{},
    union_match_fallbacks: []const ?u32 = &.{},
    union_match_first: []const u32 = &.{},
    union_match_results: []const u32 = &.{},
    union_match_subjects: []const u32 = &.{},
    union_match_symbols: []const ?u32 = &.{},
    union_match_variants: []const u32 = &.{},
    union_payloads: []const ?u32 = &.{},
    union_variants: []const u32 = &.{},
    update_indices: []const u32 = &.{},
    update_targets: []const u32 = &.{},
    update_values: []const u32 = &.{},
};

comptime {
    if (Layouts != void) @import("../columns.zig").checkLayout(Layouts.Expressions, Table, true);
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
        if (table.union_variants.len != table.union_payloads.len) return false;
        if (table.union_match_subjects.len != table.union_match_fallbacks.len or table.union_match_subjects.len != table.union_match_first.len or table.union_match_subjects.len != table.union_match_count.len) return false;
        if (table.union_match_variants.len != table.union_match_symbols.len or table.union_match_variants.len != table.union_match_results.len) return false;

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
        if (!segments(table.union_match_first, table.union_match_count, table.union_match_results.len)) return false;

        var counts: [33]usize = @splat(0);
        const lengths = [_]usize{ table.integers.len, table.negative_integers.len, table.floats.len, table.strings.len, table.booleans.len, table.some.len, table.captures.len, table.task_bodies.len, table.awaits.len, table.cancellations.len, table.parallel_first.len, table.optional_values.len, table.enumerations.len, table.errors.len, table.references.len, table.stores.len, table.projection_targets.len, table.index_targets.len, table.lengths.len, table.sequence_first.len, table.collection_kinds.len, table.transform_kinds.len, table.scope_results.len, table.iteration_initials.len, table.update_targets.len, table.call_functions.len, table.unary_operands.len, table.binary_left.len, table.conditional_conditions.len, table.match_subjects.len, table.object_first.len, table.union_variants.len, table.union_match_subjects.len };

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
                .UnionValue => 31,
                .UnionMatch => 32,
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
