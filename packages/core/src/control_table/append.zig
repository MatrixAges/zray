const std = @import("std");
const model = @import("model.zig");
const ir = @import("../ir.zig");
const Storage = @import("storage.zig");

pub fn block(self: *Storage, allocator: std.mem.Allocator, values: []const ir.Statement) std.mem.Allocator.Error!ir.BlockId {
    try reserveBlock(self, allocator, values);

    const id: u32 = @intCast(self.block_first.items.len);
    const first: u32 = @intCast(self.statement_kinds.items.len);

    for (values) |value| {
        const row: struct { model.Kind, usize } = switch (value) {
            .evaluate => |item| blk: {
                const payload = self.evaluations.items.len;

                self.evaluations.appendAssumeCapacity(@backingInt(item));

                break :blk .{ .Evaluate, payload };
            },
            .constant => |item| blk: {
                const payload = self.constant_values.items.len;

                self.constant_symbols.appendAssumeCapacity(@backingInt(item.symbol));
                self.constant_values.appendAssumeCapacity(@backingInt(item.value));

                break :blk .{ .Constant, payload };
            },
            .parallel => |items| blk: {
                const payload = self.parallel_first.items.len;

                self.parallel_first.appendAssumeCapacity(@intCast(self.parallel_values.items.len));
                self.parallel_count.appendAssumeCapacity(@intCast(items.len));

                for (items) |item| {
                    self.parallel_symbols.appendAssumeCapacity(if (item.symbol) |symbol| @backingInt(symbol) else null);
                    self.parallel_values.appendAssumeCapacity(@backingInt(item.value));
                }

                break :blk .{ .Parallel, payload };
            },
            .destructure => |item| blk: {
                const payload = self.destructure_values.items.len;

                self.destructure_values.appendAssumeCapacity(@backingInt(item.value));
                self.destructure_first.appendAssumeCapacity(@intCast(self.destructure_symbols.items.len));
                self.destructure_count.appendAssumeCapacity(@intCast(item.symbols.len));
                for (item.symbols) |symbol| self.destructure_symbols.appendAssumeCapacity(if (symbol) |symbol_id| @backingInt(symbol_id) else null);

                break :blk .{ .Destructure, payload };
            },
            .branch => |item| blk: {
                const payload = self.branch_conditions.items.len;

                self.branch_conditions.appendAssumeCapacity(@backingInt(item.condition));
                self.branch_yes.appendAssumeCapacity(@backingInt(item.yes));
                self.branch_no.appendAssumeCapacity(@backingInt(item.no));

                break :blk .{ .Branch, payload };
            },
            .switch_stmt => |item| blk: {
                const payload = self.selection_subjects.items.len;

                self.selection_subjects.appendAssumeCapacity(@backingInt(item.subject));
                self.selection_first.appendAssumeCapacity(@intCast(self.case_bodies.items.len));
                self.selection_count.appendAssumeCapacity(@intCast(item.cases.len));
                self.selection_exhaustive.appendAssumeCapacity(item.exhaustive);

                for (item.cases) |case| {
                    self.case_values.appendAssumeCapacity(if (case.value) |expression| @backingInt(expression) else null);
                    self.case_bodies.appendAssumeCapacity(@backingInt(case.body));
                }

                break :blk .{ .Switch, payload };
            },
            .store_set => |item| blk: {
                const payload = self.setter_values.items.len;

                self.setter_slots.appendAssumeCapacity(item.slot);
                self.setter_values.appendAssumeCapacity(@backingInt(item.value));

                break :blk .{ .StoreSet, payload };
            },
            .result => |item| blk: {
                const payload = self.results.items.len;

                self.results.appendAssumeCapacity(if (item) |expression| @backingInt(expression) else null);

                break :blk .{ .Result, payload };
            },
        };

        self.statement_kinds.appendAssumeCapacity(row[0]);
        self.statement_payloads.appendAssumeCapacity(@intCast(row[1]));
    }

    self.block_first.appendAssumeCapacity(first);
    self.block_count.appendAssumeCapacity(@intCast(values.len));

    return @fromBackingInt(id);
}

const fields = @typeInfo(model.Table).@"struct".field_names;
const Counts = [fields.len]usize;

fn reserveBlock(self: *Storage, allocator: std.mem.Allocator, values: []const ir.Statement) std.mem.Allocator.Error!void {
    var counts = std.mem.zeroes(Counts);

    try add(&counts, &.{ "statement_kinds", "statement_payloads" }, values.len);
    try add(&counts, &.{ "block_first", "block_count" }, 1);

    for (values) |value| switch (value) {
        .evaluate => try add(&counts, &.{"evaluations"}, 1),
        .constant => try add(&counts, &.{ "constant_symbols", "constant_values" }, 1),
        .parallel => |items| {
            try add(&counts, &.{ "parallel_first", "parallel_count" }, 1);
            try add(&counts, &.{ "parallel_symbols", "parallel_values" }, items.len);
        },
        .destructure => |item| {
            try add(&counts, &.{ "destructure_values", "destructure_first", "destructure_count" }, 1);
            try add(&counts, &.{"destructure_symbols"}, item.symbols.len);
        },
        .branch => |item| {
            std.debug.assert(@backingInt(item.yes) < self.block_first.items.len and @backingInt(item.no) < self.block_first.items.len);

            try add(&counts, &.{ "branch_conditions", "branch_yes", "branch_no" }, 1);
        },
        .switch_stmt => |item| {
            for (item.cases) |case| std.debug.assert(@backingInt(case.body) < self.block_first.items.len);
            try add(&counts, &.{ "selection_subjects", "selection_first", "selection_count", "selection_exhaustive" }, 1);
            try add(&counts, &.{ "case_values", "case_bodies" }, item.cases.len);
        },
        .store_set => try add(&counts, &.{ "setter_slots", "setter_values" }, 1),
        .result => try add(&counts, &.{"results"}, 1),
    };

    inline for (fields, 0..) |name, index| {
        const existing = @field(self, name).items.len;

        if (existing > std.math.maxInt(u32) or counts[index] > std.math.maxInt(u32) - existing) return error.OutOfMemory;
    }

    inline for (fields, 0..) |name, index| {
        try @field(self, name).ensureUnusedCapacity(allocator, counts[index]);
    }
}

fn add(counts: *Counts, comptime names: []const []const u8, count: usize) std.mem.Allocator.Error!void {
    inline for (names) |name| {
        const index = comptime fieldIndex(name);

        if (count > std.math.maxInt(u32) - counts[index]) return error.OutOfMemory;

        counts[index] += count;
    }
}

fn fieldIndex(comptime name: []const u8) usize {
    inline for (fields, 0..) |candidate, index| {
        if (comptime std.mem.eql(u8, name, candidate)) return index;
    }

    @compileError("Unknown control column");
}
