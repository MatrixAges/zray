const std = @import("std");
const column_storage = @import("../columns.zig").storage;
const model = @import("model.zig");
const Self = @This();

kinds: column_storage.List(model.Table, "kinds") = .empty,
types: column_storage.List(model.Table, "types") = .empty,
span_start: column_storage.List(model.Table, "span_start") = .empty,
span_end: column_storage.List(model.Table, "span_end") = .empty,
payloads: column_storage.List(model.Table, "payloads") = .empty,
integers: column_storage.List(model.Table, "integers") = .empty,
negative_integers: column_storage.List(model.Table, "negative_integers") = .empty,
floats: column_storage.List(model.Table, "floats") = .empty,
strings: column_storage.List(model.Table, "strings") = .empty,
booleans: column_storage.List(model.Table, "booleans") = .empty,
some: column_storage.List(model.Table, "some") = .empty,
captures: column_storage.List(model.Table, "captures") = .empty,
awaits: column_storage.List(model.Table, "awaits") = .empty,
cancellations: column_storage.List(model.Table, "cancellations") = .empty,
optional_values: column_storage.List(model.Table, "optional_values") = .empty,
enumerations: column_storage.List(model.Table, "enumerations") = .empty,
errors: column_storage.List(model.Table, "errors") = .empty,
references: column_storage.List(model.Table, "references") = .empty,
stores: column_storage.List(model.Table, "stores") = .empty,
lengths: column_storage.List(model.Table, "lengths") = .empty,
sequence_first: column_storage.List(model.Table, "sequence_first") = .empty,
sequence_count: column_storage.List(model.Table, "sequence_count") = .empty,
sequence_items: column_storage.List(model.Table, "sequence_items") = .empty,
projection_targets: column_storage.List(model.Table, "projection_targets") = .empty,
projection_indices: column_storage.List(model.Table, "projection_indices") = .empty,
index_targets: column_storage.List(model.Table, "index_targets") = .empty,
index_values: column_storage.List(model.Table, "index_values") = .empty,
task_bodies: column_storage.List(model.Table, "task_bodies") = .empty,
task_capture_first: column_storage.List(model.Table, "task_capture_first") = .empty,
task_capture_count: column_storage.List(model.Table, "task_capture_count") = .empty,
task_captures: column_storage.List(model.Table, "task_captures") = .empty,
parallel_first: column_storage.List(model.Table, "parallel_first") = .empty,
parallel_count: column_storage.List(model.Table, "parallel_count") = .empty,
parallel_tasks: column_storage.List(model.Table, "parallel_tasks") = .empty,
parallel_fields: column_storage.List(model.Table, "parallel_fields") = .empty,
collection_kinds: column_storage.List(model.Table, "collection_kinds") = .empty,
collection_targets: column_storage.List(model.Table, "collection_targets") = .empty,
collection_first: column_storage.List(model.Table, "collection_first") = .empty,
collection_count: column_storage.List(model.Table, "collection_count") = .empty,
collection_arguments: column_storage.List(model.Table, "collection_arguments") = .empty,
transform_kinds: column_storage.List(model.Table, "transform_kinds") = .empty,
transform_targets: column_storage.List(model.Table, "transform_targets") = .empty,
transform_bodies: column_storage.List(model.Table, "transform_bodies") = .empty,
transform_initials: column_storage.List(model.Table, "transform_initials") = .empty,
transform_first: column_storage.List(model.Table, "transform_first") = .empty,
transform_count: column_storage.List(model.Table, "transform_count") = .empty,
transform_parameters: column_storage.List(model.Table, "transform_parameters") = .empty,
scope_results: column_storage.List(model.Table, "scope_results") = .empty,
scope_first: column_storage.List(model.Table, "scope_first") = .empty,
scope_count: column_storage.List(model.Table, "scope_count") = .empty,
scope_symbols: column_storage.List(model.Table, "scope_symbols") = .empty,
scope_values: column_storage.List(model.Table, "scope_values") = .empty,
scope_borrows: column_storage.List(model.Table, "scope_borrows") = .empty,
iteration_initials: column_storage.List(model.Table, "iteration_initials") = .empty,
iteration_condition_parameters: column_storage.List(model.Table, "iteration_condition_parameters") = .empty,
iteration_parameters: column_storage.List(model.Table, "iteration_parameters") = .empty,
iteration_environment_symbols: column_storage.List(model.Table, "iteration_environment_symbols") = .empty,
iteration_conditions: column_storage.List(model.Table, "iteration_conditions") = .empty,
iteration_bodies: column_storage.List(model.Table, "iteration_bodies") = .empty,
iteration_postconditions: column_storage.List(model.Table, "iteration_postconditions") = .empty,
update_targets: column_storage.List(model.Table, "update_targets") = .empty,
update_indices: column_storage.List(model.Table, "update_indices") = .empty,
update_values: column_storage.List(model.Table, "update_values") = .empty,
call_functions: column_storage.List(model.Table, "call_functions") = .empty,
call_arguments: column_storage.List(model.Table, "call_arguments") = .empty,
call_store_first: column_storage.List(model.Table, "call_store_first") = .empty,
call_store_count: column_storage.List(model.Table, "call_store_count") = .empty,
call_stores: column_storage.List(model.Table, "call_stores") = .empty,
unary_operators: column_storage.List(model.Table, "unary_operators") = .empty,
unary_operands: column_storage.List(model.Table, "unary_operands") = .empty,
binary_operators: column_storage.List(model.Table, "binary_operators") = .empty,
binary_left: column_storage.List(model.Table, "binary_left") = .empty,
binary_right: column_storage.List(model.Table, "binary_right") = .empty,
conditional_conditions: column_storage.List(model.Table, "conditional_conditions") = .empty,
conditional_yes: column_storage.List(model.Table, "conditional_yes") = .empty,
conditional_no: column_storage.List(model.Table, "conditional_no") = .empty,
match_subjects: column_storage.List(model.Table, "match_subjects") = .empty,
match_fallbacks: column_storage.List(model.Table, "match_fallbacks") = .empty,
match_first: column_storage.List(model.Table, "match_first") = .empty,
match_count: column_storage.List(model.Table, "match_count") = .empty,
match_conditions: column_storage.List(model.Table, "match_conditions") = .empty,
match_results: column_storage.List(model.Table, "match_results") = .empty,
object_first: column_storage.List(model.Table, "object_first") = .empty,
object_count: column_storage.List(model.Table, "object_count") = .empty,
object_field_indices: column_storage.List(model.Table, "object_field_indices") = .empty,
object_field_values: column_storage.List(model.Table, "object_field_values") = .empty,
object_evaluation_first: column_storage.List(model.Table, "object_evaluation_first") = .empty,
object_evaluation_count: column_storage.List(model.Table, "object_evaluation_count") = .empty,
object_evaluation_values: column_storage.List(model.Table, "object_evaluation_values") = .empty,
union_variants: column_storage.List(model.Table, "union_variants") = .empty,
union_payloads: column_storage.List(model.Table, "union_payloads") = .empty,
union_match_subjects: column_storage.List(model.Table, "union_match_subjects") = .empty,
union_match_fallbacks: column_storage.List(model.Table, "union_match_fallbacks") = .empty,
union_match_first: column_storage.List(model.Table, "union_match_first") = .empty,
union_match_count: column_storage.List(model.Table, "union_match_count") = .empty,
union_match_variants: column_storage.List(model.Table, "union_match_variants") = .empty,
union_match_symbols: column_storage.List(model.Table, "union_match_symbols") = .empty,
union_match_results: column_storage.List(model.Table, "union_match_results") = .empty,
pub fn count(self: *const Self) usize {
    return self.kinds.items.len;
}

