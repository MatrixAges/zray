const std = @import("std");
const ast = @import("dsl").ast;
const dsl = @import("dsl");
const lint = @import("lint");
const adapter = @import("xml_adapter");
const generated = @import("generated_xml");
const SyntaxDocument = generated.Output;
const layout = @import("generated_xml_links");
const Attribute = lint.rx.NodeView.Attribute;
const RawTree = @FieldType(std.meta.Child(SyntaxDocument), "tree");
const Tree = if (@typeInfo(RawTree) == .pointer) std.meta.Child(RawTree) else RawTree;
const Row = std.meta.Child(@FieldType(Tree, "nodes"));
pub const Result = OwnedResult(Document);
const SyntaxResult = OwnedResult(SyntaxDocument);

fn OwnedResult(comptime Parsed: type) type {
    return struct {
        arena: std.heap.ArenaAllocator,
        value: union(enum) { document: Parsed, diagnostic: dsl.Diagnostic },
        pub fn deinit(self: *@This()) void {
            self.arena.deinit();

            self.* = undefined;
        }
    };
}

const Document = struct {
    source: []const u8,
    syntax: SyntaxDocument,
    first: []const u64,
    next: []const u64,
    decoded: []const u8,
    pub fn root(self: *const Document) Node {
        return .{ .document = self, .index = @intCast(self.syntax.control.result) };
    }
};

pub fn parse(allocator: std.mem.Allocator, source: []const u8, comptime schema: bool) std.mem.Allocator.Error!Result {
    var parsed = try parseSyntax(allocator, source);

    errdefer parsed.deinit();

    if (parsed.value == .diagnostic) return .{ .arena = parsed.arena, .value = .{ .diagnostic = parsed.value.diagnostic } };

    const input = parsed.value.document;
    const temporary = parsed.arena.allocator();
    const execute = layout.executeValue;
    const Parameter = @typeInfo(@TypeOf(execute)).@"fn".param_types[1].?;
    const Input = if (@typeInfo(Parameter) == .pointer) std.meta.Child(Parameter) else Parameter;
    const args: Input = .{ .nodes = input.tree.nodes };

    const links = @import("zx").columns.invoke(execute, temporary, &args) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    const decoded: []const u8 = if (schema)
        try adapter.values.materialize(@import("generated_xml_decode").executeValue, temporary, source, input.tree.parts, input.control.decoded_length)

    else for (input.tree.text) |item| {
        if (item.value.decoded_start == item.value.decoded_end) continue;

        break try adapter.values.materialize(@import("generated_xml_decode").executeValue, temporary, source, input.tree.parts, input.control.decoded_length);
    } else &.{};

    return .{ .arena = parsed.arena, .value = .{ .document = .{ .source = source, .syntax = input, .first = links.first, .next = links.next, .decoded = decoded } } };
}

