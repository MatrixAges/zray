const std = @import("std");
const zx = @import("zx");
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
