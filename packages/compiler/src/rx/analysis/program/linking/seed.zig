const std = @import("std");
const ir = @import("zx").ir;
const Builder = @import("../builder.zig");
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
