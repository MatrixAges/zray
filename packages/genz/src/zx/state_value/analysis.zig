const std = @import("std");
const ir = @import("zx").ir;
const Self = @This();

element_storage: []const bool = &.{},
selected: []const bool,
borrowed: []const bool,
keys: []const [32]u8,
queries: []const Queries.Kind = &.{},
pub fn create(allocator: std.mem.Allocator, program: ir.Program, local: []const bool, exported: []const ir.FunctionId) std.mem.Allocator.Error!Self {
    const boxed = try allocator.alloc(bool, program.types.count());

    defer allocator.free(boxed);
    @memset(boxed, false);

    const read_only = ReadOnly;
    const inline_rows = read_only.scope(program);
    const inline_records = try @import("seed_rows.zig").create(allocator, program, local, exported);

    defer allocator.free(inline_records);

    for (0..program.types.count()) |position| switch (program.types.at(position)) {
        .list => |child| if ((!inline_rows and !inline_records[@backingInt(child)]) or !read_only.record(program, child)) {
            mark(program, boxed, child);
        },
        .task => |task| mark(program, boxed, task.result),
        else => {},
    };

    for (0..program.stores.count()) |store_index| {
        const slot = program.stores.at(store_index);

        mark(program, boxed, slot.type_id);
    }

    comparisons(program, boxed, program.expressions, program.contracts);

    for (0..program.functions.count()) |function_row| {
        const function = program.functions.at(function_row);

        comparisons(program, boxed, function.expressions, function.contracts);

        for (0..function.stores.count()) |store_index| {
            const slot = function.stores.at(store_index);

            mark(program, boxed, slot.type_id);
        }

        if (function.external != null) {
            mark(program, boxed, function.input_type);
            mark(program, boxed, function.output_type);
        }
    }

    // Each output is walked in its own round; a type seen in the current round shows up twice within one output. A
    // type an earlier round reached was walked through or boxed, so whatever shows up twice within it is boxed already.
    const seen = try allocator.alloc(u32, program.types.count());

    defer allocator.free(seen);
    @memset(seen, 0);
    duplicates(program, boxed, seen, 1, program.output_type);

    for (0..program.functions.count()) |index| {
        const output = program.functions.at(index).output_type;

        if (seen[@backingInt(output)] == 0) duplicates(program, boxed, seen, @intCast(index + 2), output);
    }

    try Frozen.mark(allocator, program, boxed, inline_rows);

    const selected = try allocator.alloc(bool, program.types.count());

    errdefer allocator.free(selected);

    const seed_borrow = @import("seed_borrow.zig");
    const borrowed = try seed_borrow.create(allocator, program, boxed);

    errdefer allocator.free(borrowed);

    const element_storage = try seed_borrow.elements(allocator, program);

    errdefer allocator.free(element_storage);

    const keys = try allocator.alloc([32]u8, program.types.count());

    errdefer allocator.free(keys);

    for (0..program.types.count()) |index| {
        const value = program.types.at(index);

        selected[index] = value == .list or (!boxed[index] and (value == .object or value == .tuple));

        var hash = @import("zx").Sha256.init(.{});

        hash.update("state.value.origin.v12");

        const reference_layout_flag: u8 = 2;
        const element_layout_flag: u8 = 4;
        const layout: u8 = if (borrowed[index]) reference_layout_flag else @intFromBool(selected[index]);

        hash.update(&.{layout + if (element_storage[index]) element_layout_flag else @as(u8, 0)});

        switch (value) {
            .optional, .list => |child| hash.update(&keys[@backingInt(child)]),
            .object => |fields| if (selected[index]) {
                for (0..fields.len) |position| hash.update(&keys[@backingInt(fields.at(position).type_id)]);
            },
            .tuple => |items| if (selected[index]) {
                for (0..items.len) |position| hash.update(&keys[@backingInt(items.at(position))]);
            },
            else => {},
        }

        hash.final(&keys[index]);
    }

    const queries = try Queries.create(allocator, program, selected);

    return .{ .selected = selected, .borrowed = borrowed, .keys = keys, .queries = queries, .element_storage = element_storage };
}

fn duplicates(program: ir.Program, boxed: []bool, seen: []u32, round: u32, id: ir.TypeId) void {
    const index = @backingInt(id);

    if (boxed[index]) return;

    switch (program.typeOf(id)) {
        .object, .tuple => {
            if (seen[index] == round) {
                mark(program, boxed, id);

                return;
            }

            seen[index] = round;
        },
        else => {},
    }

    switch (program.typeOf(id)) {
        .optional => |child| duplicates(program, boxed, seen, round, child),
        .object => |fields| for (0..fields.len) |position| duplicates(program, boxed, seen, round, fields.at(position).type_id),
        .tuple => |items| for (0..items.len) |position| duplicates(program, boxed, seen, round, items.at(position)),
        else => {},
    }
}

