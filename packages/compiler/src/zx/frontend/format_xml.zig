const std = @import("std");
const zx = @import("zx");
const dsl = @import("dsl");
const lint = @import("lint");
const lex = @import("lexer").lex;
const indexed = @import("parser_options").generated_parser;
const adapter = @import("xml_adapter");
pub const Parsed = if (indexed) IndexedSyntax.Result else dsl.XmlResult;
const Node = if (indexed) IndexedSyntax.Node else lint.rx.NodeView;
pub const references = adapter.references;
pub const IndexedXml = struct { xml: dsl.XmlResult, references: ?*const references.Index = null };

pub fn parseXml(allocator: std.mem.Allocator, source: []const u8) std.mem.Allocator.Error!dsl.XmlResult {
    return (try parseDocument(allocator, source, false, false)).xml;
}

pub fn parseIndexedXml(allocator: std.mem.Allocator, source: []const u8) std.mem.Allocator.Error!IndexedXml {
    return parseDocument(allocator, source, true, false);
}

/// The caller keeps the immutable source bytes alive for the returned document.
pub fn parseBorrowedIndexedXml(allocator: std.mem.Allocator, source: []const u8) std.mem.Allocator.Error!IndexedXml {
    return parseDocument(allocator, source, true, true);
}

fn parseDocument(allocator: std.mem.Allocator, source: []const u8, comptime with_references: bool, comptime borrow_source: bool) std.mem.Allocator.Error!IndexedXml {
    if (comptime !indexed) return .{ .xml = try dsl.parseXmlWith(allocator, source, boundary) };

    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    var parsed = try IndexedSyntax.parseSyntax(allocator, source);

    defer parsed.deinit();

    if (parsed.value == .diagnostic) {
        var issue = parsed.value.diagnostic;
        issue.message = try arena.allocator().dupe(u8, issue.message);

        return .{ .xml = .{ .arena = arena, .source = "", .value = .{ .diagnostic = issue } } };
    }

    const text = if (borrow_source) source else try arena.allocator().dupe(u8, source);

    const document = try adapter.convert(
        .{
            .decode = @import("generated_xml_decode").executeValue,
            .publish = @import("generated_xml_publish_tree").executeValue,
            .scan = if (with_references) @import("generated_xml_references").executeValue else null,
            .references = @import("generated_xml_publish_references").executeValue,
        },
        arena.allocator(),
        parsed.arena.allocator(),
        text,
        parsed.value.document,
    );

    return .{ .xml = .{ .arena = arena, .source = text, .value = .{ .node = document.node } }, .references = document.references };
}

fn boundary(source: []const u8, start: usize) dsl.ExpressionBoundary {
    var reporter: zx.Reporter = .{};

    const end = @import("parser.zig").Template.interpolationEnd(source, start, &reporter, 0) catch {
        const issue = reporter.diagnostic.?;

        return .{ .failure = .{ .offset = issue.span.start, .message = issue.message } };
    };

    return .{ .end = end };
}

pub const Result = union(enum) { source: []u8, diagnostic: zx.Diagnostic };

pub fn formatText(allocator: std.mem.Allocator, source: []const u8) std.mem.Allocator.Error!Result {
    var parsed: ?Parsed = try parse(allocator, source, false);

    defer release(&parsed);

    if (parsed.?.value == .diagnostic) {
        const issue = parsed.?.value.diagnostic;
        const diagnostic = zx.Diagnostic{ .code = .syntax, .span = .{ .start = issue.location.offset, .end = issue.location.offset }, .message = issue.message };

        return .{ .diagnostic = try diagnostic.clone(allocator) };
    }

    return .{ .source = try formatWith(allocator, source, root(&parsed.?), &parsed) };
}

pub fn format(allocator: std.mem.Allocator, source: []const u8, node: dsl.ast.Node) std.mem.Allocator.Error![]u8 {
    var parsed: ?Parsed = null;

    return formatWith(allocator, source, lint.rx.NodeView{ .node = node }, &parsed);
}

pub fn schemaRoot(parsed: *const Parsed) if (indexed) Node else dsl.ast.Node {
    if (comptime indexed) return root(parsed);

    return parsed.value.node;
}

pub fn formatParsed(allocator: std.mem.Allocator, source: []const u8, parsed: *?Parsed) std.mem.Allocator.Error![]u8 {
    return formatWith(allocator, source, root(&parsed.*.?), parsed);
}

pub fn parse(allocator: std.mem.Allocator, source: []const u8, comptime schema: bool) std.mem.Allocator.Error!Parsed {
    if (comptime indexed) return IndexedSyntax.parse(allocator, source, schema);

    return dsl.parseXmlWith(allocator, source, boundary);
}

fn root(parsed: *const Parsed) Node {
    if (comptime indexed) return parsed.value.document.root();

    return .{ .node = parsed.value.node };
}

