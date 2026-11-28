const std = @import("std");
const zx = @import("zx");
const syntax = zx.syntax.borrow;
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

    const boundaries = if (body) |value| try collect(AbiBoundary, temporary, value) else &.{};

    return .{
        .apply = apply,
        .source = source,
        .edits = null,
        .comments = try zx.columns.pointers(@FieldType(BorrowedRequest, "comments"), temporary, @as([]const AbiSpan, comment_spans)),
        .imports = try zx.columns.pointers(@FieldType(BorrowedRequest, "imports"), temporary, @as([]const AbiImport, imports)),
        .declarations = try zx.columns.pointers(@FieldType(BorrowedRequest, "declarations"), temporary, @as([]const AbiSpan, declarations)),
        .constants = try zx.columns.pointers(@FieldType(BorrowedRequest, "constants"), temporary, @as([]const AbiSpan, constants)),
        .function_start = view.functionStart(),
        .boundaries = boundaries,
    };
}

pub const Boundary = struct {
    left: u64,
    right: u64,
    left_start: u64 = 0,
    right_end: u64 = 0,
    adjacent: bool = false,
    same_kind: bool = false,
    same_shape: bool = false,
};

pub fn collectBody(allocator: std.mem.Allocator, _: []const u8, body: anytype) std.mem.Allocator.Error![]const Boundary {
    return collect(Boundary, allocator, body);
}

fn collect(comptime Row: type, allocator: std.mem.Allocator, body: anytype) std.mem.Allocator.Error![]const Row {
    var collector: Collector(Row) = .{ .allocator = allocator };

    errdefer collector.result.deinit(allocator);

    try collector.block(body);

    return collector.result.toOwnedSlice(allocator);
}

fn Collector(comptime Row: type) type {
    return struct {
        allocator: std.mem.Allocator,
        result: std.ArrayList(Row) = .empty,
        fn block(self: *@This(), value: anytype) std.mem.Allocator.Error!void {
            for (0..value.statements.len) |index| {
                const statement = syntax.item(value.statements, index);

                if (index > 0) {
                    const previous = syntax.item(value.statements, index - 1);
                    const same_kind = std.meta.activeTag(previous.value) == std.meta.activeTag(statement.value);

                    try self.result.append(self.allocator, .{
                        .left = previous.span.end,
                        .right = statement.span.start,
                        .left_start = previous.span.start,
                        .right_end = statement.span.end,
                        .adjacent = true,
                        .same_kind = same_kind,
                        .same_shape = same_kind and sameStatement(previous, statement),
                    });
                }

                if (statement.value == .switch_stmt) {
                    for (0..statement.value.switch_stmt.cases.len) |case_index| try self.block(syntax.item(statement.value.switch_stmt.cases, case_index).body);
                }

                if (statement.value == .branch) {
                    try self.block(statement.value.branch.yes);
                    if (statement.value.branch.no) |no| try self.block(no);
                }
            }

            if (value.statements.len > 0) {
                try self.result.append(self.allocator, .{
                    .left = syntax.item(value.statements, 0).span.start,
                    .right = syntax.item(value.statements, value.statements.len - 1).span.end,
                    .left_start = value.span.start,
                    .right_end = value.span.end,
                    .adjacent = false,
                    .same_kind = false,
                    .same_shape = false,
                });
            }
        }
    };
}

fn sameStatement(left: anytype, right: @TypeOf(left)) bool {
    return switch (left.value) {
        .constant => |binding| sameType(binding.annotation, right.value.constant.annotation) and sameExpression(binding.value, right.value.constant.value),
        .destructure => |binding| sameExpression(binding.value, right.value.destructure.value),
        .store_set => |setter| sameExpression(setter.target, right.value.store_set.target) and sameExpression(setter.value, right.value.store_set.value),
        else => false,
    };
}

