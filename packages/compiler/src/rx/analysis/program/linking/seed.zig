const std = @import("std");
const ir = @import("zx").ir;
const Builder = @import("../../program.zig").Builder;
pub const missing = std.math.maxInt(u32);

pub const Plan = struct {
    returned: ir.ExprId,
    rows: []const u32,
    bindings: []const u32,
    count: usize,
};

pub fn plan(allocator: std.mem.Allocator, builder: *const Builder, program: ir.Program) Builder.Error!Plan {
    const block = program.body.block();

    if (block.len == 0 or program.symbols.count() < block.len) return error.InvalidModule;
    if (program.functions.count() != 0 or program.stores.count() != 0) return error.InvalidModule;
    if (program.expressions.count() > missing - builder.expressions.count()) return error.OutOfMemory;

    const count = block.len - 1;
    const returned = block.at(count);

    if (returned != .result or returned.result == null) return error.InvalidModule;

    const rows = try allocator.alloc(u32, program.expressions.count());

    @memset(rows, 0);

    for (0..count) |index| {
        const statement = block.at(index);

        if (statement != .constant) return error.InvalidModule;

        const source = statement.constant;
        const row = @backingInt(source.value);

        if (@backingInt(source.symbol) != index + 1 or row >= rows.len) return error.InvalidModule;

        const value = program.expressions.at(row).value;

        if (value != .tuple_field or value.tuple_field.index != index) return error.InvalidModule;
        if (@backingInt(value.tuple_field.target) >= rows.len) return error.InvalidModule;

        const target = program.expression(value.tuple_field.target).value;

        if (target != .reference or @backingInt(target.reference) != 0) return error.InvalidModule;

        rows[row] = missing;
    }

    const bindings = try allocator.alloc(u32, count);
    const target = builder.symbols.view();

    for (bindings, program.symbols.names[1..block.len], program.symbols.types[1..block.len]) |*output, name, type_id| {
        output.* = missing;

        for (builder.bindings.items) |binding| {
            const index = @backingInt(binding);

            if (!std.mem.eql(u8, name, target.names[index])) continue;
            if (target.types[index] != type_id) return error.InvalidModule;

            output.* = index;
        }
    }

    const table = program.expressions;
    var next_id = builder.expressions.count();

    for (rows, table.kinds, table.payloads) |*row, kind, payload| {
        if (row.* == missing) continue;

        switch (kind) {
            .StoreGet, .Call, .Task, .AwaitTask, .CancelTask, .Parallel => return error.InvalidModule,
            else => {},
        }

        if (kind == .Reference and table.references[payload] == 0) {
            row.* = missing;
        } else {
            row.* = @intCast(next_id);
            next_id += 1;
        }
    }

    const index = @backingInt(returned.result.?);

    if (index >= rows.len or rows[index] == missing) return error.InvalidModule;

    return .{ .returned = @fromBackingInt(rows[index]), .rows = rows, .bindings = bindings, .count = next_id - builder.expressions.count() };
}

pub const Mapping = struct {
    const Self = @This();

    bindings: []const u32,
    locals_base: usize,
    symbol_count: usize,
    expressions: []const u32,
    available: usize = 0,
    pub fn seedId(self: *const Self, value: ir.ExprId) Builder.Error!ir.ExprId {
        const index = @backingInt(value);

        if (index >= self.available) return error.InvalidModule;

        const target = self.expressions[index];

        return if (target == missing) error.InvalidModule else @fromBackingInt(target);
    }
    pub fn seedSymbol(self: *const Self, value: ir.SymbolId) Builder.Error!ir.SymbolId {
        const index = @backingInt(value);

        if (index == 0 or index >= self.symbol_count) return error.InvalidModule;

        const offset = index - 1;

        if (offset >= self.bindings.len) return @fromBackingInt(@intCast(self.locals_base + (offset - self.bindings.len)));

        const target = self.bindings[offset];

        return if (target == missing) error.InvalidModule else @fromBackingInt(target);
    }
};

