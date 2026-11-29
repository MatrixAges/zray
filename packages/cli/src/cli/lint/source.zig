const std = @import("std");
const compiler = @import("compiler");
const lint = @import("lint");
const rx = @import("rx");
const zx = @import("zx");
const Compile = @import("../compilation/state.zig");
const layouts = @import("cli_abi").layouts.@"zig:lint_workflow_host";
const Issue = layouts.SourceIssue;
const columns = zx.columns;
const Error = std.mem.Allocator.Error;

pub fn check(context: Compile.Context, source: []const u8) !Compile.Status {
    var arena = std.heap.ArenaAllocator.init(context.allocator);

    defer arena.deinit();

    const path = context.options.input;

    const outcome = try @import("cli_source").lint_source.executeIn(arena.allocator(), &.{
        .input_path = path,
        .source = source,
        .maximum_lines = context.options.max_lines,
    });

    return report(context.stderr, path, outcome);
}

pub fn report(writer: *std.Io.Writer, path: []const u8, outcome: anytype) !Compile.Status {
    if (outcome.status == .Unformatted) try writer.print("{s}: {s}\n", .{ path, lint.source.formatting_required });
    if (outcome.diagnostic) |message| try writer.print("{s}: {s}", .{ path, message });
    if (outcome.issue) |issue| try writer.print("{s}:{d}:{d}: {s}: {s}\n", .{ path, issue.line, issue.column, issue.code, issue.message });

    return if (outcome.status == .Valid) .success else .failed;
}

fn issueRow(allocator: std.mem.Allocator, line: usize, column: usize, code: []const u8, message: []const u8) Error!*const Issue {
    const row = try allocator.create(Issue);

    row.* = .{ .line = line, .column = column, .code = code, .message = try allocator.dupe(u8, message) };

    return row;
}

pub fn parseLintRx(allocator: std.mem.Allocator, source: []const u8) Error!*const layouts.ParsedSource {
    var parsed = try rx.document.parse(allocator, source, true);

    errdefer parsed.deinit();

    const result = try allocator.create(layouts.ParsedSource);

    if (parsed.value == .diagnostic) {
        const issue = parsed.value.diagnostic;

        result.* = .{
            .document = null,
            .issue = try issueRow(allocator, issue.location.line, issue.location.column, @tagName(issue.code), issue.message),
        };

        parsed.deinit();

        return result;
    }

    const document = parsed.value.document;
    const tree = document.syntax.tree;
    const view = try allocator.create(layouts.XmlDocument);

    // Lint entries use a caller arena. The returned rows borrow its parser allocations.
    view.* = .{
        .source = document.source,
        .root = document.syntax.control.result,
        .nodes = columns.slice(@FieldType(layouts.XmlDocument, "nodes"), tree.nodes),
        .attributes = columns.slice(@FieldType(layouts.XmlDocument, "attributes"), tree.attributes),
        .text = columns.slice(@FieldType(layouts.XmlDocument, "text"), tree.text),
        .first = document.first,
        .next = document.next,
        .decoded = document.decoded,
    };

    result.* = .{ .document = view, .issue = null };

    return result;
}

const Document = @FieldType(@FieldType(rx.document.Parsed, "value"), "document");
const Syntax = std.meta.Child(@FieldType(Document, "syntax"));
const Tree = std.meta.Child(@FieldType(Syntax, "tree"));
const Control = std.meta.Child(@FieldType(Syntax, "control"));

const BorrowedDocument = struct {
    parsed: ?rx.document.Parsed = null,
    tree: Tree = undefined,
    control: Control = undefined,
    syntax: Syntax = undefined,
    fn bind(self: *BorrowedDocument, allocator: std.mem.Allocator, model: *const layouts.XmlDocument) void {
        self.tree = .{
            .nodes = columns.slice(@FieldType(Tree, "nodes"), model.nodes),
            .attributes = columns.slice(@FieldType(Tree, "attributes"), model.attributes),
            .text = columns.slice(@FieldType(Tree, "text"), model.text),
            .parts = &.{},
        };

        self.control = undefined;
        self.control.result = model.root;

        self.syntax = .{
            .source = model.source,
            .tree = &self.tree,
            .frames = &.{},
            .frame = undefined,
            .control = &self.control,
        };

        self.parsed = .{
            .arena = .init(allocator),
            .value = .{ .document = .{
                .source = model.source,
                .syntax = &self.syntax,
                .first = model.first,
                .next = model.next,
                .decoded = model.decoded,
            } },
        };
    }
};

pub fn validateLintRx(allocator: std.mem.Allocator, document: *const layouts.XmlDocument, path: []const u8) Error!?*const Issue {
    var borrowed: BorrowedDocument = .{};

    borrowed.bind(allocator, document);

    var checked = try rx.validateView(allocator, path, rx.document.schemaRoot(&borrowed.parsed.?));

    defer checked.deinit();

    if (checked.value != .diagnostic) return null;

    const issue = checked.value.diagnostic;

    return try issueRow(allocator, issue.location.line, issue.location.column, @tagName(issue.code), issue.message);
}

pub fn checkLintRxValues(allocator: std.mem.Allocator, document: *const layouts.XmlDocument, path: []const u8) Error!?*const Issue {
    var borrowed: BorrowedDocument = .{};

    borrowed.bind(allocator, document);

    const node = rx.document.schemaRoot(&borrowed.parsed.?);
    const diagnostic = (try @import("rx_analysis").expression.checkValues(allocator, node, path)) orelse return null;

    defer diagnostic.issue.deinit();

    return try issueRow(allocator, diagnostic.location.line, diagnostic.location.column, @tagName(diagnostic.issue.code), diagnostic.issue.message);
}

pub fn formatLintRx(allocator: std.mem.Allocator, document: *const layouts.XmlDocument) Error![]const u8 {
    var borrowed: BorrowedDocument = .{};

    borrowed.bind(allocator, document);

    return rx.document.formatParsed(allocator, document.source, &borrowed.parsed);
}

pub fn checkLintZx(allocator: std.mem.Allocator, source: []const u8, path: []const u8) Error!?*const Issue {
    const diagnostic = (try compiler.checkSource(allocator, source, path)) orelse return null;

    defer diagnostic.deinit();

    const location = zx.source.locate(source, diagnostic.span.start);

    return try issueRow(allocator, location.line, location.column, @tagName(diagnostic.code), diagnostic.message);
}

pub fn formatSource(allocator: std.mem.Allocator, source: []const u8, path: []const u8) Error!*const layouts.FormattedSource {
    const view = try allocator.create(layouts.FormattedSource);

    switch (try compiler.format(allocator, source, path)) {
        .diagnostic => |issue| {
            defer issue.deinit();

            const location = zx.source.locate(source, issue.span.start);

            view.* = .{ .source = "", .issue = try issueRow(allocator, location.line, location.column, @tagName(issue.code), issue.message) };
        },
        .source => |formatted| view.* = .{ .source = formatted, .issue = null },
    }

    return view;
}
