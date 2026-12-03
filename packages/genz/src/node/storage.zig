const std = @import("std");
const node = @import("../node.zig");
const Rows = @import("columns.zig").Rows;
const Columns = @import("columns.zig").Columns;
const Plain = @import("import_payloads.zig").Plain;
const SpanPool = @import("span_pool.zig").SpanPool;
const schema = @import("columns.zig").Schema;
pub const stored = @import("stored.zig");

const Self = @This();

allocator: std.mem.Allocator,
expressions: Rows(stored.Value(node.Expression), schema.Expressions) = .init(),
statements: Rows(stored.Value(node.Statement), schema.Statements) = .init(),
declaration_rows: Rows(stored.Value(node.Declaration), schema.Declarations) = .init(),
field_columns: Columns(node.Field, schema.Fields, "") = .init(),
arm_columns: Columns(node.SelectionArm, schema.Arms, "") = .init(),
expression_spans: SpanPool(node.ExpressionId) = .{},
pub fn init(allocator: std.mem.Allocator) Self {
    return .{ .allocator = allocator };
}

pub fn append(self: *Self, allocator: std.mem.Allocator, value: node.Expression) std.mem.Allocator.Error!node.ExpressionId {
    const row = try stored.copy(self, allocator, value);

    return @fromBackingInt(try self.expressions.append(allocator, row));
}

pub fn get(self: *const Self, id: node.ExpressionId) stored.Value(node.Expression) {
    return self.expressions.get(@backingInt(id));
}

pub fn expressionSpan(self: *Self, allocator: std.mem.Allocator, values: []const node.ExpressionId) std.mem.Allocator.Error![]const node.ExpressionId {
    return self.expression_spans.copy(allocator, values);
}

pub fn block(self: *Self, allocator: std.mem.Allocator, values: []const node.Statement) std.mem.Allocator.Error!node.Block {
    return .{
        .start = try self.appendDirect(allocator, "statements", values),
        .len = @intCast(values.len),
    };
}

pub fn fields(self: *Self, allocator: std.mem.Allocator, values: []const node.Field) std.mem.Allocator.Error!stored.Fields {
    const start: u32 = @intCast(self.field_columns.count());

    try Plain.appendBorrowedRows(allocator, &self.field_columns, values);

    return .{ .start = start, .len = @intCast(values.len) };
}

pub fn arms(self: *Self, allocator: std.mem.Allocator, values: []const node.SelectionArm) std.mem.Allocator.Error!stored.Arms {
    const start: u32 = @intCast(self.arm_columns.count());

    try Plain.appendBorrowedRows(allocator, &self.arm_columns, values);

    return .{ .start = start, .len = @intCast(values.len) };
}

pub fn declarations(self: *Self, allocator: std.mem.Allocator, values: []const node.Declaration) std.mem.Allocator.Error!stored.Declarations {
    return .{
        .start = try self.appendDirect(allocator, "declaration_rows", values),
        .len = @intCast(values.len),
    };
}

fn appendDirect(self: *Self, allocator: std.mem.Allocator, comptime field: []const u8, values: anytype) std.mem.Allocator.Error!u32 {
    const table = &@field(self, field);
    const start = table.tags.items.len;

    try table.reserveHeaders(allocator, values.len);

    errdefer {
        table.tags.items.len = start;
        table.offsets.items.len = start;
    }

    for (values) |source| {
        const value = try stored.copy(self, allocator, source);

        try table.appendAssumeHeaderCapacity(allocator, value);
    }

    return @intCast(start);
}
