const std = @import("std");
const zx = @import("zx");
const syntax = zx.syntax.borrow;
const generated = @import("lint_source");
const Request = std.meta.Child(generated.Input);
const BorrowedParam = @typeInfo(@TypeOf(generated.executeValue)).@"fn".param_types[1].?;
const BorrowedRequest = if (@typeInfo(BorrowedParam) == .pointer) std.meta.Child(BorrowedParam) else BorrowedParam;
const BorrowedOutput = @typeInfo(@typeInfo(@TypeOf(generated.executeValue)).@"fn".return_type.?).error_union.payload;
const EditRows = @typeInfo(@FieldType(Request, "edits")).optional.child;
const AbiEdit = std.meta.Child(std.meta.Elem(EditRows));

pub const Edit = struct {
    span: zx.Span,
    replacement: []const u8,
};

pub fn formatEdits(allocator: std.mem.Allocator, source: []const u8, edits: []const Edit) std.mem.Allocator.Error![]u8 {
    if (edits.len == 0) return allocator.dupe(u8, source);

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const temporary = arena.allocator();
    const values = try temporary.alloc(AbiEdit, edits.len);

    for (edits, values) |edit, *value| {
        value.* = .{ .start = edit.span.start, .end = edit.span.end, .replacement = edit.replacement };
    }

    const output = try execute(temporary, .{
        .apply = true,
        .edits = try zx.columns.pointers(EditRows, temporary, @as([]const AbiEdit, values)),
        .source = source,
        .header = null,
        .tree = null,
    });

    return std.mem.concat(allocator, u8, output.parts.?);
}

const Header = zx.syntax.header;
pub const formatting_required = "import order, blank lines or indentation require formatting";

pub const Input = struct {
    source: []const u8,
    comments: []const zx.Span,
    program: zx.ast.Program,
};

pub fn checkBarrel(view: anytype, has_store: bool) ?zx.Diagnostic {
    for (0..view.importCount()) |index| {
        const item = view.importAt(index);

        if (!item.exported) return barrelIssue(item.span);
    }

    if (view.declarationCount() != 0) return barrelIssue(view.declarationAt(0).span);
    if (view.constantCount() != 0) return barrelIssue(view.constantAt(0).span);

    if (view.hasBody()) {
        const start = view.functionStart();

        return barrelIssue(.{ .start = start, .end = start });
    }

    if (has_store) return barrelIssue(.{ .start = 0, .end = 0 });

    return null;
}

fn barrelIssue(span: zx.Span) zx.Diagnostic {
    return .{
        .code = .style,
        .span = span,
        .message = "index.zx may only re-export from other modules; move declarations to a named ZX file",
    };
}

pub fn check(allocator: std.mem.Allocator, input: Input) std.mem.Allocator.Error!?zx.Diagnostic {
    return checkView(allocator, input.source, input.comments, Header.Native{ .program = input.program }, input.program.contracts, input.program.body);
}

pub fn checkHeader(allocator: std.mem.Allocator, source: []const u8, comments: anytype, view: anytype) std.mem.Allocator.Error!?zx.Diagnostic {
    return checkView(allocator, source, comments, view, @as([]const zx.ast.Contract, &.{}), @as(?zx.ast.Block, null));
}

pub fn checkView(allocator: std.mem.Allocator, source: []const u8, _: anytype, view: anytype, contracts: anytype, body: anytype) std.mem.Allocator.Error!?zx.Diagnostic {
    if (comptime @import("lint_options").seed) return @import("root.zig").checkSourceStyle(source, view, contracts, body);

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const temporary = arena.allocator();
    const output = try execute(temporary, try prepareView(temporary, false, source, view, contracts, body));
    const message = output.message orelse return null;

    return .{
        .code = if (output.naming == true) .naming else if (output.style == true) .style else .spacing,
        .span = .{ .start = @intCast(output.first_start), .end = @intCast(output.first_end) },
        .message = message,
    };
}

pub fn format(allocator: std.mem.Allocator, input: Input) std.mem.Allocator.Error![]u8 {
    return formatView(allocator, input.source, input.comments, Header.Native{ .program = input.program }, input.program.body);
}

pub fn formatView(allocator: std.mem.Allocator, source: []const u8, _: anytype, view: anytype, body: anytype) std.mem.Allocator.Error![]u8 {
    if (comptime @import("lint_options").seed) return allocator.dupe(u8, source);

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const temporary = arena.allocator();
    const output = try execute(temporary, try prepareView(temporary, true, source, view, @as([]const zx.ast.Contract, &.{}), body));

    return allocator.dupe(u8, output.formatted);
}

fn execute(temporary: std.mem.Allocator, request: BorrowedRequest) std.mem.Allocator.Error!BorrowedOutput {
    return generated.executeValue(temporary, if (@typeInfo(BorrowedParam) == .pointer) &request else request) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };
}

fn prepareView(temporary: std.mem.Allocator, apply: bool, source: []const u8, view: anytype, contracts: anytype, body: anytype) std.mem.Allocator.Error!BorrowedRequest {
    const indexed = @TypeOf(view) != void and @hasField(@TypeOf(view), "storage");
    const HeaderField = @typeInfo(@FieldType(BorrowedRequest, "header")).optional.child;
    var tree: @FieldType(BorrowedRequest, "tree") = null;

    if (comptime indexed) {
        if (comptime @typeInfo(@TypeOf(body)).optional.child != zx.ast.Block) {
            if (body) |value| tree = try borrowedTree(temporary, value.statements.context, @intCast(value.index));
        }

        if (comptime @typeInfo(@TypeOf(contracts)) == .@"struct") {
            if (tree == null and contracts.len != 0) tree = try borrowedTree(temporary, contracts.context, null);
        }
    } else if (comptime @TypeOf(view) == void) {
        tree = try borrowedTree(temporary, body.context, @intCast(body.index));
    }

    return .{
        .apply = apply,
        .source = source,
        .edits = null,
        .header = if (comptime indexed) (if (comptime @typeInfo(HeaderField) == .pointer) zx.columns.pointer(HeaderField, view.storage) else zx.columns.view(HeaderField, view.storage.*)) else null,
        .tree = tree,
    };
}

