const std = @import("std");
const zx = @import("zx");
const ast = @import("rx_ast");
const adapter = @import("xml_adapter");
pub const Parsed = IndexedSyntax.Result;
pub const references = adapter.references;
pub const IndexedXml = struct { xml: ast.XmlResult, references: ?*const references.Index = null };

pub fn parseXml(allocator: std.mem.Allocator, source: []const u8) zx.HostError!ast.XmlResult {
    return (try parseDocument(allocator, allocator, source, false, false)).xml;
}

pub fn parseIndexedXml(allocator: std.mem.Allocator, source: []const u8) zx.HostError!IndexedXml {
    return parseDocument(allocator, allocator, source, true, false);
}

/// The caller keeps the immutable source bytes alive for the returned document.
pub fn parseBorrowedIndexedXml(allocator: std.mem.Allocator, source: []const u8) zx.HostError!IndexedXml {
    return parseDocument(allocator, allocator, source, true, true);
}

/// The document borrows source, but scratch can be reset as soon as this returns.
pub fn parseBorrowedIndexedXmlWithScratch(allocator: std.mem.Allocator, scratch: std.mem.Allocator, source: []const u8) zx.HostError!IndexedXml {
    return parseDocument(allocator, scratch, source, true, true);
}

fn parseDocument(allocator: std.mem.Allocator, scratch: std.mem.Allocator, source: []const u8, comptime with_references: bool, comptime borrow_source: bool) zx.HostError!IndexedXml {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    var parsed = try IndexedSyntax.parse(scratch, source, null);

    defer parsed.deinit();

    if (parsed.value == .diagnostic) {
        var issue = parsed.value.diagnostic;
        issue.message = try arena.allocator().dupe(u8, issue.message);

        return .{ .xml = .{ .arena = arena, .source = "", .value = .{ .diagnostic = issue } } };
    }

    const text = if (borrow_source) source else try arena.allocator().dupe(u8, source);

    const document = try adapter.convert(
        .{
            .decode = zx.facade.Operation(@import("generated_frontend_modules_facade"), "XmlDecode", "xml_decode").executeCanonical,
            .publish = zx.facade.Operation(@import("generated_frontend_modules_facade"), "XmlPublishTree", "xml_publish_tree").executeCanonical,
        },
        arena.allocator(),
        parsed.arena.allocator(),
        text,
        parsed.value.document.syntax,
        with_references,
    );

    return .{ .xml = .{ .arena = arena, .source = text, .value = .{ .node = document.node } }, .references = document.references };
}

pub const Result = union(enum) { source: []u8, diagnostic: zx.Diagnostic };

pub fn formatText(allocator: std.mem.Allocator, source: []const u8) zx.HostError!Result {
    return formatIndexedText(allocator, source, null);
}

