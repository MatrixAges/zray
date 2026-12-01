const std = @import("std");
const zx = @import("zx");
const dsl = @import("dsl");
const lint = @import("lint");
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

    var parsed = try IndexedSyntax.parse(allocator, source, null);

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
        },
        arena.allocator(),
        parsed.arena.allocator(),
        text,
        parsed.value.document.syntax,
        with_references,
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
    if (comptime indexed) {
        const Diagnostics = @import("parse.zig").Diagnostics;
        var scratch = std.heap.ArenaAllocator.init(allocator);

        defer scratch.deinit();

        const output = @import("generated_xml_format_text").executeIn(scratch.allocator(), source) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => return .{ .diagnostic = .{
                .code = .syntax,
                .span = .{ .start = 0, .end = 0 },
                .message = try IndexedSyntax.failureMessage(allocator, err),
                .message_allocator = allocator,
            } },
        };

        if (output.diagnostic) |issue| return .{ .diagnostic = try Diagnostics.borrow(issue).clone(allocator) };

        return .{ .source = try allocator.dupe(u8, output.source.?) };
    }

    var parsed: ?Parsed = try parse(allocator, source, false);

    defer release(&parsed);

    if (parsed.?.value == .diagnostic) {
        const issue = parsed.?.value.diagnostic;
        const diagnostic = zx.Diagnostic{ .code = .syntax, .span = .{ .start = issue.location.offset, .end = issue.location.offset }, .message = issue.message };

        return .{ .diagnostic = try diagnostic.clone(allocator) };
    }

    return .{ .source = try formatParsed(allocator, source, &parsed) };
}

pub fn format(allocator: std.mem.Allocator, source: []const u8, node: dsl.ast.Node) std.mem.Allocator.Error![]u8 {
    if (comptime indexed) {
        switch (try formatText(allocator, source)) {
            .source => |text| return text,
            .diagnostic => |issue| issue.deinit(),
        }
    }

    return formatSeed(allocator, source, .{ .node = node }, null);
}

pub fn schemaRoot(parsed: *const Parsed) if (indexed) Node else dsl.ast.Node {
    if (comptime indexed) return root(parsed);

    return parsed.value.node;
}

pub fn formatParsed(allocator: std.mem.Allocator, source: []const u8, parsed: *?Parsed) std.mem.Allocator.Error![]u8 {
    const value = &parsed.*.?;

    defer release(parsed);

    if (comptime indexed) {
        if (value.formatted) |text| return allocator.dupe(u8, text);

        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        const entry = IndexedSyntax.generated;
        const Input = std.meta.Child(entry.Input);
        const prepared = zx.columns.pointer(@typeInfo(@FieldType(Input, "prepared")).optional.child, value.value.document);
        const result = try IndexedSyntax.execute(arena.allocator(), &.{ .source = source, .schema = null, .format = null, .prepared = prepared });

        return allocator.dupe(u8, result.formatted.?);
    }

    return formatSeed(allocator, source, .{ .node = value.value.node }, parsed);
}

pub fn parse(allocator: std.mem.Allocator, source: []const u8, comptime schema: bool) std.mem.Allocator.Error!Parsed {
    if (comptime indexed) return IndexedSyntax.parse(allocator, source, schema);

    return dsl.parseXmlWith(allocator, source, boundary);
}

fn root(parsed: *const Parsed) Node {
    if (comptime indexed) return .{ .document = parsed.value.document, .index = @intCast(parsed.value.document.syntax.control.result) };

    return .{ .node = parsed.value.node };
}

pub fn release(parsed: *?Parsed) void {
    if (parsed.*) |*value| value.deinit();

    parsed.* = null;
}

fn formatSeed(allocator: std.mem.Allocator, source: []const u8, node: lint.rx.NodeView, parsed: ?*?Parsed) std.mem.Allocator.Error![]u8 {
    var scratch = std.heap.ArenaAllocator.init(allocator);

    defer scratch.deinit();

    const structured = try lint.rx.structureView(scratch.allocator(), source, node);

    if (std.mem.eql(u8, source, structured)) return lint.rx.formatView(allocator, source, node);
    if (parsed) |value| release(value);

    var document = try dsl.parseXmlWith(allocator, structured, boundary);

    defer document.deinit();

    return lint.rx.format(allocator, structured, document.value.node);
}

pub const IndexedSyntax = struct {
    const ast = dsl.ast;
    const generated = @import("generated_xml_document");
    const Output = std.meta.Child(generated.Output);
    const Document = std.meta.Child(std.meta.Child(@FieldType(Output, "document")));
    const Tree = std.meta.Child(@FieldType(std.meta.Child(@FieldType(Document, "syntax")), "tree"));
    const Row = std.meta.Child(@FieldType(Tree, "nodes"));

    pub const Result = struct {
        arena: std.heap.ArenaAllocator,
        value: union(enum) { document: *const Document, diagnostic: dsl.Diagnostic },
        formatted: ?[]const u8 = null,
        pub fn deinit(self: *@This()) void {
            self.arena.deinit();

            self.* = undefined;
        }
    };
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

        pub fn schemaAttribute(self: IndexedSyntax.Node, index: usize) ast.Attribute {
            const rule = @import("generated_xml_attribute");
            const document = self.document;
            const attribute = document.syntax.tree.attributes[@as(usize, @intCast(self.row().attribute_start)) + index];

            const item = rule.executeValue(.failing, &.{
                .source = document.source,
                .decoded = document.decoded,
                .row = zx.columns.pointer(@FieldType(std.meta.Child(rule.Input), "row"), attribute),
            }) catch unreachable;

            return .{
                .name = item.name,
                .kind = if (attribute.expression) .expression else .string,
                .value = item.value,
                .location = adapter.location(attribute.location),
                .value_location = adapter.location(attribute.value_location),
                .raw_value = item.raw_value,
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
        pub fn unexpectedText(self: IndexedSyntax.Node) ?ast.Location {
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
                .any = false,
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

    fn execute(allocator: std.mem.Allocator, input: generated.Input) std.mem.Allocator.Error!generated.Output {
        return generated.executeIn(allocator, input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => unreachable,
        };
    }
    fn failureMessage(allocator: std.mem.Allocator, err: anyerror) std.mem.Allocator.Error![]const u8 {
        return std.fmt.allocPrint(allocator, "internal compiler error: generated XML parser failed with {s}", .{@errorName(err)});
    }
    pub fn parse(allocator: std.mem.Allocator, source: []const u8, schema: ?bool) std.mem.Allocator.Error!IndexedSyntax.Result {
        var arena = std.heap.ArenaAllocator.init(allocator);

        errdefer arena.deinit();

        const output = generated.executeIn(arena.allocator(), &.{ .source = source, .schema = schema, .format = null, .prepared = null }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => {
                return .{ .arena = arena, .value = .{ .diagnostic = .{
                    .code = .syntax,
                    .location = .{ .offset = 0, .line = 1, .column = 1 },
                    .element = "",
                    .message = try failureMessage(arena.allocator(), err),
                } } };
            },
        };

        if (output.issue) |issue| return .{ .arena = arena, .value = .{ .diagnostic = .{
            .code = .syntax,
            .location = adapter.location(issue.location),
            .element = "",
            .message = issue.message,
        } } };

        return .{ .arena = arena, .value = .{ .document = output.document.? }, .formatted = output.formatted };
    }
};
