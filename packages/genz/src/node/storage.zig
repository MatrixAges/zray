const std = @import("std");
const node = @import("../node.zig");
const Rows = @import("columns.zig").Rows;
const Columns = @import("columns.zig").Columns;
const schema = @import("columns.zig").Schema;
pub const stored = @import("stored.zig");

const Self = @This();

allocator: std.mem.Allocator,
expressions: Rows(stored.Value(node.Expression), schema.Expressions) = .init(),
statements: Rows(stored.Value(node.Statement), schema.Statements) = .init(),
declaration_rows: Rows(stored.Value(node.Declaration), schema.Declarations) = .init(),
field_columns: Columns(node.Field, schema.Fields, "") = .init(),
arm_columns: Columns(node.SelectionArm, schema.Arms, "") = .init(),
pub fn init(allocator: std.mem.Allocator) Self {
    return .{ .allocator = allocator };
}

pub fn get(self: *const Self, id: node.ExpressionId) stored.Value(node.Expression) {
    return self.expressions.get(@backingInt(id));
}