pub fn release(parsed: *?Parsed) void {
    if (parsed.*) |*value| value.deinit();

    parsed.* = null;
}

fn reparse(parsed: *?Parsed, allocator: std.mem.Allocator, source: []const u8) std.mem.Allocator.Error!void {
    release(parsed);

    parsed.* = try parse(allocator, source, false);

    std.debug.assert(parsed.*.?.value != .diagnostic);
}

fn formatWith(allocator: std.mem.Allocator, source: []const u8, node: anytype, parsed: *?Parsed) std.mem.Allocator.Error![]u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();
    defer release(parsed);

    const temporary = arena.allocator();
    var edits: std.ArrayList(lint.spacing.Edit) = .empty;
    const newline: []const u8 = if (std.mem.indexOf(u8, source, "\r\n") != null) "\r\n" else "\n";

    try attributes(temporary, source, node, 0, &edits, newline, null);
    if (edits.items.len == 0) return finish(allocator, temporary, source, node, parsed);

    const values = try lint.spacing.format(temporary, source, edits.items);

    try reparse(parsed, allocator, values);

    return finish(allocator, temporary, values, root(&parsed.*.?), parsed);
}

fn finish(allocator: std.mem.Allocator, temporary: std.mem.Allocator, source: []const u8, node: anytype, parsed: *?Parsed) std.mem.Allocator.Error![]u8 {
    const structured = try lint.rx.structureView(temporary, source, node);

    if (std.mem.eql(u8, source, structured)) return lint.rx.formatView(allocator, source, node);
    try reparse(parsed, allocator, structured);

    return lint.rx.formatView(allocator, structured, root(&parsed.*.?));
}

fn attributes(allocator: std.mem.Allocator, source: []const u8, node: anytype, level: usize, edits: *std.ArrayList(lint.spacing.Edit), newline: []const u8, previous: ?PreviousOutput) std.mem.Allocator.Error!void {
    for (0..node.attributeCount()) |index| {
        const attribute = node.attribute(index);

        if (!attribute.expression) continue;

        const raw = attribute.raw.?;

        if (previous) |output| {
            if (std.mem.eql(u8, node.name(), "Call") and std.mem.eql(u8, attribute.name, "in") and output.matches(raw)) {
                try edits.append(allocator, removeInput(source, attribute));

                continue;
            }
        }

        if (!lint.attribute_required(raw, level + 1, attribute.name.len + 2)) continue;

        var reporter: zx.Reporter = .{};

        const tokens = lex(allocator, raw, &reporter) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;

            continue;
        };

        if (tokens.tokens.len <= 2 and std.mem.indexOfScalar(u8, raw, '\n') == null) continue;

        var projection = try lint.layout.Projection.init(allocator, raw, tokens.tokens, tokens.comments);
        const type_attribute = std.mem.eql(u8, node.name(), "Args") or (std.mem.eql(u8, node.name(), "Field") and std.mem.eql(u8, attribute.name, "type"));

        if (!type_attribute and std.mem.indexOfScalar(u8, raw, '[') != null) {
            var parsed = try @import("parse_expression.zig").parse(allocator, raw, "");

            defer parsed.deinit();

            if (parsed.value == .parsed) @import("module_result.zig").Layout.expression(&projection, parsed.value.parsed.expression);
        }

        const structured = try lint.layout.formatAttribute(allocator, raw, &projection, level + 1, attribute.name.len + 2, newline);
        const text = std.mem.trimStart(u8, structured, " ");

        if (std.mem.eql(u8, raw, text)) continue;

        try edits.append(allocator, .{
            .span = .{ .start = attribute.value_offset, .end = attribute.value_offset + raw.len },
            .replacement = text,
        });
    }

    var children = node.children();
    var output = if (std.mem.eql(u8, node.name(), "Loop")) previous else null;
    const sequential = !std.mem.eql(u8, node.name(), "Parallel");

    while (children.next()) |child| {
        try attributes(allocator, source, child, level + 1, edits, newline, output);
        if (sequential) output = previousOutput(child);
    }
}

const Attribute = lint.rx.NodeView.Attribute;
const whitespace = " \t\r\n";

const PreviousOutput = struct {
    name: []const u8,
    prefix: []const u8,
    pub fn matches(self: PreviousOutput, expression: []const u8) bool {
        const text = std.mem.trim(u8, expression, whitespace);

        return std.mem.startsWith(u8, text, self.prefix) and std.mem.eql(u8, text[self.prefix.len..], self.name);
    }
};

fn previousOutput(node: anytype) ?PreviousOutput {
    if (std.mem.eql(u8, node.name(), "Loop")) {
        var children = node.children();
        const body = children.next() orelse return null;

        return call(body);
    }

    if (std.mem.eql(u8, node.name(), "Task")) {
        if (find(node, "out") == null) return null;

        const name = find(node, "name") orelse return null;

        return valid(name, "$ctx.task.");
    }

    return call(node);
}

