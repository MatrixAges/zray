const schema = @import("../ir/schema.zig");
const Layout = schema.Control;
pub const Kind = if (schema.generated) schema.Columns.StatementKind else enum { Evaluate, Constant, Parallel, Destructure, Branch, Switch, StoreSet, Result };

pub const Table = struct {
    pub const validStructure = Validation.structure;

    block_count: schema.column(Layout, "block_count", []const u32) = &.{},
    block_first: schema.column(Layout, "block_first", []const u32) = &.{},
    branch_conditions: schema.column(Layout, "branch_conditions", []const u32) = &.{},
    branch_no: schema.column(Layout, "branch_no", []const u32) = &.{},
    branch_yes: schema.column(Layout, "branch_yes", []const u32) = &.{},
    case_bodies: schema.column(Layout, "case_bodies", []const u32) = &.{},
    case_values: schema.column(Layout, "case_values", []const ?u32) = &.{},
    constant_symbols: schema.column(Layout, "constant_symbols", []const u32) = &.{},
    constant_values: schema.column(Layout, "constant_values", []const u32) = &.{},
    destructure_count: schema.column(Layout, "destructure_count", []const u32) = &.{},
    destructure_first: schema.column(Layout, "destructure_first", []const u32) = &.{},
    destructure_symbols: schema.column(Layout, "destructure_symbols", []const ?u32) = &.{},
    destructure_values: schema.column(Layout, "destructure_values", []const u32) = &.{},
    evaluations: schema.column(Layout, "evaluations", []const u32) = &.{},
    parallel_count: schema.column(Layout, "parallel_count", []const u32) = &.{},
    parallel_first: schema.column(Layout, "parallel_first", []const u32) = &.{},
    parallel_symbols: schema.column(Layout, "parallel_symbols", []const ?u32) = &.{},
    parallel_values: schema.column(Layout, "parallel_values", []const u32) = &.{},
    results: schema.column(Layout, "results", []const ?u32) = &.{},
    selection_count: schema.column(Layout, "selection_count", []const u32) = &.{},
    selection_exhaustive: schema.column(Layout, "selection_exhaustive", []const bool) = &.{},
    selection_first: schema.column(Layout, "selection_first", []const u32) = &.{},
    selection_subjects: schema.column(Layout, "selection_subjects", []const u32) = &.{},
    setter_slots: schema.column(Layout, "setter_slots", []const u32) = &.{},
    setter_values: schema.column(Layout, "setter_values", []const u32) = &.{},
    statement_kinds: schema.column(Layout, "statement_kinds", []const Kind) = &.{},
    statement_payloads: schema.column(Layout, "statement_payloads", []const u32) = &.{},
};

comptime {
    schema.checkTable(Layout, Table);
}

const Validation = struct {
    const std = @import("std");
    const ControlTable = @import("model.zig").Table;

    pub fn structure(table: ControlTable) bool {
        inline for (@typeInfo(ControlTable).@"struct".field_names) |name| {
            if (@field(table, name).len > std.math.maxInt(u32)) return false;
        }

        if (table.statement_kinds.len != table.statement_payloads.len) return false;
        if (table.constant_values.len != table.constant_symbols.len) return false;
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

        const lengths = [_]usize{ table.evaluations.len, table.constant_values.len, table.parallel_first.len, table.destructure_values.len, table.branch_conditions.len, table.selection_subjects.len, table.setter_values.len, table.results.len };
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