pub fn represented(self: Self, program: ir.Program, id: ir.TypeId) bool {
    if (comptime @import("genz_options").generated_analysis) return Queries.read(self.queries[@backingInt(id)], .Represented);

    return switch (program.typeOf(id)) {
        .optional => |child| self.represented(program, child),
        else => self.selected[@backingInt(id)],
    };
}

pub fn inlineRows(self: Self, program: ir.Program, id: ir.TypeId) bool {
    if (comptime @import("genz_options").generated_analysis) return Queries.read(self.queries[@backingInt(id)], .InlineRows);

    return switch (program.typeOf(id)) {
        .list => |child| program.typeOf(child) == .object and self.selected[@backingInt(child)],
        .optional => |child| self.inlineRows(program, child),
        .object => |fields| found: {
            if (!self.selected[@backingInt(id)]) break :found false;

            for (0..fields.len) |index| if (self.inlineRows(program, fields.at(index).type_id)) break :found true;

            break :found false;
        },
        .tuple => |items| found: {
            if (!self.selected[@backingInt(id)]) break :found false;
            for (0..items.len) |index| if (self.inlineRows(program, items.at(index))) break :found true;

            break :found false;
        },
        else => false,
    };
}

pub fn referenced(self: Self, id: ir.TypeId) bool {
    const index = @backingInt(id);

    return index < self.borrowed.len and self.borrowed[index];
}

pub fn name(self: Self, allocator: std.mem.Allocator, id: ir.TypeId, base: []const u8) std.mem.Allocator.Error![]const u8 {
    var hash = @import("zx").Sha256.init(.{});

    hash.update(base);
    hash.update(&.{0});
    hash.update(&self.keys[@backingInt(id)]);

    return std.fmt.allocPrint(allocator, "value_{x}", .{hash.finalResult()});
}

pub fn nested(self: Self, program: ir.Program, id: ir.TypeId) bool {
    if (comptime @import("genz_options").generated_analysis) return Queries.read(self.queries[@backingInt(id)], .Nested);

    return switch (program.typeOf(id)) {
        .optional => |child| self.represented(program, child),
        .object => |fields| blk: {
            for (0..fields.len) |view_index| {
                const field = fields.at(view_index);

                if (self.represented(program, field.type_id)) break :blk true;
            }

            break :blk false;
        },
        .tuple => |items| blk: {
            for (0..items.len) |item_index| {
                const item = items.at(item_index);

                if (self.represented(program, item)) break :blk true;
            }

            break :blk false;
        },
        else => false,
    };
}

/// Boxes the types compared for equality against anything but `none`; reads the kind and binary columns directly.
fn comparisons(program: ir.Program, boxed: []bool, expressions: ir.ExpressionTable, contracts: ir.ContractTable) void {
    for (expressions.kinds, expressions.payloads) |kind, payload| {
        if (kind != .Binary) continue;

        const operator = expressions.binary_operators[payload];

        if (operator != .Equal and operator != .NotEqual) continue;

        const left = expressions.binary_left[payload];
        const right = expressions.binary_right[payload];

        if (expressions.kinds[left] == .None or expressions.kinds[right] == .None) continue;

        mark(program, boxed, @fromBackingInt(expressions.types[left]));
        mark(program, boxed, @fromBackingInt(expressions.types[right]));
    }

    for (contracts.expressions) |expressions_table| comparisons(program, boxed, expressions_table.*, .{});
}

pub fn mark(program: ir.Program, boxed: []bool, id: ir.TypeId) void {
    const index = @backingInt(id);

    if (boxed[index]) return;

    boxed[index] = true;

    switch (program.typeOf(id)) {
        .optional, .list => |child| mark(program, boxed, child),
        .task => |task| mark(program, boxed, task.result),
        .object => |fields| for (0..fields.len) |position| mark(program, boxed, fields.at(position).type_id),
        .tuple => |items| for (0..items.len) |position| mark(program, boxed, items.at(position)),
        else => {},
    }
}