fn sameExpression(left: anytype, right: @TypeOf(left)) bool {
    if (atom(left) and atom(right)) return true;
    if (std.meta.activeTag(syntax.value(left)) != std.meta.activeTag(syntax.value(right))) return false;

    return switch (syntax.value(left)) {
        .field => |field| sameExpression(field.target, syntax.value(right).field.target),
        .index => |index| sameExpression(index.target, syntax.value(right).index.target) and sameExpression(index.index, syntax.value(right).index.index),
        .capture => |child| sameExpression(child, syntax.value(right).capture),
        .task => |child| sameExpression(child, syntax.value(right).task),
        .await_task => |child| sameExpression(child, syntax.value(right).await_task),
        .cancel_task => |child| sameExpression(child, syntax.value(right).cancel_task),
        .unary => |unary| sameExpression(unary.operand, syntax.value(right).unary.operand),
        .binary => |binary| sameExpression(binary.left, syntax.value(right).binary.left) and sameExpression(binary.right, syntax.value(right).binary.right),
        .call => |call| sameExpression(call.callee, syntax.value(right).call.callee) and sameType(call.type_argument, syntax.value(right).call.type_argument) and sameItems(call.arguments, syntax.value(right).call.arguments),
        .list => |items| sameItems(items, syntax.value(right).list),
        .lambda => |lambda| sameExpression(lambda.body, syntax.value(right).lambda.body),
        .conditional => |conditional| sameExpression(conditional.condition, syntax.value(right).conditional.condition) and sameExpression(conditional.yes, syntax.value(right).conditional.yes) and sameExpression(conditional.no, syntax.value(right).conditional.no),
        .object => |fields| blk: {
            if (fields.len != syntax.value(right).object.len) break :blk false;

            for (0..fields.len) |index| {
                const a = syntax.item(fields, index);
                const b = syntax.item(syntax.value(right).object, index);

                if (a.spread != b.spread or !sameExpression(a.value, b.value)) break :blk false;
            }

            break :blk true;
        },
        else => false,
    };
}

fn sameItems(left: anytype, right: @TypeOf(left)) bool {
    if (left.len != right.len) return false;

    for (0..left.len) |index| {
        const a = syntax.item(left, index);
        const b = syntax.item(right, index);

        if (!sameExpression(a, b)) return false;
    }

    return true;
}

fn atom(expression: anytype) bool {
    return switch (syntax.value(expression)) {
        .identifier, .number, .string, .boolean, .null_value => true,
        else => false,
    };
}

fn sameType(left: anytype, right: @TypeOf(left)) bool {
    const a = left orelse return right == null;
    const b = right orelse return false;

    if (syntax.typeKind(a) != syntax.typeKind(b)) return false;

    return switch (syntax.typeKind(a)) {
        .named => true,
        .optional, .list, .application => sameType(@as(@TypeOf(left), syntax.typeChild(a)), @as(@TypeOf(right), syntax.typeChild(b))),
        else => false,
    };
}

