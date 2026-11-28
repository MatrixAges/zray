const std = @import("std");
const zx = @import("zx");
const dsl = @import("dsl");
const expression = @import("parse_expression.zig");
const adapter = @import("xml_adapter");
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

fn parseDocument(allocator: std.mem.Allocator, source: []const u8, comptime indexed: bool, comptime borrow_source: bool) std.mem.Allocator.Error!IndexedXml {
    if (!@import("parser_options").generated_parser) return .{ .xml = try dsl.parseXmlWith(allocator, source, boundary) };

    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    var parsed = try @import("format_xml.zig").IndexedSyntax.parseSyntax(allocator, source);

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
            .scan = if (indexed) @import("generated_xml_references").executeValue else null,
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

pub fn string(allocator: std.mem.Allocator, value: []const u8, file_name: []const u8) std.mem.Allocator.Error!expression.Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const temporary = arena.allocator();
    const node = try temporary.create(zx.ast.Expression);
    node.* = .{ .span = .{ .start = 0, .end = value.len }, .depth = 1, .value = .{ .string = try std.json.Stringify.valueAlloc(temporary, value, .{}) } };

    const owned_source = try temporary.dupe(u8, value);
    const owned_name = try temporary.dupe(u8, file_name);

    return .{ .arena = arena, .value = .{ .parsed = .{
        .source = owned_source,
        .file_name = owned_name,
        .lexed = .{ .tokens = &.{}, .comments = &.{} },
        .expression = node,
    } } };
}
