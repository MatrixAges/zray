const ir = @import("../ir.zig");
const model = @import("model.zig");
const Original = @FieldType(ir.Expression, "value");

comptime {
    @setEvalBranchQuota(100_000);

    const Unary = @FieldType(@FieldType(Original, "unary"), "operator");

    for (.{
        .{ ir.ListOperation, model.CollectionKind },
        .{ ir.SystemOpKind, model.SystemOpKind },
        .{ ir.Operator, model.BinaryOperator },
        .{ Unary, model.UnaryOperator },
    }) |pair| {
        const Source, const Target = pair;
        const names = @typeInfo(Source).@"enum".field_names;

        if (names.len != @typeInfo(Target).@"enum".field_names.len)
            @compileError("Variant count mismatch between " ++ @typeName(Source) ++ " and " ++ @typeName(Target));

        for (names) |name| {
            const value = @field(Source, name);

            if (Reader.reverse(Source, model.convertEnum(Target, value)) != value)
                @compileError("Enum conversion failed for " ++ @typeName(Source) ++ "." ++ name);
        }
    }
}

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
        map: MapEntries,
        list_operation: @FieldType(Original, "list_operation"),
        system_op: @FieldType(Original, "system_op"),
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
        union_value: @FieldType(Original, "union_value"),
        union_match: struct { subject: ir.ExprId, arms: UnionMatchArms, fallback: ?ir.ExprId },
        mut_ref: @FieldType(Original, "mut_ref"),
        mut_project: @FieldType(Original, "mut_project"),
        mut_write: @FieldType(Original, "mut_write"),
    },
};

pub const ParallelBranches = struct {
    tasks: []const u32,
    fields: []const u32,
    len: usize,
    pub fn at(self: ParallelBranches, index: usize) ir.ParallelBranch {
        return .{ .task = @fromBackingInt(self.tasks[index]), .field = if (self.fields[index] == model.none_id) null else self.fields[index] };
    }
};