pub fn at(self: *const Self, index: usize) @import("row.zig").Expression {
    return self.view().at(index);
}

pub const append = @import("append.zig").expression;
pub const appendHeader = @import("append.zig").header;
pub const reserveHeaders = @import("storage.zig").Capacity.headers;
pub const reservePayload = @import("storage.zig").Capacity.payload;
pub const reserveColumns = @import("storage.zig").Capacity.prepare;
pub const reserveObject = @import("storage.zig").Capacity.object;
pub const aggregate_payload = @import("append.zig").Aggregates;
pub const collection_payload = @import("append.zig").Collections;

pub fn view(self: *const Self) model.Table {
    @setEvalBranchQuota(100_000);

    var result: model.Table = .{};

    inline for (@typeInfo(model.Table).@"struct".field_names) |name| @field(result, name) = @field(self, name).items;

    return result;
}

pub fn finish(self: *Self, allocator: std.mem.Allocator) std.mem.Allocator.Error!model.Table {
    @setEvalBranchQuota(100_000);

    var result: model.Table = .{};

    const complete = collect: {
        inline for (@typeInfo(model.Table).@"struct".field_names) |name| {
            @field(result, name) = @field(self, name).toOwnedSlice(allocator) catch break :collect false;
        }

        break :collect true;
    };

    if (!complete) {
        inline for (@typeInfo(model.Table).@"struct".field_names) |name| allocator.free(@field(result, name));
        self.deinit(allocator);

        return error.OutOfMemory;
    }

    return result;
}

pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
    @setEvalBranchQuota(100_000);
    inline for (@typeInfo(model.Table).@"struct".field_names) |name| @field(self, name).deinit(allocator);

    self.* = .{};
}

pub const Capacity = struct {
    const Storage = @import("storage.zig");

    pub fn expression(self: *Storage, allocator: std.mem.Allocator, source: anytype) std.mem.Allocator.Error!void {
        try headers(self, allocator, 1);
        try payload(self, allocator, source);
    }
    pub fn payload(self: *Storage, allocator: std.mem.Allocator, source: anytype) std.mem.Allocator.Error!void {
        @setEvalBranchQuota(100_000);

        switch (source.value) {
            .none, .unit => {},
            .integer => try prepare(self, allocator, &.{"integers"}, 1),
            .negative_integer => try prepare(self, allocator, &.{"negative_integers"}, 1),
            .float => try prepare(self, allocator, &.{"floats"}, 1),
            .string => try prepare(self, allocator, &.{"strings"}, 1),
            .boolean => try prepare(self, allocator, &.{"booleans"}, 1),
            .some => try prepare(self, allocator, &.{"some"}, 1),
            .capture => try prepare(self, allocator, &.{"captures"}, 1),
            .await_task => try prepare(self, allocator, &.{"awaits"}, 1),
            .cancel_task => try prepare(self, allocator, &.{"cancellations"}, 1),
            .optional_value => try prepare(self, allocator, &.{"optional_values"}, 1),
            .enum_value => try prepare(self, allocator, &.{"enumerations"}, 1),
            .error_value => try prepare(self, allocator, &.{"errors"}, 1),
            .reference => try prepare(self, allocator, &.{"references"}, 1),
            .store_get => try prepare(self, allocator, &.{"stores"}, 1),
            .length => try prepare(self, allocator, &.{"lengths"}, 1),
            .field, .tuple_field => try prepare(self, allocator, &.{ "projection_targets", "projection_indices" }, 1),
            .index => try prepare(self, allocator, &.{ "index_targets", "index_values" }, 1),
            .unary => try prepare(self, allocator, &.{ "unary_operators", "unary_operands" }, 1),
            .binary => try prepare(self, allocator, &.{ "binary_operators", "binary_left", "binary_right" }, 1),
            .conditional => try prepare(self, allocator, &.{ "conditional_conditions", "conditional_yes", "conditional_no" }, 1),
            .iteration => try prepare(self, allocator, &.{ "iteration_initials", "iteration_condition_parameters", "iteration_parameters", "iteration_environment_symbols", "iteration_conditions", "iteration_bodies", "iteration_postconditions" }, 1),
            .list_update => try prepare(self, allocator, &.{ "update_targets", "update_indices", "update_values" }, 1),
            .list, .tuple, .template => |value| {
                try prepare(self, allocator, &.{ "sequence_first", "sequence_count" }, 1);
                try prepare(self, allocator, &.{"sequence_items"}, value.len);
            },
            .task => |value| {
                try prepare(self, allocator, &.{ "task_bodies", "task_capture_first", "task_capture_count" }, 1);
                try prepare(self, allocator, &.{"task_captures"}, value.captures.len);
            },
            .parallel => |value| {
                try prepare(self, allocator, &.{ "parallel_first", "parallel_count" }, 1);
                try prepare(self, allocator, &.{ "parallel_tasks", "parallel_fields" }, value.len);
            },
            .list_operation => |value| {
                try prepare(self, allocator, &.{ "collection_kinds", "collection_targets", "collection_first", "collection_count" }, 1);
                try prepare(self, allocator, &.{"collection_arguments"}, value.arguments.len);
            },
            .transform => |value| {
                try prepare(self, allocator, &.{ "transform_kinds", "transform_targets", "transform_bodies", "transform_initials", "transform_first", "transform_count" }, 1);
                try prepare(self, allocator, &.{"transform_parameters"}, value.parameters.len);
            },
            .scope => |value| {
                try prepare(self, allocator, &.{ "scope_results", "scope_first", "scope_count" }, 1);
                try prepare(self, allocator, &.{ "scope_symbols", "scope_values", "scope_borrows" }, value.bindings.len);
            },
            .call => |value| {
                try prepare(self, allocator, &.{ "call_functions", "call_arguments", "call_store_first", "call_store_count" }, 1);
                try prepare(self, allocator, &.{"call_stores"}, value.stores.len);
            },
            .match_expr => |value| {
                try prepare(self, allocator, &.{ "match_subjects", "match_fallbacks", "match_first", "match_count" }, 1);
                try prepare(self, allocator, &.{ "match_conditions", "match_results" }, value.arms.len);
            },
            .object => |value| try objectPayload(self, allocator, value.fields.len, value.evaluation.len),
            .union_value => try prepare(self, allocator, &.{ "union_variants", "union_payloads" }, 1),
            .union_match => |value| {
                try prepare(self, allocator, &.{ "union_match_subjects", "union_match_fallbacks", "union_match_first", "union_match_count" }, 1);
                try prepare(self, allocator, &.{ "union_match_variants", "union_match_symbols", "union_match_results" }, value.arms.len);
            },
        }
    }
    pub fn object(self: *Storage, allocator: std.mem.Allocator, fields: usize, evaluation: usize) std.mem.Allocator.Error!void {
        try headers(self, allocator, 1);
        try objectPayload(self, allocator, fields, evaluation);
    }
    pub fn headers(self: *Storage, allocator: std.mem.Allocator, additional: usize) std.mem.Allocator.Error!void {
        return prepare(self, allocator, &.{ "kinds", "types", "span_start", "span_end", "payloads" }, additional);
    }
    fn objectPayload(self: *Storage, allocator: std.mem.Allocator, fields: usize, evaluation: usize) std.mem.Allocator.Error!void {
        try prepare(self, allocator, &.{ "object_first", "object_count", "object_evaluation_first", "object_evaluation_count" }, 1);
        try prepare(self, allocator, &.{ "object_field_indices", "object_field_values" }, fields);
        try prepare(self, allocator, &.{"object_evaluation_values"}, evaluation);
    }
    pub fn prepare(self: *Storage, allocator: std.mem.Allocator, comptime names: []const []const u8, additional: usize) std.mem.Allocator.Error!void {
        inline for (names) |name| {
            const length = @field(self, name).items.len;

            if (length > std.math.maxInt(u32) or additional > std.math.maxInt(u32) - length) return error.OutOfMemory;
        }

        inline for (names) |name| try @field(self, name).ensureUnusedCapacity(allocator, additional);
    }
};
