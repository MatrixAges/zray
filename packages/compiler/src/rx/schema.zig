const std = @import("std");
const zx = @import("zx");
const dsl = @import("dsl");
pub const builders = dsl.schemaWith(Structure);

pub fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

pub fn label(comptime name: []const u8, comptime Attributes: type, comptime Children: type) type {
    return attributeSchema(builders.element(name, Attributes, Children), false);
}

pub fn attributeSchema(comptime Schema: type, comptime store_field: bool) type {
    return dsl.refine(Schema, struct {
        fn check(_: Schema.Data, node: anytype, _: anytype, reporter: *dsl.Reporter) dsl.Error!void {
            return validateAttributes(node, store_field, reporter);
        }
    }.check);
}

pub fn validateAttributes(input: anytype, comptime store_field: bool, reporter: *dsl.Reporter) dsl.Error!void {
    const node = dsl.ast.view(input);

    if (node.attributeCount() == 0) return;

    const rule = zx.facade.OperationWith(@import("generated_rx_facade"), "RxAttributeSchema", "rx_attribute_schema", .{ .wrap_out = true });
    const borrowed = AttributeRows.bind(node);
    const view = borrowed.wire(zx.facade.DerefOne(@FieldType(rule.ValueInput, "rows")), node);
    var bytes: [512]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&bytes);
    const finding = (rule.executeCanonical(scratch.allocator(), .{ .element = node.name(), .rows = ptrOrVal(@FieldType(rule.ValueInput, "rows"), &view), .store_field = store_field, .has_children = node.childCount() != 0 }) catch unreachable) orelse return;

    return reportFinding(node, finding, reporter);
}

pub fn reportFinding(target: anytype, finding: anytype, reporter: *dsl.Reporter) dsl.Error {
    if (finding.index) |index| {
        const item = target.schemaAttribute(@intCast(index));

        return reporter.fail(.{ .code = if (finding.invalid_kind) .invalid_attribute else .context, .location = item.value_location, .element = target.name(), .attribute = item.name, .message = finding.message });
    }

    if (finding.attribute) |key| return failAttribute(target, key, finding.message, reporter);

    return reporter.fail(.{ .code = .context, .location = target.location(), .element = target.name(), .message = finding.message });
}

fn findAttributeIndex(node: anytype, key: []const u8) ?u64 {
    const rule = zx.facade.OperationWith(@import("generated_rx_facade"), "RxFindAttribute", "rx_find_attribute", .{ .wrap_out = true });
    const borrowed = AttributeRows.bind(node);
    const rows = borrowed.wire(zx.facade.DerefOne(@FieldType(rule.ValueInput, "rows")), node);
    var bytes: [512]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&bytes);

    return rule.executeCanonical(scratch.allocator(), .{ .rows = ptrOrVal(@FieldType(rule.ValueInput, "rows"), &rows), .key = key }) catch unreachable;
}

pub fn findAttribute(node: ast.Node, key: []const u8) ?*const ast.Attribute {
    const index = findAttributeIndex(dsl.ast.view(node), key) orelse return null;

    return &node.attributes[@intCast(index)];
}

pub fn failAttribute(input: anytype, key: []const u8, message: []const u8, reporter: *dsl.Reporter) dsl.Error {
    const node = dsl.ast.view(input);
    const location = if (findAttributeIndex(node, key)) |index| node.schemaAttribute(@intCast(index)).value_location else node.location();

    return reporter.fail(.{ .code = .context, .location = location, .element = node.name(), .attribute = key, .message = message });
}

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
            .names = zx.columns.pointer(@typeInfo(@FieldType(Rows, "names")).optional.child, &self.names),
            .values = zx.columns.pointer(@typeInfo(@FieldType(Rows, "values")).optional.child, &self.values),
            .kinds = zx.columns.pointer(@typeInfo(@FieldType(Rows, "kinds")).optional.child, &self.kinds),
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
    const binding = zx.facade.Operation(@import("generated_rx_facade"), "RxBindAttributes", "rx_bind_attributes");
    const BindOutput = binding.ValueOutput;
    pub const supports = AttributeRows.supports;

    pub fn bind(node: anytype, fields: []const []const u8, required: []const u64, slots_arg: []u64) struct { issue: @FieldType(BindOutput, "issue"), row: usize } {
        if (node.attributeCount() == 0 and required.len == 0) return .{ .issue = .None, .row = 0 };

        const Input = binding.ValueInput;
        const Columns = zx.facade.DerefOne(@FieldType(Input, "rows"));
        const borrowed = AttributeRows.bind(node);
        const view = borrowed.wire(Columns, node);
        var arena = std.heap.ArenaAllocator.init(if (@import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator);

        defer arena.deinit();

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        const finding = binding.executeCanonical(scratch.allocator(), .{ .rows = ptrOrVal(@FieldType(Input, "rows"), &view), .fields = fields, .required = required }) catch unreachable;

        @memcpy(slots_arg, finding.slots);

        return .{ .issue = finding.issue, .row = @intCast(finding.row) };
    }
    pub fn select(name: []const u8, names: []const []const u8) ?usize {
        const row = execute(zx.facade.OperationWith(@import("generated_rx_facade"), "RxSchemaPosition", "rx_schema_position", .{ .wrap_out = true }), &.{ .name = name, .names = names }) orelse return null;

        return @intCast(row);
    }
    pub fn childCount(count: usize, min: usize, max: usize) ?usize {
        const row = execute(zx.facade.OperationWith(@import("generated_rx_facade"), "RxSchemaChildCount", "rx_schema_child_count", .{ .wrap_out = true }), &.{ .count = count, .min = min, .max = max }) orelse return null;

        return @intCast(row);
    }
    pub fn unexpectedText(node: anytype) ?ast.Location {
        if (comptime @TypeOf(node) != ast.View) return node.unexpectedText();

        const text = node.node.text;

        if (text.len == 0) return null;

        const values = zx.memory.borrowTextColumn("value", text);
        const rule = zx.facade.OperationWith(@import("generated_rx_facade"), "RxSchemaNativeText", "rx_schema_native_text", .{ .wrap_out = true });
        var buffer: [512]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const row = (rule.executeCanonical(scratch.allocator(), .{ .text = zx.columns.pointer(@FieldType(rule.ValueInput, "text"), &values), .count = text.len }) catch unreachable) orelse return null;

        return text[@intCast(row)].location;
    }
    fn execute(comptime Rule: type, input: *const Rule.ValueInput) Rule.ValueOutput {
        var buffer: [512]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        return zx.columns.invoke(Rule.executeCanonical, scratch.allocator(), input) catch unreachable;
    }
};