fn call(node: anytype) ?PreviousOutput {
    if (!std.mem.eql(u8, node.name(), "Call")) return null;

    const function = find(node, "fn");
    const path = function orelse find(node, "module") orelse return null;
    const slash = std.mem.lastIndexOfAny(u8, path, "/\\");
    var name = path[if (slash) |index| index + 1 else 0..];

    for ([_][]const u8{ ".zx", ".rx", ".zig" }) |suffix| {
        if (!std.mem.endsWith(u8, name, suffix)) continue;

        name = name[0 .. name.len - suffix.len];

        break;
    }

    if (function != null) name = @import("../modules/project/target/host.zig").Paths.callMember(name) orelse name;

    return valid(name, "$ctx.");
}

fn valid(name: []const u8, prefix: []const u8) ?PreviousOutput {
    if (name.len == 0) return null;
    for (name) |character| if (!(std.ascii.isAlphanumeric(character) or character == '_')) return null;

    return .{ .name = name, .prefix = prefix };
}

fn find(node: anytype, name: []const u8) ?[]const u8 {
    for (0..node.attributeCount()) |index| {
        const attribute = node.attribute(index);

        if (std.mem.eql(u8, attribute.name, name)) return attribute.raw;
    }

    return null;
}

fn removeInput(source: []const u8, attribute: Attribute) lint.spacing.Edit {
    const prefix = std.mem.trimEnd(u8, source[0..attribute.offset], whitespace);

    return .{ .span = .{ .start = prefix.len, .end = attribute.value_offset + attribute.raw.?.len + 1 }, .replacement = "" };
}

pub const IndexedSyntax = struct {
    const ast = dsl.ast;
    const generated = @import("generated_xml");
    const SyntaxDocument = generated.Output;
    const layout = @import("generated_xml_links");
    const RawTree = @FieldType(std.meta.Child(SyntaxDocument), "tree");
    const Tree = if (@typeInfo(RawTree) == .pointer) std.meta.Child(RawTree) else RawTree;
    const Row = std.meta.Child(@FieldType(Tree, "nodes"));
    pub const Result = OwnedResult(Document);
    const SyntaxResult = OwnedResult(SyntaxDocument);

    fn OwnedResult(comptime Value: type) type {
        return struct {
            arena: std.heap.ArenaAllocator,
            value: union(enum) { document: Value, diagnostic: dsl.Diagnostic },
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
        pub fn root(self: *const Document) IndexedSyntax.Node {
            return .{ .document = self, .index = @intCast(self.syntax.control.result) };
        }
    };
    pub fn parse(allocator: std.mem.Allocator, source: []const u8, comptime schema: bool) std.mem.Allocator.Error!IndexedSyntax.Result {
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
        pub const Child = IndexedSyntax.Node;

        fn row(self: IndexedSyntax.Node) Row {
            return self.document.syntax.tree.nodes[self.index];
        }
        pub fn name(self: IndexedSyntax.Node) []const u8 {
            return slice(self.document.source, self.row().name);
        }
        pub fn location(self: IndexedSyntax.Node) ast.Location {
            return adapter.location(self.row().location);
        }
        pub fn attributeCount(self: IndexedSyntax.Node) usize {
            return @intCast(self.row().attribute_count);
        }
        pub fn schemaRows(self: IndexedSyntax.Node) struct { source: []const u8, decoded: []const u8, rows: @FieldType(Tree, "attributes") } {
            const item = self.row();
            const start: usize = @intCast(item.attribute_start);

            return .{
                .source = self.document.source,
                .decoded = self.document.decoded,
                .rows = self.document.syntax.tree.attributes[start..][0..@intCast(item.attribute_count)],
            };
        }

        pub fn attribute(self: IndexedSyntax.Node, index: usize) Attribute {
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

        pub fn schemaAttribute(self: IndexedSyntax.Node, index: usize) ast.Attribute {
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

        pub fn schemaChildren(self: IndexedSyntax.Node) struct {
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

        pub fn schemaNode(self: IndexedSyntax.Node, index: usize) IndexedSyntax.Node {
            return .{ .document = self.document, .index = index };
        }
        pub fn childCount(self: IndexedSyntax.Node) usize {
            return @intCast(self.row().child_count);
        }

        pub fn children(self: IndexedSyntax.Node) Children {
            return .{ .document = self.document, .head = self.document.first[self.index] };
        }
        pub fn whitespaceOnly(self: IndexedSyntax.Node) bool {
            return self.findText(true) == null;
        }

        pub fn unexpectedText(self: IndexedSyntax.Node) ?ast.Location {
            return self.findText(false);
        }
        fn findText(self: IndexedSyntax.Node, comptime any: bool) ?ast.Location {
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
        pub fn next(self: *Children) ?IndexedSyntax.Node {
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
};
