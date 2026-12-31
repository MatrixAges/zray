const std = @import("std");
const Layouts = @import("../ir.zig").Layouts;
pub const Kind = if (Layouts != void) Layouts.StatementKind else enum { Evaluate, Constant, Parallel, Destructure, Branch, Switch, StoreSet, Result, MutBind };

pub const Table = struct {
    pub const validStructure = Validation.structure;

    pub fn dupe(src: anytype, allocator: std.mem.Allocator) std.mem.Allocator.Error!Table {
        const fields = @typeInfo(Table).@"struct".field_names;
        var result: Table = .{};
        var completed: usize = 0;

        errdefer inline for (0..fields.len) |offset| {
            const index = fields.len - 1 - offset;
            const name = fields[index];

            if (index < completed) allocator.free(@field(result, name));
        };

        inline for (fields, 0..) |name, index| {
            const Field = @FieldType(Table, name);
            const Elem = std.meta.Elem(Field);
            const source = @field(src, name);
            const SrcElem = std.meta.Elem(@TypeOf(source));

            if (comptime std.mem.eql(u8, name, "statement_kinds") and SrcElem != Kind) {
                const kinds = try allocator.alloc(Kind, source.len);

                for (source, kinds) |item, *dst| {
                    dst.* = @fromBackingInt(if (@typeInfo(SrcElem) == .@"enum") @backingInt(item) else item);
                }

                @field(result, name) = kinds;
            } else {
                @field(result, name) = try allocator.dupe(Elem, source);
            }

            completed = index + 1;
        }

        return result;
    }

    block_count: []const u32 = &.{},
    block_first: []const u32 = &.{},
    branch_conditions: []const u32 = &.{},
    branch_no: []const u32 = &.{},
    branch_yes: []const u32 = &.{},
    case_bodies: []const u32 = &.{},
    case_values: []const ?u32 = &.{},
    constant_symbols: []const u32 = &.{},
    constant_values: []const u32 = &.{},
    destructure_count: []const u32 = &.{},
    destructure_first: []const u32 = &.{},
    destructure_symbols: []const ?u32 = &.{},
    destructure_values: []const u32 = &.{},
    evaluations: []const u32 = &.{},
    mut_bind_symbols: []const u32 = &.{},
    mut_bind_values: []const u32 = &.{},
    parallel_count: []const u32 = &.{},
    parallel_first: []const u32 = &.{},
    parallel_symbols: []const ?u32 = &.{},
    parallel_values: []const u32 = &.{},
    results: []const ?u32 = &.{},
    selection_count: []const u32 = &.{},
    selection_exhaustive: []const bool = &.{},
    selection_first: []const u32 = &.{},
    selection_subjects: []const u32 = &.{},
    setter_slots: []const u32 = &.{},
    setter_values: []const u32 = &.{},
    statement_kinds: []const Kind = &.{},
    statement_payloads: []const u32 = &.{},
};

comptime {
    if (Layouts != void) @import("../columns.zig").checkLayout(Layouts.Control, Table, true);
}