pub const Bindings = struct {
    symbols: []const u32,
    values: []const u32,
    borrows: []const u32,
    len: usize,
    pub fn at(self: Bindings, index: usize) ir.ScopeBinding {
        return .{ .symbol = optionalId(ir.SymbolId, self.symbols[index]), .value = @fromBackingInt(self.values[index]), .borrow = self.borrows[index] != 0 };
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

pub const MapEntries = struct {
    words: []const u32,
    len: usize,
    pub fn at(self: MapEntries, index: usize) ir.MapEntry {
        return .{ .key = @fromBackingInt(self.words[index * 2]), .value = @fromBackingInt(self.words[index * 2 + 1]) };
    }
};

pub const UnionMatchArms = struct {
    variants: []const u32,
    symbols: []const u32,
    results: []const u32,
    len: usize,
    pub fn at(self: UnionMatchArms, index: usize) ir.UnionMatchArm {
        return .{
            .variant = self.variants[index],
            .symbol = optionalId(ir.SymbolId, self.symbols[index]),
            .result = @fromBackingInt(self.results[index]),
        };
    }
};

fn optionalId(comptime Id: type, value: u32) ?Id {
    return if (value == model.none_id) null else @as(Id, @fromBackingInt(value));
}

pub const Reader = struct {
    pub fn expression(table: *const model.Table, index: usize) Expression {
        const lhs = table.lhs[index];
        const rhs = table.rhs[index];
        const first: usize = lhs;
        const count: usize = rhs;
        const extra = table.extra;

        const value: @FieldType(Expression, "value") = switch (table.kinds[index]) {
            .None => .none,
            .Unit => .unit,
            .Integer => .{ .integer = word(lhs, rhs) },
            .NegativeInteger => .{ .negative_integer = word(lhs, rhs) },
            .Float => .{ .float = @bitCast(word(lhs, rhs)) },
            .String => .{ .string = table.strings[lhs] },
            .Boolean => .{ .boolean = lhs != 0 },
            .Some => .{ .some = @fromBackingInt(lhs) },
            .Capture => .{ .capture = @fromBackingInt(lhs) },
            .AwaitTask => .{ .await_task = @fromBackingInt(lhs) },
            .CancelTask => .{ .cancel_task = @fromBackingInt(lhs) },
            .OptionalValue => .{ .optional_value = @fromBackingInt(lhs) },
            .EnumValue => .{ .enum_value = lhs },
            .ErrorValue => .{ .error_value = lhs },
            .Reference => .{ .reference = @fromBackingInt(lhs) },
            .StoreGet => .{ .store_get = lhs },
            .Length => .{ .length = @fromBackingInt(lhs) },
            .List => .{ .list = ids(ir.ExprId, extra[first..][0..count]) },
            .Tuple => .{ .tuple = ids(ir.ExprId, extra[first..][0..count]) },
            .Template => .{ .template = ids(ir.ExprId, extra[first..][0..count]) },
            .Map => .{ .map = .{ .words = extra[first..][0 .. 2 * count], .len = count } },
            .Field => .{ .field = .{ .target = @fromBackingInt(lhs), .index = rhs } },
            .TupleField => .{ .tuple_field = .{ .target = @fromBackingInt(lhs), .index = rhs } },
            .Index => .{ .index = .{ .target = @fromBackingInt(lhs), .index = @fromBackingInt(rhs) } },
            .Unary => .{ .unary = .{
                .operator = reverse(@FieldType(@FieldType(Original, "unary"), "operator"), @as(model.UnaryOperator, @fromBackingInt(@intCast(rhs)))),
                .operand = @fromBackingInt(lhs),
            } },
            .UnionValue => .{ .union_value = .{ .variant = lhs, .payload = optionalId(ir.ExprId, rhs) } },
            .Binary => .{ .binary = .{
                .operator = reverse(ir.Operator, @as(model.BinaryOperator, @fromBackingInt(@intCast(rhs)))),
                .left = @fromBackingInt(extra[first]),
                .right = @fromBackingInt(extra[first + 1]),
            } },
            .Conditional => .{ .conditional = .{
                .condition = @fromBackingInt(rhs),
                .yes = @fromBackingInt(extra[first]),
                .no = @fromBackingInt(extra[first + 1]),
            } },
            .ListUpdate => .{ .list_update = .{
                .target = @fromBackingInt(rhs),
                .index = @fromBackingInt(extra[first]),
                .value = @fromBackingInt(extra[first + 1]),
            } },
            .Task => .{ .task = .{
                .body = @fromBackingInt(extra[first]),
                .captures = ids(ir.SymbolId, extra[first + 1 ..][0..count]),
            } },
            .Parallel => .{ .parallel = .{
                .tasks = extra[first..][0..count],
                .fields = extra[first + count ..][0..count],
                .len = count,
            } },
            .ListOperation => .{ .list_operation = .{
                .kind = reverse(ir.ListOperation, @as(model.CollectionKind, @fromBackingInt(@intCast(extra[first])))),
                .target = @fromBackingInt(extra[first + 1]),
                .arguments = ids(ir.ExprId, extra[first + 2 ..][0..count]),
            } },
            .SystemOp => .{ .system_op = .{
                .kind = reverse(ir.SystemOpKind, @as(model.SystemOpKind, @fromBackingInt(@intCast(extra[first])))),
                .flags = extra[first + 1],
                .arguments = ids(ir.ExprId, extra[first + 2 ..][0..count]),
            } },
            .Transform => .{ .transform = .{
                .kind = reverse(@FieldType(ir.Transform, "kind"), @as(model.TransformKind, @fromBackingInt(@intCast(extra[first])))),
                .target = @fromBackingInt(extra[first + 1]),
                .body = @fromBackingInt(extra[first + 2]),
                .initial = optionalId(ir.ExprId, extra[first + 3]),
                .parameters = ids(ir.SymbolId, extra[first + 4 ..][0..count]),
            } },
            .Scope => .{ .scope = .{
                .result = @fromBackingInt(extra[first]),
                .bindings = .{
                    .symbols = extra[first + 1 ..][0..count],
                    .values = extra[first + 1 + count ..][0..count],
                    .borrows = extra[first + 1 + 2 * count ..][0..count],
                    .len = count,
                },
            } },
            .Iteration => .{ .iteration = .{
                .initial = @fromBackingInt(extra[first]),
                .condition_parameter = @fromBackingInt(extra[first + 1]),
                .parameter = @fromBackingInt(extra[first + 2]),
                .environment_symbol = optionalId(ir.SymbolId, extra[first + 3]),
                .condition = @fromBackingInt(extra[first + 4]),
                .body = @fromBackingInt(extra[first + 5]),
                .postcondition = rhs != 0,
            } },
            .Call => .{ .call = .{
                .function = @fromBackingInt(extra[first]),
                .argument = @fromBackingInt(extra[first + 1]),
                .stores = extra[first + 2 ..][0..count],
            } },
            .Match => .{ .match_expr = .{
                .subject = optionalId(ir.ExprId, extra[first]),
                .fallback = @fromBackingInt(extra[first + 1]),
                .arms = .{
                    .conditions = extra[first + 2 ..][0..count],
                    .results = extra[first + 2 + count ..][0..count],
                    .len = count,
                },
            } },
            .Object => .{ .object = .{
                .fields = .{
                    .indices = extra[first + 1 ..][0..count],
                    .values = extra[first + 1 + count ..][0..count],
                    .len = count,
                },
                .evaluation = ids(ir.ExprId, extra[first + 1 + 2 * count ..][0..extra[first]]),
            } },
            .UnionMatch => .{ .union_match = .{
                .subject = @fromBackingInt(extra[first]),
                .fallback = optionalId(ir.ExprId, extra[first + 1]),
                .arms = .{
                    .variants = extra[first + 2 ..][0..count],
                    .symbols = extra[first + 2 + count ..][0..count],
                    .results = extra[first + 2 + 2 * count ..][0..count],
                    .len = count,
                },
            } },
            .MutRef => .{ .mut_ref = @fromBackingInt(lhs) },
            .MutProject => .{ .mut_project = if (rhs == 0)
                .{ .place = @fromBackingInt(extra[first]) }
            else
                .{
                    .place = @fromBackingInt(extra[first]),
                    .key = @fromBackingInt(extra[first + 1]),
                    .default_value = optionalId(ir.ExprId, extra[first + 2]),
                } },
            .MutWrite => .{ .mut_write = .{ .target = @fromBackingInt(lhs), .value = @fromBackingInt(rhs) } },
        };

        const span = table.spans[index * 2 ..][0..2];

        return .{ .type_id = @fromBackingInt(table.types[index]), .span = .{ .start = @intCast(span[0]), .end = @intCast(span[1]) }, .value = value };
    }
    fn word(lo: u32, hi: u32) u64 {
        return @as(u64, lo) | (@as(u64, hi) << 32);
    }

    fn ids(comptime Id: type, values: []const u32) []const Id {
        if (@typeInfo(Id).@"enum".tag_type != u32) @compileError("Incompatible ID representation");

        return @ptrCast(values);
    }
    fn reverse(comptime Target: type, value: anytype) Target {
        inline for (@typeInfo(Target).@"enum".field_names) |name| {
            if (model.convertEnum(@TypeOf(value), @field(Target, name)) == value) return @field(Target, name);
        }

        unreachable;
    }
};