pub const readability = struct {
    const policy = @import("condition_policy");
    const seed = @import("lint_options").seed;

    pub fn condition(source: ?[]const u8, expression: anytype) bool {
        const text = source orelse return false;

        if (!expression.condition_list or expression.span.start >= text.len) return false;

        if (comptime !seed) {
            return run(.{ .mode = .Bullet, .terms = 0, .list = true, .steps = 0, .width = 0, .text = text[0 .. expression.span.start + 1], .nested = false }) != null;
        }

        if (text[expression.span.start] != '-') return false;

        const start = std.mem.lastIndexOfScalar(u8, text[0..expression.span.start], '\n');
        const prefix = text[if (start) |offset| offset + 1 else 0..expression.span.start];

        return std.mem.trim(u8, prefix, " \t\r").len == 0;
    }
    pub fn item(source: []const u8, expression: anytype, nested: bool) ?zx.Diagnostic {
        const text = source[expression.span.start..expression.span.end];
        const width = std.unicode.utf8CountCodepoints(text) catch text.len;
        const message = checkItem(expression.condition_terms, width, text, nested) orelse return null;

        return .{ .code = .style, .span = expression.span, .message = message };
    }
    pub fn pipeline(source: ?[]const u8, expression: anytype) ?zx.Diagnostic {
        var cursor = expression;
        var steps: u64 = 0;

        while (syntax.value(cursor) == .pipeline) {
            steps += 1;
            cursor = syntax.value(cursor).pipeline.input;
        }

        if (checkPipeline(steps, 0, "")) |message| return .{ .code = .style, .span = expression.span, .message = message };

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
        const width = std.unicode.utf8CountCodepoints(text) catch text.len;
        const message = checkPipeline(steps, width, text) orelse return null;

        return .{ .code = .style, .span = expression.span, .message = message };
    }
    pub fn ternary(source: ?[]const u8, expression: anytype) ?zx.Diagnostic {
        const value = syntax.value(expression).conditional;
        const text = if (source) |raw| raw[expression.span.start..expression.span.end] else "";
        const complex = !simple(value.condition) or !simple(value.yes) or !simple(value.no);
        const message = checkTernary(text, complex) orelse return null;

        return .{ .code = .style, .span = expression.span, .message = message };
    }
    fn simple(expression: anytype) bool {
        return switch (syntax.value(expression)) {
            .identifier, .number, .string, .boolean, .null_value => true,
            .field => |value| simple(value.target),
            .index => |value| simple(value.target) and simple(value.index),
            .unary => |value| simple(value.operand),
            .binary => |value| simple(value.left) and simple(value.right),
            .call => |value| result: {
                if (!simpleValue(value.callee)) break :result false;

                for (0..value.arguments.len) |index| {
                    const argument = syntax.item(value.arguments, index);

                    if (!simpleValue(argument)) break :result false;
                }

                break :result true;
            },
            else => false,
        };
    }

    fn simpleValue(expression: anytype) bool {
        return switch (syntax.value(expression)) {
            .identifier, .number, .string, .boolean, .null_value => true,
            .field => |value| simpleValue(value.target),
            .index => |value| simpleValue(value.target) and simpleValue(value.index),
            .unary => |value| simpleValue(value.operand),
            .binary => |value| simpleValue(value.left) and simpleValue(value.right),
            else => false,
        };
    }

    pub fn checkCondition(terms: u64, list: bool, branch: bool) bool {
        if (comptime seed) return policy.check(terms, list, branch);

        return run(.{ .mode = if (branch) .Branch else .Shortcut, .terms = terms, .list = list, .steps = 0, .width = 0, .text = "", .nested = false }) != null;
    }
    fn checkPipeline(steps: u64, width: u64, text: []const u8) ?[]const u8 {
        if (comptime seed) return policy.checkPipeline(steps, width, hasLineBreak(text));

        return run(.{ .mode = .Pipeline, .terms = 0, .list = false, .steps = steps, .width = width, .text = text, .nested = false });
    }
    fn checkItem(terms: u64, width: u64, text: []const u8, nested: bool) ?[]const u8 {
        if (comptime seed) return policy.checkItem(terms, width, hasLineBreak(text), nested);

        return run(.{ .mode = .Item, .terms = terms, .list = true, .steps = 0, .width = width, .text = text, .nested = nested });
    }
    fn checkTernary(text: []const u8, complex: bool) ?[]const u8 {
        if (comptime seed) return policy.checkTernary(hasLineBreak(text), complex);

        return run(.{ .mode = .Ternary, .terms = 0, .list = false, .steps = 0, .width = 0, .text = text, .nested = complex });
    }
    fn hasLineBreak(text: []const u8) bool {
        return std.mem.indexOfAny(u8, text, "\r\n") != null;
    }
    fn run(input: std.meta.Child(policy.Input)) ?[]const u8 {
        var memory = std.heap.FixedBufferAllocator.init(&.{});

        return policy.executeIn(memory.allocator(), &input) catch unreachable;
    }
};