const header_columns = .{ "kinds", "payloads", "types", "span_start", "span_end" };

pub fn publishHeaders(storage: *ir.ExpressionStorage, source: *const ir.ExpressionTable, rows: []const u32, count: usize) void {
    const kinds = storage.kinds.unusedCapacitySlice()[0..count];
    const types = storage.types.unusedCapacitySlice()[0..count];
    const starts = storage.span_start.unusedCapacitySlice()[0..count];
    const ends = storage.span_end.unusedCapacitySlice()[0..count];
    var target: usize = 0;

    for (rows, 0..) |row, index| {
        if (row == missing) continue;

        kinds[target] = source.kinds[index];
        types[target] = source.types[index];
        starts[target] = source.span_start[index];
        ends[target] = source.span_end[index];
        target += 1;
    }

    inline for (header_columns) |name| @field(storage, name).items.len += count;
}

pub const Fixed = struct {
    const ExpressionKind = std.meta.Elem(@FieldType(ir.ExpressionTable, "kinds"));

    pub fn append(builder: *Builder, mapping: *const Mapping, table: *const ir.ExpressionTable, index: usize, borrow_text: bool) Builder.Error!usize {
        const kind = table.kinds[index];
        const row = table.payloads[index];

        return switch (kind) {
            .None, .Unit => 0,
            .Integer => try put(builder, &.{"integers"}, .{table.integers[row]}),
            .NegativeInteger => try put(builder, &.{"negative_integers"}, .{table.negative_integers[row]}),
            .Float => try put(builder, &.{"floats"}, .{table.floats[row]}),
            .String => try put(builder, &.{"strings"}, .{if (borrow_text) table.strings[row] else try builder.allocator.dupe(u8, table.strings[row])}),
            .Boolean => try put(builder, &.{"booleans"}, .{table.booleans[row]}),
            .EnumValue => try put(builder, &.{"enumerations"}, .{table.enumerations[row]}),
            .ErrorValue => try put(builder, &.{"errors"}, .{table.errors[row]}),
            else => visit(kind, Seed{ .builder = builder, .mapping = mapping, .table = table, .row = row }),
        };
    }

    pub fn visit(kind: ExpressionKind, context: anytype) @TypeOf(context).Output {
        return switch (kind) {
            .Reference => context.mapped(.{ .symbols = &.{"references"} }),
            .Some => context.mapped(.{ .expressions = &.{"some"} }),
            .Capture => context.mapped(.{ .expressions = &.{"captures"} }),
            .OptionalValue => context.mapped(.{ .expressions = &.{"optional_values"} }),
            .Length => context.mapped(.{ .expressions = &.{"lengths"} }),
            .Field, .TupleField => context.mapped(.{
                .expressions = &.{"projection_targets"},
                .raw = &.{"projection_indices"},
            }),
            .Index => context.mapped(.{ .expressions = &.{ "index_targets", "index_values" } }),
            .Unary => context.mapped(.{
                .expressions = &.{"unary_operands"},
                .metadata = &.{"unary_operators"},
            }),
            .Binary => context.mapped(.{
                .expressions = &.{ "binary_left", "binary_right" },
                .metadata = &.{"binary_operators"},
            }),
            .Conditional => context.mapped(.{ .expressions = &.{ "conditional_conditions", "conditional_yes", "conditional_no" } }),
            .ListUpdate => context.mapped(.{ .expressions = &.{ "update_targets", "update_indices", "update_values" } }),
            .Iteration => context.mapped(.{
                .expressions = &.{ "iteration_initials", "iteration_conditions", "iteration_bodies" },
                .symbols = &.{ "iteration_condition_parameters", "iteration_parameters" },
                .optional = "iteration_environment_symbols",
                .metadata = &.{"iteration_postconditions"},
            }),
            else => error.InvalidModule,
        };
    }

    pub const Payload = struct {
        expressions: []const []const u8 = &.{},
        symbols: []const []const u8 = &.{},
        raw: []const []const u8 = &.{},
        optional: ?[]const u8 = null,
        metadata: []const []const u8 = &.{},
    };
    const Seed = struct {
        pub const Output = Builder.Error!usize;
        builder: *Builder,
        mapping: *const Mapping,
        table: *const ir.ExpressionTable,
        row: u32,
        pub fn mapped(self: Seed, comptime payload: Payload) Output {
            const builder = self.builder;
            const mapping = self.mapping;
            const table = self.table;
            const row = self.row;
            const fields = comptime payload.expressions ++ payload.symbols ++ payload.raw;
            const optional: []const []const u8 = comptime if (payload.optional) |name| &.{name} else &.{};
            const reserved = comptime fields ++ optional ++ payload.metadata;
            const storage = &builder.expressions;
            const index = @field(storage, fields[0]).items.len;

            try storage.reserveColumns(builder.allocator, reserved, 1);

            inline for (payload.expressions) |name| {
                const id = try mapping.seedId(@fromBackingInt(@field(table, name)[row]));

                @field(storage, name).unusedCapacitySlice()[0] = @backingInt(id);
            }

            inline for (payload.symbols) |name| {
                const id = try mapping.seedSymbol(@fromBackingInt(@field(table, name)[row]));

                @field(storage, name).unusedCapacitySlice()[0] = @backingInt(id);
            }

            inline for (payload.raw) |name| @field(storage, name).unusedCapacitySlice()[0] = @field(table, name)[row];

            if (comptime payload.optional) |name| {
                const id = @field(table, name)[row];

                @field(storage, name).unusedCapacitySlice()[0] = if (id) |value| @backingInt(try mapping.seedSymbol(@fromBackingInt(value))) else null;
            }

            inline for (fields ++ optional) |name| @field(storage, name).items.len += 1;
            inline for (payload.metadata) |name| @field(storage, name).appendAssumeCapacity(@field(table, name)[row]);

            return index;
        }
    };

    fn put(builder: *Builder, comptime columns: []const []const u8, values: anytype) Builder.Error!usize {
        const storage = &builder.expressions;
        const index = @field(storage, columns[0]).items.len;

        try storage.reserveColumns(builder.allocator, columns, 1);

        inline for (columns, 0..) |column, field| @field(storage, column).appendAssumeCapacity(values[field]);

        return index;
    }
};

