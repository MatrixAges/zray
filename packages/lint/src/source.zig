const std = @import("std");
const zx = @import("zx");
const spacing = @import("source/boundaries.zig");
const generated = @import("lint_source");
const Request = std.meta.Child(generated.Input);
const BorrowedRequest = @typeInfo(@TypeOf(generated.executeValue)).@"fn".param_types[1].?;
const BorrowedOutput = @typeInfo(@typeInfo(@TypeOf(generated.executeValue)).@"fn".return_type.?).error_union.payload;
const AbiSpan = std.meta.Child(std.meta.Elem(@FieldType(Request, "comments")));
const AbiImport = std.meta.Child(std.meta.Elem(@FieldType(Request, "imports")));
const AbiBoundary = std.meta.Elem(@FieldType(BorrowedRequest, "boundaries"));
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
        .comments = &.{},
        .imports = &.{},
        .declarations = &.{},
        .constants = &.{},
        .function_start = 0,
        .boundaries = &.{},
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

pub fn checkView(allocator: std.mem.Allocator, source: []const u8, comments: anytype, view: anytype, contracts: anytype, body: anytype) std.mem.Allocator.Error!?zx.Diagnostic {
    if (@import("root.zig").checkSourceStyle(source, view, contracts, body)) |issue| return issue;
    if (comptime @import("lint_options").seed) return null;

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const temporary = arena.allocator();
    const output = try execute(temporary, try prepareView(temporary, false, source, comments, view, body));

    if (!output.has_edits) return null;

    return .{
        .code = .spacing,
        .span = .{ .start = @intCast(output.first_start), .end = @intCast(output.first_end) },
        .message = "import order or blank lines do not match built-in rules; run zxc fmt",
    };
}

pub fn format(allocator: std.mem.Allocator, input: Input) std.mem.Allocator.Error![]u8 {
    return formatView(allocator, input.source, input.comments, Header.Native{ .program = input.program }, input.program.body);
}

pub fn formatView(allocator: std.mem.Allocator, source: []const u8, comments: anytype, view: anytype, body: anytype) std.mem.Allocator.Error![]u8 {
    if (comptime @import("lint_options").seed) return allocator.dupe(u8, source);

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const temporary = arena.allocator();
    const output = try execute(temporary, try prepareView(temporary, true, source, comments, view, body));

    return allocator.dupe(u8, output.formatted);
}

fn execute(temporary: std.mem.Allocator, request: BorrowedRequest) std.mem.Allocator.Error!BorrowedOutput {
    return generated.executeValue(temporary, request) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };
}

fn prepareView(temporary: std.mem.Allocator, apply: bool, source: []const u8, comments: anytype, view: anytype, body: anytype) std.mem.Allocator.Error!BorrowedRequest {
    const comment_spans = try temporary.alloc(AbiSpan, comments.len);

    for (comments, comment_spans) |position, *slot| {
        const span = Header.span(position);

        slot.* = .{ .start = span.start, .end = span.end };
    }

    const imports = try temporary.alloc(AbiImport, view.importCount());

    for (imports, 0..) |*slot, index| {
        const item = view.importAt(index);

        slot.* = .{
            .path = item.path,
            .type_only = item.kind == .type_only,
            .exported = item.exported,
            .start = item.span.start,
            .end = item.span.end,
        };
    }

    const declarations = try temporary.alloc(AbiSpan, view.declarationCount());

    for (declarations, 0..) |*slot, index| {
        const span = view.declarationAt(index).span;

        slot.* = .{ .start = span.start, .end = span.end };
    }

    const constants = try temporary.alloc(AbiSpan, view.constantCount());

    for (constants, 0..) |*slot, index| {
        const span = view.constantAt(index).span;

        slot.* = .{ .start = span.start, .end = span.end };
    }

    const boundaries = if (body) |value| try spacing.collectBody(temporary, source, value) else &.{};
    const rows = try temporary.alloc(AbiBoundary, boundaries.len);

    for (boundaries, rows) |boundary, *row| {
        row.* = .{
            .left = boundary.left,
            .right = boundary.right,
            .left_start = boundary.left_start,
            .right_end = boundary.right_end,
            .adjacent = boundary.adjacent,
            .same_kind = boundary.same_kind,
            .same_shape = boundary.same_shape,
        };
    }

    return .{
        .apply = apply,
        .source = source,
        .edits = null,
        .comments = try zx.columns.pointers(@FieldType(BorrowedRequest, "comments"), temporary, @as([]const AbiSpan, comment_spans)),
        .imports = try zx.columns.pointers(@FieldType(BorrowedRequest, "imports"), temporary, @as([]const AbiImport, imports)),
        .declarations = try zx.columns.pointers(@FieldType(BorrowedRequest, "declarations"), temporary, @as([]const AbiSpan, declarations)),
        .constants = try zx.columns.pointers(@FieldType(BorrowedRequest, "constants"), temporary, @as([]const AbiSpan, constants)),
        .function_start = view.functionStart(),
        .boundaries = rows,
    };
}