pub const Node = struct {
    document: *const Document,
    index: usize,
    pub const Child = Node;

    fn row(self: Node) Row {
        return self.document.syntax.tree.nodes[self.index];
    }
    pub fn name(self: Node) []const u8 {
        return slice(self.document.source, self.row().name);
    }

    pub fn location(self: Node) ast.Location {
        return adapter.location(self.row().location);
    }

    pub fn attributeCount(self: Node) usize {
        return @intCast(self.row().attribute_count);
    }
    pub fn schemaRows(self: Node) struct { source: []const u8, decoded: []const u8, rows: @FieldType(Tree, "attributes") } {
        const item = self.row();
        const start: usize = @intCast(item.attribute_start);

        return .{
            .source = self.document.source,
            .decoded = self.document.decoded,
            .rows = self.document.syntax.tree.attributes[start..][0..@intCast(item.attribute_count)],
        };
    }

    pub fn attribute(self: Node, index: usize) Attribute {
        const source = self.document.source;
        const start: usize = @intCast(self.row().attribute_start);
        const item = self.document.syntax.tree.attributes[start + index];

        return .{
            .name = slice(source, item.name),
            .offset = @intCast(item.location.offset),
            .value_offset = @intCast(item.value_location.offset),
            .raw = adapter.values.raw(source, item.value),
            .expression = item.expression,
        };
    }

    pub fn schemaAttribute(self: Node, index: usize) ast.Attribute {
        const source = self.document.source;
        const start: usize = @intCast(self.row().attribute_start);
        const item = self.document.syntax.tree.attributes[start + index];
        const raw = adapter.values.raw(source, item.value);

        return .{
            .name = slice(source, item.name),
            .kind = if (item.expression) .expression else .string,
            .value = adapter.values.select(raw, self.document.decoded, item.value),
            .location = adapter.location(item.location),
            .value_location = adapter.location(item.value_location),
            .raw_value = raw,
        };
    }

    pub fn schemaChildren(self: Node) struct {
        source: []const u8,
        decoded: []const u8,
        nodes: @FieldType(Tree, "nodes"),
        attributes: @FieldType(Tree, "attributes"),
        first: []const u64,
        next: []const u64,
        head: u64,
    } {
        const document = self.document;

        return .{
            .source = document.source,
            .decoded = document.decoded,
            .nodes = document.syntax.tree.nodes,
            .attributes = document.syntax.tree.attributes,
            .first = document.first,
            .next = document.next,
            .head = document.first[self.index],
        };
    }

    pub fn schemaNode(self: Node, index: usize) Node {
        return .{ .document = self.document, .index = index };
    }

    pub fn childCount(self: Node) usize {
        return @intCast(self.row().child_count);
    }

    pub fn children(self: Node) Children {
        return .{ .document = self.document, .head = self.document.first[self.index] };
    }

    pub fn whitespaceOnly(self: Node) bool {
        return self.findText(true) == null;
    }

    pub fn unexpectedText(self: Node) ?ast.Location {
        return self.findText(false);
    }
    fn findText(self: Node, comptime any: bool) ?ast.Location {
        const document = self.document;
        const head = self.row().text;

        if (head == 0) return null;

        const rule = @import("generated_xml_schema_text");
        var empty = std.heap.FixedBufferAllocator.init(&.{});

        const input: std.meta.Child(rule.Input) = .{
            .source = document.source,
            .decoded = document.decoded,
            .text = document.syntax.tree.text,
            .head = head,
            .any = any,
        };

        const row_index = @import("zx").columns.invoke(rule.executeValue, empty.allocator(), &input) catch unreachable orelse return null;

        return adapter.location(document.syntax.tree.text[@intCast(row_index)].location);
    }
};

const Children = struct {
    document: *const Document,
    head: u64,
    pub fn next(self: *Children) ?Node {
        if (self.head == 0) return null;

        const index: usize = @intCast(self.head - 1);
        self.head = self.document.next[index];

        return .{ .document = self.document, .index = index };
    }
};

fn slice(source: []const u8, span: anytype) []const u8 {
    return source[@intCast(span.start)..@intCast(span.end)];
}

pub fn parseSyntax(allocator: std.mem.Allocator, source: []const u8) std.mem.Allocator.Error!SyntaxResult {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const output = generated.execute(&arena, &.{ .source = source, .expressions = true }) catch |err| switch (err) {
        error.OutOfMemory, error.Overflow => return error.OutOfMemory,
        else => {
            const message = try std.fmt.allocPrint(arena.allocator(), "internal compiler error: generated XML parser failed with {s}", .{@errorName(err)});

            return .{ .arena = arena, .value = .{ .diagnostic = .{
                .code = .syntax,
                .location = .{ .offset = 0, .line = 1, .column = 1 },
                .element = "",
                .message = message,
            } } };
        },
    };

    if (output.control.message.len != 0) return .{ .arena = arena, .value = .{ .diagnostic = .{
        .code = .syntax,
        .location = adapter.location(output.control.issue),
        .element = "",
        .message = output.control.message,
    } } };

    return .{ .arena = arena, .value = .{ .document = output } };
}