pub fn inlineValue(builder: *Builder, program: ir.Program, borrow_text: bool, allocator: std.mem.Allocator) Builder.Error!ir.ExprId {
    const layout = try plan(allocator, builder, program);
    const storage = &builder.expressions;
    const base = storage.count();

    try storage.reserveHeaders(builder.allocator, layout.count);

    const local_first = layout.bindings.len + 1;

    var mapping = Mapping{
        .bindings = layout.bindings,
        .locals_base = builder.symbols.count(),
        .symbol_count = program.symbols.count(),
        .expressions = layout.rows,
    };

    const payloads = storage.payloads.unusedCapacitySlice()[0..layout.count];

    try builder.symbols.appendFresh(builder.allocator, program.symbols, local_first, borrow_text);

    for (layout.rows, 0..) |row, index| {
        if (row == missing) continue;

        mapping.available = index;

        const payload = switch (program.expressions.kinds[index]) {
            .List, .Tuple, .Template, .ListOperation, .Transform, .Scope, .Match, .Object => try @import("operands/seed.zig").append(builder, &mapping, &program.expressions, index),
            else => try Fixed.append(builder, &mapping, &program.expressions, index, borrow_text),
        };

        payloads[row - base] = @intCast(payload);
    }

    publishHeaders(storage, &program.expressions, layout.rows, layout.count);

    return layout.returned;
}