pub fn checkIndexedExpression(text: []const u8, expression: anytype) ?zx.Diagnostic {
    return checkView(std.heap.page_allocator, text, {}, {}, {}, expression) catch @panic("out of memory checking expression style");
}

fn borrowedTree(allocator: std.mem.Allocator, context: anytype, root: ?u64) std.mem.Allocator.Error!@FieldType(BorrowedRequest, "tree") {
    const TreeField = @typeInfo(@FieldType(BorrowedRequest, "tree")).optional.child;
    const TreeValue = if (@typeInfo(TreeField) == .pointer) std.meta.Child(TreeField) else TreeField;

    const value = zx.columns.view(TreeValue, .{
        .root = root,
        .blocks = context.storage.blocks,
        .expressions = context.storage.expressions,
        .types = context.storage.types,
        .block_order = context.order.blocks,
        .statement_order = context.order.statements,
        .pattern_order = context.order.patterns,
        .expression_order = context.order.expressions,
        .edges = context.order.edges,
    });

    if (comptime @typeInfo(TreeField) != .pointer) return value;

    const result = try allocator.create(TreeValue);

    result.* = value;

    return result;
}

pub const readability = struct {
    const policy = @import("condition_policy");

    pub fn condition(source: ?[]const u8, expression: anytype) bool {
        const text = source orelse return false;

        if (!expression.condition_list or expression.span.start >= text.len) return false;
        if (text[expression.span.start] != '-') return false;

        const start = std.mem.lastIndexOfScalar(u8, text[0..expression.span.start], '\n');
        const prefix = text[if (start) |offset| offset + 1 else 0..expression.span.start];

        return std.mem.trim(u8, prefix, " \t\r").len == 0;
    }
    pub fn item(source: []const u8, expression: anytype, nested: bool) ?zx.Diagnostic {
        const text = source[expression.span.start..expression.span.end];
        const message = checkItem(expression.condition_terms, text, nested) orelse return null;

        return .{ .code = .style, .span = expression.span, .message = message };
    }
    pub fn pipeline(source: ?[]const u8, expression: anytype) ?zx.Diagnostic {
        var cursor = expression;
        var steps: u64 = 0;

        while (syntax.value(cursor) == .pipeline) {
            steps += 1;
            cursor = syntax.value(cursor).pipeline.input;
        }

        if (checkPipeline(steps, "")) |message| return .{ .code = .style, .span = expression.span, .message = message };

        const text = source orelse return null;

        cursor = expression;

        while (syntax.value(cursor) == .pipeline) {
            if (part(text, syntax.value(cursor).pipeline.stage, steps)) |issue| return issue;

            cursor = syntax.value(cursor).pipeline.input;
        }

        return part(text, cursor, steps);
    }
    fn part(source: []const u8, expression: anytype, steps: u64) ?zx.Diagnostic {
        const text = source[expression.span.start..expression.span.end];
        const message = checkPipeline(steps, text) orelse return null;

        return .{ .code = .style, .span = expression.span, .message = message };
    }
    pub fn ternary(source: ?[]const u8, expression: anytype) ?zx.Diagnostic {
        const value = syntax.value(expression).conditional;
        const text = if (source) |raw| raw[expression.span.start..expression.span.end] else "";
        const complex = !simple(value.condition, true) or !simple(value.yes, true) or !simple(value.no, true);
        const message = checkTernary(text, complex) orelse return null;

        return .{ .code = .style, .span = expression.span, .message = message };
    }
    fn simple(expression: anytype, allow_call: bool) bool {
        return switch (syntax.value(expression)) {
            .identifier, .number, .string, .boolean, .null_value => true,
            .field => |value| simple(value.target, allow_call),
            .index => |value| simple(value.target, allow_call) and simple(value.index, allow_call),
            .unary => |value| simple(value.operand, allow_call),
            .binary => |value| simple(value.left, allow_call) and simple(value.right, allow_call),
            .call => |value| result: {
                if (!allow_call or !simple(value.callee, false)) break :result false;

                for (0..value.arguments.len) |index| {
                    if (!simple(syntax.item(value.arguments, index), false)) break :result false;
                }

                break :result true;
            },
            else => false,
        };
    }

    pub fn conditionMessage(terms: u64, list: bool, branch: bool) ?[]const u8 {
        return if (!policy.check(terms, list, branch)) null else if (branch) "if conditions with more than two terms must use a separate condition binding" else "boolean expressions with more than three terms must use a condition list";
    }
    fn checkPipeline(steps: u64, text: []const u8) ?[]const u8 {
        return policy.checkPipeline(steps, std.unicode.utf8CountCodepoints(text) catch text.len, hasLineBreak(text));
    }
    fn checkItem(terms: u64, text: []const u8, nested: bool) ?[]const u8 {
        return policy.checkItem(terms, std.unicode.utf8CountCodepoints(text) catch text.len, hasLineBreak(text), nested);
    }
    fn checkTernary(text: []const u8, complex: bool) ?[]const u8 {
        return policy.checkTernary(hasLineBreak(text), complex);
    }
    fn hasLineBreak(text: []const u8) bool {
        return std.mem.indexOfAny(u8, text, "\r\n") != null;
    }
};