pub const Tree = struct {
    const layout = @import("root.zig").astLayout;

    pub fn invoke(comptime Rule: type, allocator: std.mem.Allocator, node: anytype, input: *Rule.ValueInput) std.mem.Allocator.Error!TreeResult(Rule) {
        const Input = Rule.ValueInput;
        const TreeInput = zx.facade.DerefOne(@FieldType(Input, "tree"));
        const LayoutOptChild = @typeInfo(@FieldType(TreeInput, "layout")).optional.child;
        const raw = @TypeOf(node) == ast.View;
        const view = if (comptime raw) {} else node.schemaChildren();
        const raw_layout = if (comptime raw) comptime layout(zx.facade.DerefOne(LayoutOptChild)) else {};

        const tree: TreeInput = if (comptime raw) .{
            .layout = ptrOrVal(LayoutOptChild, &raw_layout),
            .source = "",
            .decoded = "",
            .nodes = &.{},
            .attributes = &.{},
            .first = &.{},
            .next = &.{},
        } else .{
            .layout = null,
            .source = view.source,
            .decoded = view.decoded,
            .nodes = zx.columns.slice(@FieldType(TreeInput, "nodes"), view.nodes),
            .attributes = zx.columns.slice(@FieldType(TreeInput, "attributes"), view.attributes),
            .first = view.first,
            .next = view.next,
        };

        input.tree = ptrOrVal(@FieldType(Input, "tree"), &tree);

        const FirstInput = zx.facade.DerefOne(@FieldType(Input, "first"));

        const first: FirstInput = .{
            .rows = if (comptime raw) std.mem.sliceAsBytes(node.node.children) else &.{},
            .head = if (comptime raw) 0 else view.head,
        };

        input.first = ptrOrVal(@FieldType(Input, "first"), &first);
        input.count = node.childCount();

        const request: *const Input = input;

        return zx.columns.invoke(Rule.executeCanonical, allocator, request) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };
    }
    pub fn run(comptime Rule: type, allocator: std.mem.Allocator, node: anytype) std.mem.Allocator.Error!?Finding(Rule) {
        const Input = Rule.ValueInput;
        var buffer: [1024]u8 align(@alignOf(u64)) = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, allocator);
        var arena = std.heap.ArenaAllocator.init(scratch.allocator());

        defer arena.deinit();

        const temporary = arena.allocator();
        var input: Input = undefined;
        const result = (try invoke(Rule, temporary, node, &input)) orelse return null;

        return if (@typeInfo(@TypeOf(result)) == .pointer) result.* else result;
    }
    fn Finding(comptime Rule: type) type {
        const Present = @typeInfo(TreeResult(Rule)).optional.child;

        return zx.facade.DerefOne(Present);
    }
    fn TreeResult(comptime Rule: type) type {
        return Rule.ValueOutput;
    }

    pub fn at(node: anytype, found: anytype) @TypeOf(node) {
        if (comptime @TypeOf(node) == ast.View) {
            const row: *const ast.Node = @ptrCast(@alignCast(found.rows.ptr));

            return ast.view(row.*);
        }

        return node.schemaNode(@intCast(found.head - 1));
    }

    pub fn location(node: anytype, found: anytype) ast.Location {
        return at(node, found).location();
    }
};