pub const Frozen = struct {
    /// Records neither constructed nor forwarding aggregate state keep their ABI pointer. Child values retain their layouts and
    /// convert at projection boundaries; shared identity, native and task boundaries are boxed before this pass.
    pub fn mark(allocator: std.mem.Allocator, program: ir.Program, boxed: []bool, inline_rows: bool) std.mem.Allocator.Error!void {
        const count = program.types.count();
        const built = try allocator.alloc(bool, count);

        defer allocator.free(built);
        @memset(built, false);
        constructions(built, program.expressions, program.contracts);

        for (0..program.functions.count()) |index| {
            const function = program.functions.at(index);

            constructions(built, function.expressions, function.contracts);
        }

        for (0..program.functions.count()) |index| {
            const function = program.functions.at(index);

            if (function.external == null and !built[@backingInt(function.input_type)] and program.typeOf(function.input_type) == .object and @import("../value_call/analysis.zig").sharesAggregate(program, function.input_type, function.output_type)) {
                built[@backingInt(function.input_type)] = true;
            }
        }

        try @import("seed_rows.zig").carriers(allocator, program, boxed, built);

        for (0..count) |index| {
            if (program.types.at(index) == .object and !built[index] and !inline_rows) boxed[index] = true;
        }
    }

    fn constructions(built: []bool, expressions: ir.ExpressionTable, contracts: ir.ContractTable) void {
        for (expressions.kinds, expressions.types) |kind, type_id| {
            if (kind == .Object or kind == .Tuple or kind == .Parallel) built[type_id] = true;
        }

        for (contracts.expressions) |table| constructions(built, table.*, .{});
    }
};

pub const Queries = struct {
    pub const Kind = if (@import("genz_options").generated_analysis)
        std.meta.Child(@FieldType(std.meta.Child(@import("generated_function_facts").Output), "state_queries"))

    else
        u8;

    const Property = if (@import("genz_options").generated_analysis)
        @FieldType(std.meta.Child(@import("generated_state_query").Input), "property")
    else
        u8;

    pub fn create(allocator: std.mem.Allocator, program: ir.Program, selected: []const bool) std.mem.Allocator.Error![]const Kind {
        if (comptime !@import("genz_options").generated_analysis) return &.{};

        const generated = @import("generated_state_query_plan");
        const Input = std.meta.Child(generated.Input);
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), program.types);
        const input: Input = .{ .types = &types, .selected = selected };
        var scratch = std.heap.ArenaAllocator.init(allocator);

        defer scratch.deinit();

        const output = generated.executeIn(scratch.allocator(), &input) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        return allocator.dupe(Kind, output);
    }
    pub fn read(value: Kind, property: Property) bool {
        const table = comptime build();

        return table[@backingInt(value)][@backingInt(property)];
    }

    fn build() [@typeInfo(Kind).@"enum".field_names.len][@typeInfo(Property).@"enum".field_names.len]bool {
        const generated = @import("generated_state_query");
        var table: [@typeInfo(Kind).@"enum".field_names.len][@typeInfo(Property).@"enum".field_names.len]bool = undefined;

        for (std.enums.values(Kind)) |value| {
            for (std.enums.values(Property)) |property| {
                const input: std.meta.Child(generated.Input) = .{ .value = value, .property = property };

                table[@backingInt(value)][@backingInt(property)] = @import("zx").columns.invoke(generated.executeValue, std.heap.page_allocator, &input) catch unreachable;
            }
        }

        return table;
    }
};

pub const ReadOnly = struct {
    /// The seed uses inline input rows only when no function can publish an aggregate or an external effect.
    pub fn scope(program: ir.Program) bool {
        if (program.stores.count() != 0 or !scalar(program, program.output_type)) return false;
        if (@import("../entry_flags/seed.zig").parallel(program.body.block())) return false;
        if (!expressions(program.expressions, program.contracts)) return false;

        for (0..program.functions.count()) |index| {
            const function = program.functions.at(index);

            if (function.external != null or function.stores.count() != 0 or !scalar(program, function.output_type)) return false;
            if (@import("../entry_flags/seed.zig").parallel(function.body.block())) return false;
            if (!expressions(function.expressions, function.contracts)) return false;
        }

        return true;
    }
    fn scalar(program: ir.Program, id: ir.TypeId) bool {
        return switch (program.typeOf(id)) {
            .scalar, .enumeration, .error_set => true,
            .optional => |child| scalar(program, child),
            else => false,
        };
    }

    fn expressions(table: ir.ExpressionTable, contracts: ir.ContractTable) bool {
        if (table.collection_kinds.len != 0 or table.update_targets.len != 0 or table.parallel_count.len != 0 or table.task_bodies.len != 0 or table.awaits.len != 0 or table.cancellations.len != 0 or table.stores.len != 0) return false;
        for (table.transform_kinds) |kind| if (kind != .Sort) return false;
        for (contracts.expressions) |child| if (!expressions(child.*, .{})) return false;

        return true;
    }

    pub fn record(program: ir.Program, id: ir.TypeId) bool {
        return switch (program.typeOf(id)) {
            .scalar => |value| value != .string and value != .void,
            .enumeration, .error_set, .list => true,
            .optional => |child| program.typeOf(child) != .object and record(program, child),
            .object => |fields| result: {
                for (0..fields.len) |index| {
                    const child = fields.at(index).type_id;

                    if (program.typeOf(child) == .object or !record(program, child)) break :result false;
                }

                break :result true;
            },
            else => false,
        };
    }
};
