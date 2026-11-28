const std = @import("std");
const zx = @import("zx");
const model = Abi;
const NativeTypes = @import("../../../semantic/resolving/host/native.zig");
const TypeModel = @import("../../../semantic/resolving/host/model.zig");
const Self = @This();
const borrow = @import("../../../../ir/canonical/borrow.zig");
pub const Expression = struct { source: *const zx.ast.Expression, target: *model.Node, index: usize };
pub const Body = struct { source: zx.ast.Block, target: *model.Block };
pub const Pending = union(enum) { expression: Expression, block: Body };

allocator: std.mem.Allocator,
types: NativeTypes,
pending: std.ArrayList(Pending) = .empty,
references: std.AutoHashMapUnmanaged(*const zx.ast.Expression, u64) = .empty,
nodes: std.ArrayList(*const model.Node) = .empty,
items: std.ArrayList(*const model.Edge) = .empty,
fields: std.ArrayList(*const model.Field) = .empty,
parameters: std.ArrayList(*const model.Parameter) = .empty,
parts: std.ArrayList(*const model.Part) = .empty,
arms: std.ArrayList(*const model.Arm) = .empty,
statements: std.ArrayList(*const model.Statement) = .empty,
blocks: std.ArrayList(*const model.Block) = .empty,
block_items: std.ArrayList(*const model.BlockItem) = .empty,
names: std.ArrayList(*const model.Name) = .empty,
cases: std.ArrayList(*const model.Case) = .empty,
constant_names: std.ArrayList([]const u8) = .empty,
expression_names: std.ArrayList([]const u8) = .empty,
expression_values: std.ArrayList([]const u8) = .empty,
field_names: std.ArrayList([]const u8) = .empty,
parameter_names: std.ArrayList([]const u8) = .empty,
template_values: std.ArrayList([]const u8) = .empty,
statement_names: std.ArrayList([]const u8) = .empty,
destructure_names: std.ArrayList([]const u8) = .empty,
binding_keys: std.ArrayList([]const u8) = .empty,
type_references: std.ArrayList(*const TypeModel.Reference) = .empty,
pub fn expression(self: *Self, source: *const zx.ast.Expression) std.mem.Allocator.Error!u64 {
    if (self.references.get(source)) |index| return index;

    const index = self.nodes.items.len;
    const target = try self.allocator.create(model.Node);

    try self.references.put(self.allocator, source, index);
    try self.nodes.append(self.allocator, target);
    try self.expression_names.append(self.allocator, "");
    try self.expression_values.append(self.allocator, "");
    try self.pending.append(self.allocator, .{ .expression = .{ .source = source, .target = target, .index = index } });

    return index;
}

pub fn block(self: *Self, source: zx.ast.Block) std.mem.Allocator.Error!u64 {
    const index = self.blocks.items.len;
    const target = try self.allocator.create(model.Block);

    try self.blocks.append(self.allocator, target);
    try self.pending.append(self.allocator, .{ .block = .{ .source = source, .target = target } });

    return index;
}

pub fn typeReference(self: *Self, source: *const zx.ast.Type) std.mem.Allocator.Error!u64 {
    const value = try self.types.reference(source);
    const index = self.type_references.items.len;

    try self.type_references.append(self.allocator, value);

    return index;
}

pub fn span(self: *Self, source: zx.Span) std.mem.Allocator.Error!*const model.Span {
    return self.keep(model.Span, .{ .start = source.start, .end = source.end });
}

pub fn keep(self: *Self, comptime T: type, value: T) std.mem.Allocator.Error!*const T {
    const result = try self.allocator.create(T);

    result.* = value;

    return result;
}

pub const Finished = struct { expressions: *const model.Expressions, blocks: *const model.Blocks, native: *const model.Native };

pub fn finish(context: *Self, declarations: []const zx.ast.Declaration, import_names: []const []const u8, function_name: ?[]const u8) std.mem.Allocator.Error!Finished {
    while (context.pending.pop()) |pending| switch (pending) {
        .expression => |value| try @import("expressions.zig").fill(context, value),
        .block => |value| try @import("blocks.zig").fill(context, value),
    };

    const types = try context.types.prepare(declarations, null);

    const text = try context.keep(model.Text, .{
        .constant_names = context.constant_names.items,
        .expression_names = context.expression_names.items,
        .expression_values = context.expression_values.items,
        .field_names = context.field_names.items,
        .parameter_names = context.parameter_names.items,
        .template_values = context.template_values.items,
        .statement_names = context.statement_names.items,
        .destructure_names = context.destructure_names.items,
        .binding_keys = context.binding_keys.items,
        .type_references = borrow.slice(@FieldType(model.Text, "type_references"), @as([]const *const TypeModel.Reference, context.type_references.items)),
    });

    const native_fields = .{
        .types = borrow.pointer(@FieldType(model.Native, "types"), types.source),
        .text = text,
        .import_names = import_names,
        .function_name = function_name,
    };

    var native_value: model.Native = undefined;

    inline for (@typeInfo(model.Native).@"struct".field_names) |name| @field(native_value, name) = @field(native_fields, name);

    const native = try context.keep(model.Native, native_value);

    const expressions = try context.keep(model.Expressions, .{
        .nodes = context.nodes.items,
        .items = context.items.items,
        .fields = context.fields.items,
        .parameters = context.parameters.items,
        .parts = context.parts.items,
        .arms = context.arms.items,
    });

    const blocks = try context.keep(model.Blocks, .{
        .statements = context.statements.items,
        .blocks = context.blocks.items,
        .items = context.block_items.items,
        .names = context.names.items,
        .cases = context.cases.items,
    });

    return .{ .expressions = expressions, .blocks = blocks, .native = native };
}

pub const Abi = struct {
    const Input = @import("../root.zig").Abi.Input;
    pub const Syntax = std.meta.Child(@FieldType(Input, "syntax"));
    pub const Native = std.meta.Child(@typeInfo(@FieldType(Input, "native")).optional.child);
    pub const Text = std.meta.Child(@FieldType(Native, "text"));
    pub const Expressions = std.meta.Child(@FieldType(Syntax, "expressions"));
    pub const Blocks = std.meta.Child(@FieldType(Syntax, "blocks"));
    pub const Node = Item(Expressions, "nodes");
    pub const Edge = Item(Expressions, "items");
    pub const Field = Item(Expressions, "fields");
    pub const Parameter = Item(Expressions, "parameters");
    pub const Part = Item(Expressions, "parts");
    pub const Arm = Item(Expressions, "arms");
    pub const Statement = Item(Blocks, "statements");
    pub const Block = Item(Blocks, "blocks");
    pub const BlockItem = Item(Blocks, "items");
    pub const Name = Item(Blocks, "names");
    pub const Case = Item(Blocks, "cases");
    pub const Import = Item(Syntax, "imports");
    pub const Declaration = Item(Syntax, "declarations");
    pub const Constant = Item(Syntax, "constants");
    pub const Contract = Item(Syntax, "contracts");
    pub const Span = std.meta.Child(@FieldType(Node, "span"));
    pub const Operator = @FieldType(Node, "operator");
    pub const empty_span: Span = .{ .start = 0, .end = 0 };
    pub const empty_types: std.meta.Child(@FieldType(Syntax, "types")) = .{ .nodes = &.{}, .fields = &.{}, .items = &.{} };

    fn Item(comptime Table: type, comptime field: []const u8) type {
        return std.meta.Child(std.meta.Child(@FieldType(Table, field)));
    }
};
