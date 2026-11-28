const std = @import("std");
const zx = @import("zx");
const dsl = @import("dsl");
const lint = @import("lint");
const lex = @import("lexer").lex;
const indexed = @import("parser_options").generated_parser;
pub const Parsed = if (indexed) @import("xml_view.zig").Result else dsl.XmlResult;
const Node = if (indexed) @import("xml_view.zig").Node else lint.rx.NodeView;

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
    if (comptime indexed) return @import("xml_view.zig").parse(allocator, source, schema);

    return @import("attribute.zig").parseXml(allocator, source);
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

            if (parsed.value == .parsed) @import("layout.zig").expression(&projection, parsed.value.parsed.expression);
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

    if (function != null) name = @import("../modules/module_path.zig").callMember(name) orelse name;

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