fn formatIndexedText(allocator: std.mem.Allocator, source: []const u8, document: ?*const IndexedSyntax.Document) zx.HostError!Result {
    const Diagnostics = @import("parse.zig").Diagnostics;
    const rule = zx.facade.Operation(@import("generated_parser"), "XmlFormatText", "xml_format_text");
    const Input = rule.ValueInput;
    var scratch = std.heap.ArenaAllocator.init(allocator);

    defer scratch.deinit();

    const output = rule.executeCanonical(scratch.allocator(), .{
        .source = source,
        .prepared = zx.columns.view(@FieldType(Input, "prepared"), document),
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
        else => {
            if (document != null) unreachable;

            return .{ .diagnostic = .{
                .code = .syntax,
                .span = .{ .start = 0, .end = 0 },
                .message = try IndexedSyntax.failureMessage(allocator, err),
                .message_allocator = allocator,
            } };
        },
    };

    if (output.diagnostic) |issue| return .{ .diagnostic = try Diagnostics.borrow(issue).clone(allocator) };

    return .{ .source = try allocator.dupe(u8, output.source.?) };
}

pub fn schemaRoot(parsed: *const Parsed) IndexedSyntax.Node {
    return .{ .document = parsed.value.document, .index = @intCast(parsed.value.document.syntax.control.result) };
}

pub fn formatParsed(allocator: std.mem.Allocator, source: []const u8, parsed: *?Parsed) zx.HostError![]u8 {
    const value = &parsed.*.?;

    defer release(parsed);

    if (value.formatted) |text| return allocator.dupe(u8, text);

    return (try formatIndexedText(allocator, source, value.value.document)).source;
}

pub fn parse(allocator: std.mem.Allocator, source: []const u8, comptime schema: bool) zx.HostError!Parsed {
    return IndexedSyntax.parse(allocator, source, schema);
}

pub fn release(parsed: *?Parsed) void {
    if (parsed.*) |*value| value.deinit();

    parsed.* = null;
}

pub const IndexedSyntax = struct {
    const generated = zx.facade.Operation(@import("generated_parser"), "XmlDocument", "xml_document");
    const Output = generated.ValueOutput;
    const Document = @typeInfo(@FieldType(Output, "document")).optional.child;
    const Tree = @FieldType(@FieldType(Document, "syntax"), "tree");
    const Row = std.meta.Elem(@FieldType(Tree, "nodes"));

    pub const Result = struct {
        arena: std.heap.ArenaAllocator,
        value: union(enum) { document: *const Document, diagnostic: ast.Diagnostic },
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
            const rule = zx.facade.Operation(@import("generated_parser"), "XmlAttribute", "xml_attribute");
            const document = self.document;
            const attribute = document.syntax.tree.attributes[@as(usize, @intCast(self.row().attribute_start)) + index];
            var buffer: [2048]u8 = undefined;
            var scratch = std.heap.FixedBufferAllocator.init(&buffer);

            const item = rule.executeCanonical(scratch.allocator(), .{
                .source = document.source,
                .decoded = document.decoded,
                .row = zx.columns.pointer(@FieldType(rule.ValueInput, "row"), &attribute),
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
            text: @FieldType(Tree, "text"),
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
                .text = document.syntax.tree.text,
                .first = document.first,
                .next = document.next,
                .head = document.first[self.index],
            };
        }

        pub fn schemaTextLocation(self: IndexedSyntax.Node, index: usize) ast.Location {
            return adapter.location(self.document.syntax.tree.text[index].location);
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

            const rule = zx.facade.OperationWith(@import("generated_frontend_modules_facade"), "XmlSchemaText", "xml_schema_text", .{ .wrap_out = true });
            var buffer: [2048]u8 = undefined;
            var scratch = std.heap.FixedBufferAllocator.init(&buffer);

            const input: rule.ValueInput = .{
                .source = document.source,
                .decoded = document.decoded,
                .text = document.syntax.tree.text,
                .head = head,
                .any = false,
            };

            const row_index = @import("zx").columns.invoke(rule.executeCanonical, scratch.allocator(), &input) catch unreachable orelse return null;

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
    fn failureMessage(allocator: std.mem.Allocator, err: anyerror) std.mem.Allocator.Error![]const u8 {
        return std.fmt.allocPrint(allocator, "internal compiler error: generated XML parser failed with {s}", .{@errorName(err)});
    }
    pub fn parse(allocator: std.mem.Allocator, source: []const u8, schema: ?bool) zx.HostError!IndexedSyntax.Result {
        var arena = std.heap.ArenaAllocator.init(allocator);

        errdefer arena.deinit();

        const output = generated.executeCanonical(arena.allocator(), .{ .source = source, .schema = schema, .format = null, .prepared = null }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
            else => {
                const message = try failureMessage(arena.allocator(), err);

                return .{ .arena = arena, .value = .{ .diagnostic = .{
                    .code = .syntax,
                    .location = .{ .offset = 0, .line = 1, .column = 1 },
                    .element = "",
                    .message = message,
                } } };
            },
        };

        if (output.issue) |issue| return .{ .arena = arena, .value = .{ .diagnostic = .{
            .code = .syntax,
            .location = adapter.location(issue.location),
            .element = "",
            .message = issue.message,
        } } };

        const doc_ptr = try arena.allocator().create(Document);

        doc_ptr.* = output.document.?;

        return .{ .arena = arena, .value = .{ .document = doc_ptr }, .formatted = output.formatted };
    }
};