const Validation = struct {
    const ControlTable = @import("model.zig").Table;

    pub fn structure(table: ControlTable) bool {
        inline for (@typeInfo(ControlTable).@"struct".field_names) |name| {
            if (@field(table, name).len > std.math.maxInt(u32)) return false;
        }

        if (table.statement_kinds.len != table.statement_payloads.len) return false;
        if (table.constant_values.len != table.constant_symbols.len) return false;
        if (table.mut_bind_values.len != table.mut_bind_symbols.len) return false;
        if (table.parallel_first.len != table.parallel_count.len) return false;
        if (table.parallel_values.len != table.parallel_symbols.len) return false;
        if (table.destructure_values.len != table.destructure_first.len or table.destructure_values.len != table.destructure_count.len) return false;
        if (table.branch_conditions.len != table.branch_yes.len or table.branch_conditions.len != table.branch_no.len) return false;
        if (table.selection_subjects.len != table.selection_first.len or table.selection_subjects.len != table.selection_count.len or table.selection_subjects.len != table.selection_exhaustive.len) return false;
        if (table.case_values.len != table.case_bodies.len) return false;
        if (table.setter_slots.len != table.setter_values.len) return false;
        if (table.block_first.len != table.block_count.len) return false;
        if (!segments(table.parallel_first, table.parallel_count, table.parallel_values.len)) return false;
        if (!segments(table.destructure_first, table.destructure_count, table.destructure_symbols.len)) return false;
        if (!segments(table.selection_first, table.selection_count, table.case_bodies.len)) return false;
        if (!segments(table.block_first, table.block_count, table.statement_kinds.len)) return false;

        const lengths = [_]usize{ table.evaluations.len, table.constant_values.len, table.parallel_first.len, table.destructure_values.len, table.branch_conditions.len, table.selection_subjects.len, table.setter_values.len, table.results.len, table.mut_bind_values.len };
        var counts: [lengths.len]usize = @splat(0);

        for (table.statement_kinds, table.statement_payloads) |kind, payload| {
            const index = @backingInt(kind);

            if (payload != counts[index] or payload >= lengths[index]) return false;

            counts[index] += 1;
        }

        if (!std.mem.eql(usize, &counts, &lengths)) return false;

        for (table.block_first, table.block_count, 0..) |first, count, block| {
            for (table.statement_kinds[first..][0..count], table.statement_payloads[first..][0..count]) |kind, payload| switch (kind) {
                .Branch => {
                    if (table.branch_yes[payload] >= block or table.branch_no[payload] >= block) return false;
                },
                .Switch => {
                    const start = table.selection_first[payload];
                    const size = table.selection_count[payload];

                    for (table.case_bodies[start..][0..size]) |child| if (child >= block) return false;
                },
                else => {},
            };
        }

        return true;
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

pub const Rows = struct {
    const ir = @import("../ir.zig");
    const model = @import("model.zig");

    pub const Block = struct {
        control: *const model.Table,
        first: usize,
        len: usize,
        pub fn prefix(self: Block, count: usize) Block {
            @import("std").debug.assert(count <= self.len);

            var result = self;
            result.len = count;

            return result;
        }
        pub fn at(self: Block, index: usize) Statement {
            const first = self.first;
            const kind = self.control.statement_kinds[first..][0..self.len][index];
            const payload = self.control.statement_payloads[first..][0..self.len][index];

            return statement(self.control, kind, payload);
        }
    };

    pub const Statement = union(enum) {
        evaluate: ir.ExprId,
        constant: @FieldType(ir.Statement, "constant"),
        parallel: Invocations,
        destructure: struct { symbols: Symbols, value: ir.ExprId },
        branch: struct { condition: ir.ExprId, yes: Block, no: Block },
        switch_stmt: struct { subject: ir.ExprId, cases: Cases, exhaustive: bool },
        store_set: @FieldType(ir.Statement, "store_set"),
        result: ?ir.ExprId,
        mut_bind: @FieldType(ir.Statement, "mut_bind"),
    };
    pub fn block(control: *const model.Table, root: ir.BlockId) Block {
        const index = @backingInt(root);

        return .{ .control = control, .first = control.block_first[index], .len = control.block_count[index] };
    }
    fn statement(control: *const model.Table, kind: model.Kind, payload: u32) Statement {
        return switch (kind) {
            .Evaluate => .{ .evaluate = @fromBackingInt(control.evaluations[payload]) },
            .Constant => .{ .constant = .{ .symbol = @fromBackingInt(control.constant_symbols[payload]), .value = @fromBackingInt(control.constant_values[payload]) } },
            .Parallel => blk: {
                const first = control.parallel_first[payload];
                const count = control.parallel_count[payload];

                break :blk .{ .parallel = .{ .symbols = control.parallel_symbols[first..][0..count], .values = control.parallel_values[first..][0..count], .len = count } };
            },
            .Destructure => blk: {
                const first = control.destructure_first[payload];
                const count = control.destructure_count[payload];

                break :blk .{ .destructure = .{ .symbols = .{ .values = control.destructure_symbols[first..][0..count], .len = count }, .value = @fromBackingInt(control.destructure_values[payload]) } };
            },
            .Branch => .{ .branch = .{ .condition = @fromBackingInt(control.branch_conditions[payload]), .yes = block(control, @fromBackingInt(control.branch_yes[payload])), .no = block(control, @fromBackingInt(control.branch_no[payload])) } },
            .Switch => blk: {
                const first = control.selection_first[payload];
                const count = control.selection_count[payload];

                break :blk .{ .switch_stmt = .{ .subject = @fromBackingInt(control.selection_subjects[payload]), .cases = .{ .control = control, .values = control.case_values[first..][0..count], .bodies = control.case_bodies[first..][0..count], .len = count }, .exhaustive = control.selection_exhaustive[payload] } };
            },
            .StoreSet => .{ .store_set = .{ .slot = control.setter_slots[payload], .value = @fromBackingInt(control.setter_values[payload]) } },
            .Result => .{ .result = if (control.results[payload]) |id| @fromBackingInt(id) else null },
            .MutBind => .{ .mut_bind = .{ .symbol = @fromBackingInt(control.mut_bind_symbols[payload]), .value = @fromBackingInt(control.mut_bind_values[payload]) } },
        };
    }
    pub const Invocations = struct {
        symbols: []const ?u32,
        values: []const u32,
        len: usize,
        pub fn at(self: Invocations, index: usize) ir.ParallelCall {
            return .{ .symbol = if (self.symbols[index]) |id| @fromBackingInt(id) else null, .value = @fromBackingInt(self.values[index]) };
        }
    };
    pub const Symbols = struct {
        values: []const ?u32,
        len: usize,
        pub fn at(self: Symbols, index: usize) ?ir.SymbolId {
            return if (self.values[index]) |id| @fromBackingInt(id) else null;
        }
    };
    pub const Cases = struct {
        control: *const model.Table,
        values: []const ?u32,
        bodies: []const u32,
        len: usize,
        pub fn at(self: Cases, index: usize) struct { value: ?ir.ExprId, body: Block } {
            return .{ .value = if (self.values[index]) |id| @fromBackingInt(id) else null, .body = block(self.control, @fromBackingInt(self.bodies[index])) };
        }
    };
};
