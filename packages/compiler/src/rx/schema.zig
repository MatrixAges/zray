const std = @import("std");
const zx = @import("zx");
const dsl = @import("dsl");

pub const builders = if (@import("rx_options").generated_rules)
    dsl.schemaWith(Structure)

else
    dsl;

const ast = dsl.ast;
const memory = zx.memory;

pub const AttributeRows = struct {
    const Self = @This();
    const Kind = @FieldType(ast.Attribute, "kind");

    names: memory.TextColumn,
    values: memory.TextColumn,
    kinds: memory.ReadColumn,
    comptime {
        std.debug.assert(@sizeOf(Kind) == @sizeOf(bool));
        std.debug.assert(@backingInt(Kind.string) == 0 and @backingInt(Kind.expression) == 1);
    }

    pub fn supports(comptime Node: type) bool {
        return Node == ast.View or @hasDecl(Node, "schemaRows");
    }

    pub inline fn bind(node: anytype) Self {
        if (comptime @TypeOf(node) != ast.View) return undefined;

        const attributes = node.node.attributes;

        return .{
            .names = memory.borrowTextColumn("name", attributes),
            .values = memory.borrowTextColumn("value", attributes),
            .kinds = memory.borrowReadColumn(Kind, "kind", attributes),
        };
    }

    pub inline fn wire(self: *const Self, comptime Rows: type, node: anytype) Rows {
        if (comptime @TypeOf(node) == ast.View) return .{
            .names = @ptrCast(&self.names),
            .values = @ptrCast(&self.values),
            .kinds = @ptrCast(&self.kinds),
            .source = "",
            .decoded = "",
            .indexed = &.{},
            .count = node.node.attributes.len,
        };

        const indexed = node.schemaRows();

        return .{
            .names = null,
            .values = null,
            .kinds = null,
            .source = indexed.source,
            .decoded = indexed.decoded,
            .indexed = zx.columns.slice(@FieldType(Rows, "indexed"), indexed.rows),
            .count = indexed.rows.len,
        };
    }
};

const Structure = struct {
    const binding = @import("generated_rx_bind_attributes");
    const BindOutput = @typeInfo(@TypeOf(binding.executeValue(undefined, undefined))).error_union.payload;
    pub const supports = AttributeRows.supports;

    pub fn bind(node: anytype, fields: []const []const u8, required: []const u64, slots_arg: []u64) struct { issue: @FieldType(BindOutput, "issue"), row: usize } {
        if (node.attributeCount() == 0 and required.len == 0) return .{ .issue = .None, .row = 0 };

        const Input = std.meta.Child(binding.Input);
        const Columns = std.meta.Child(@FieldType(Input, "rows"));
        const borrowed = AttributeRows.bind(node);
        const view = borrowed.wire(Columns, node);
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

        defer arena.deinit();

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        const finding = zx.columns.invoke(binding.executeValue, scratch.allocator(), &.{ .rows = &view, .fields = fields, .required = required }) catch unreachable;

        @memcpy(slots_arg, finding.slots);

        return .{ .issue = finding.issue, .row = @intCast(finding.row) };
    }
    pub fn select(name: []const u8, names: []const []const u8) ?usize {
        const row = execute(@import("generated_rx_schema_position"), &.{ .name = name, .names = names }) orelse return null;

        return @intCast(row);
    }
    pub fn childCount(count: usize, min: usize, max: usize) ?usize {
        const row = execute(@import("generated_rx_schema_child_count"), &.{ .count = count, .min = min, .max = max }) orelse return null;

        return @intCast(row);
    }
    pub fn unexpectedText(node: anytype) ?ast.Location {
        if (comptime @TypeOf(node) != ast.View) return node.unexpectedText();

        const text = node.node.text;

        if (text.len == 0) return null;

        const values = zx.memory.borrowTextColumn("value", text);
        const row = execute(@import("generated_rx_schema_native_text"), &.{ .text = @ptrCast(&values), .count = text.len }) orelse return null;

        return text[@intCast(row)].location;
    }

    fn execute(comptime Rule: type, input: *const std.meta.Child(Rule.Input)) @typeInfo(@TypeOf(Rule.executeValue(undefined, undefined))).error_union.payload {
        var empty = std.heap.FixedBufferAllocator.init(&.{});

        return zx.columns.invoke(Rule.executeValue, empty.allocator(), input) catch unreachable;
    }
};
