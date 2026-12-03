const std = @import("std");
const zx = @import("zx");
const dsl = @import("dsl");
const lint = @import("lint");
const adapter = @import("xml_adapter");
pub const Parsed = IndexedSyntax.Result;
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
            .decode = zx.facade.Operation(@import("generated_frontend_modules_facade"), "XmlDecode", "xml_decode").executeIn,
            .publish = zx.facade.Operation(@import("generated_frontend_modules_facade"), "XmlPublishTree", "xml_publish_tree").executeIn,
        },
        arena.allocator(),
        parsed.arena.allocator(),
        text,
        parsed.value.document.syntax,
        with_references,
    );

    return .{ .xml = .{ .arena = arena, .source = text, .value = .{ .node = document.node } }, .references = document.references };
}

fn templateEnd(source: []const u8, start: usize, reporter: *zx.Reporter, depth: usize) zx.Error!usize {
    if (depth > 256) return reporter.fail(.syntax, .{ .start = start, .end = start + 1 }, "template nesting exceeds 256 levels");

    var offset = start + 1;

    while (offset < source.len) {
        if (source[offset] == '`') return offset + 1;

        if (source[offset] == '\\') {
            if (offset + 1 < source.len and std.mem.indexOfScalar(u8, "\"\\nrt`$", source[offset + 1]) == null) return reporter.fail(.lexical, .{ .start = offset, .end = offset + 2 }, "unsupported template escape");

            offset += @min(@as(usize, 2), source.len - offset);
        } else if (std.mem.startsWith(u8, source[offset..], "${")) {
            offset = try interpolationEnd(source, offset + 2, reporter, depth + 1) + 1;
        } else offset += 1;
    }

    return reporter.fail(.lexical, .{ .start = start, .end = source.len }, "unterminated template string");
}

fn interpolationEnd(source: []const u8, start: usize, reporter: *zx.Reporter, depth: usize) zx.Error!usize {
    var braces: usize = 0;
    var offset = start;

    while (offset < source.len) {
        const byte = source[offset];

        if (byte == '}' and braces == 0) return offset;
        if (byte == '{') braces += 1;
        if (byte == '}') braces -= 1;

        if (byte == '`') {
            offset = try templateEnd(source, offset, reporter, depth + 1);

            continue;
        }

        if (byte == '"') {
            offset += 1;

            while (offset < source.len and source[offset] != '"') : (offset += 1) {
                if (source[offset] == '\\' and offset + 1 < source.len) offset += 1;
            }
        } else if (std.mem.startsWith(u8, source[offset..], "//")) {
            while (offset < source.len and source[offset] != '\n' and source[offset] != '\r') : (offset += 1) {}
        } else if (std.mem.startsWith(u8, source[offset..], "/*")) {
            const relative = std.mem.indexOf(u8, source[offset + 2 ..], "*/") orelse return reporter.fail(.lexical, .{ .start = offset, .end = source.len }, "unterminated comment in template");

            offset += relative + 3;
        }

        if (offset < source.len) offset += 1;
    }

    return reporter.fail(.lexical, .{ .start = start, .end = source.len }, "unterminated template interpolation");
}

fn boundary(source: []const u8, start: usize) dsl.ExpressionBoundary {
    var reporter: zx.Reporter = .{};

    const end = interpolationEnd(source, start, &reporter, 0) catch {
        const issue = reporter.diagnostic.?;

        return .{ .failure = .{ .offset = issue.span.start, .message = issue.message } };
    };

    return .{ .end = end };
}

pub const Result = union(enum) { source: []u8, diagnostic: zx.Diagnostic };

pub fn formatText(allocator: std.mem.Allocator, source: []const u8) std.mem.Allocator.Error!Result {
    return formatIndexedText(allocator, source, null);
}

fn formatIndexedText(allocator: std.mem.Allocator, source: []const u8, document: ?*const IndexedSyntax.Document) std.mem.Allocator.Error!Result {
    const Diagnostics = @import("parse.zig").Diagnostics;
    const rule = zx.facade.Operation(@import("generated_parser"), "XmlFormatText", "xml_format_text");
    const Input = std.meta.Child(rule.Input);
    var scratch = std.heap.ArenaAllocator.init(allocator);

    defer scratch.deinit();

    const output = rule.executeIn(scratch.allocator(), &.{
        .source = source,
        .prepared = zx.columns.view(@FieldType(Input, "prepared"), document),
    }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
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

pub fn format(allocator: std.mem.Allocator, source: []const u8, node: dsl.ast.Node) std.mem.Allocator.Error![]u8 {
    {
        switch (try formatText(allocator, source)) {
            .source => |text| return text,
            .diagnostic => |issue| issue.deinit(),
        }
    }

    var scratch = std.heap.ArenaAllocator.init(allocator);

    defer scratch.deinit();

    const structured = try lint.rx.structureView(scratch.allocator(), source, .{ .node = node });

    if (std.mem.eql(u8, source, structured)) return lint.rx.format(allocator, source, node);

    var document = try dsl.parseXmlWith(allocator, structured, boundary);

    defer document.deinit();

    return lint.rx.format(allocator, structured, document.value.node);
}

pub fn schemaRoot(parsed: *const Parsed) IndexedSyntax.Node {
    return .{ .document = parsed.value.document, .index = @intCast(parsed.value.document.syntax.control.result) };
}

pub fn formatParsed(allocator: std.mem.Allocator, source: []const u8, parsed: *?Parsed) std.mem.Allocator.Error![]u8 {
    const value = &parsed.*.?;

    defer release(parsed);

    if (value.formatted) |text| return allocator.dupe(u8, text);

    return (try formatIndexedText(allocator, source, value.value.document)).source;
}

pub fn parse(allocator: std.mem.Allocator, source: []const u8, comptime schema: bool) std.mem.Allocator.Error!Parsed {
    return IndexedSyntax.parse(allocator, source, schema);
}

pub fn release(parsed: *?Parsed) void {
    if (parsed.*) |*value| value.deinit();

    parsed.* = null;
}

pub const IndexedSyntax = struct {
    const ast = dsl.ast;
    const generated = zx.facade.Operation(@import("generated_parser"), "XmlDocument", "xml_document");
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
            const rule = zx.facade.Operation(@import("generated_parser"), "XmlAttribute", "xml_attribute");
            const document = self.document;
            const attribute = document.syntax.tree.attributes[@as(usize, @intCast(self.row().attribute_start)) + index];
            var buffer: [2048]u8 = undefined;
            var scratch = std.heap.FixedBufferAllocator.init(&buffer);

            const item = rule.executeIn(scratch.allocator(), &.{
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

            const rule = zx.facade.OperationWith(@import("generated_frontend_modules_facade"), "XmlSchemaText", "xml_schema_text", .{ .wrap_out = true });
            var buffer: [2048]u8 = undefined;
            var scratch = std.heap.FixedBufferAllocator.init(&buffer);

            const input: std.meta.Child(rule.Input) = .{
                .source = document.source,
                .decoded = document.decoded,
                .text = document.syntax.tree.text,
                .head = head,
                .any = false,
            };

            const row_index = @import("zx").columns.invoke(rule.executeIn, scratch.allocator(), &input) catch unreachable orelse return null;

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
