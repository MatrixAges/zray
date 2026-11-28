const ir = @import("../ir.zig");
const Original = @FieldType(ir.Expression, "value");

pub const Expression = struct {
    type_id: ir.TypeId,
    span: @import("../source.zig").Span,
    value: union(enum) {
        integer: @FieldType(Original, "integer"),
        negative_integer: @FieldType(Original, "negative_integer"),
        float: @FieldType(Original, "float"),
        string: @FieldType(Original, "string"),
        boolean: @FieldType(Original, "boolean"),
        none,
        unit,
        some: @FieldType(Original, "some"),
        capture: @FieldType(Original, "capture"),
        task: @FieldType(Original, "task"),
        await_task: @FieldType(Original, "await_task"),
        cancel_task: @FieldType(Original, "cancel_task"),
        parallel: ParallelBranches,
        optional_value: @FieldType(Original, "optional_value"),
        enum_value: @FieldType(Original, "enum_value"),
        error_value: @FieldType(Original, "error_value"),
        reference: @FieldType(Original, "reference"),
        store_get: @FieldType(Original, "store_get"),
        field: @FieldType(Original, "field"),
        index: @FieldType(Original, "index"),
        length: @FieldType(Original, "length"),
        list: @FieldType(Original, "list"),
        tuple: @FieldType(Original, "tuple"),
        tuple_field: @FieldType(Original, "tuple_field"),
        template: @FieldType(Original, "template"),
        list_operation: @FieldType(Original, "list_operation"),
        transform: @FieldType(Original, "transform"),
        scope: struct { bindings: Bindings, result: ir.ExprId },
        iteration: @FieldType(Original, "iteration"),
        list_update: @FieldType(Original, "list_update"),
        call: @FieldType(Original, "call"),
        unary: @FieldType(Original, "unary"),
        binary: @FieldType(Original, "binary"),
        conditional: @FieldType(Original, "conditional"),
        match_expr: struct { subject: ?ir.ExprId, arms: MatchArms, fallback: ir.ExprId },
        object: struct { fields: ObjectFields, evaluation: []const ir.ExprId },
    },
};

pub const ParallelBranches = struct {
    tasks: []const u32,
    fields: []const ?u32,
    len: usize,
    pub fn at(self: ParallelBranches, index: usize) ir.ParallelBranch {
        return .{ .task = @fromBackingInt(self.tasks[index]), .field = self.fields[index] };
    }
};

pub const Bindings = struct {
    symbols: []const ?u32,
    values: []const u32,
    borrows: []const bool,
    len: usize,
    pub fn at(self: Bindings, index: usize) ir.ScopeBinding {
        return .{ .symbol = if (self.symbols[index]) |id| @fromBackingInt(id) else null, .value = @fromBackingInt(self.values[index]), .borrow = self.borrows[index] };
    }
};

pub const MatchArms = struct {
    conditions: []const u32,
    results: []const u32,
    len: usize,
    pub fn at(self: MatchArms, index: usize) ir.MatchArm {
        return .{ .condition = @fromBackingInt(self.conditions[index]), .result = @fromBackingInt(self.results[index]) };
    }
};

pub const ObjectFields = struct {
    indices: []const u32,
    values: []const u32,
    len: usize,
    pub fn at(self: ObjectFields, index: usize) ir.ObjectField {
        return .{ .index = self.indices[index], .value = @fromBackingInt(self.values[index]) };
    }
};
