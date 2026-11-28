const std = @import("std");
const Lower = @import("../lower.zig");
const blocks = @import("../../node/blocks.zig");
const node = @import("../../node.zig");
const view = @import("../../node/view.zig");
const dense = @import("../../node/import_rows.zig");
const sparse = @import("../../node/import_selected.zig");
const fields = @import("../../node/import_fields.zig");
const Ast = @import("execution_abi").layouts.@"zig:ast_rows";
const borrow = @import("../expressions/evaluate.zig").borrow;

pub fn readAstOrigin(allocator: std.mem.Allocator, writer: *anyopaque) Lower.Error!*const Ast.AstOrigin {
    const self = borrow(writer);
    const origin = try allocator.create(Ast.AstOrigin);

    const snapshot_capture = if (self.capture) |capture| captured: {
        const result = try allocator.create(Ast.AstCapture);
        result.* = .{ .name = capture.name, .label = capture.label, .failure = @backingInt(capture.failure) };

        break :captured result;
    } else null;

    origin.* = snapshotWithCapture(Ast.AstOrigin, self, snapshot_capture);

    return origin;
}

pub inline fn snapshot(comptime Origin: type, self: *const Lower) Origin {
    const capture: @FieldType(Origin, "capture") = if (self.capture) |value| &.{
        .name = value.name,
        .label = value.label,
        .failure = @backingInt(value.failure),
    } else null;

    return snapshotWithCapture(Origin, self, capture);
}

inline fn snapshotWithCapture(comptime Origin: type, self: *const Lower, capture: @FieldType(Origin, "capture")) Origin {
    return .{
        .expression_base = @intCast(self.builder.nodes.expressions.tags.items.len),
        .statement_base = @intCast(self.builder.nodes.statements.tags.items.len),
        .field_base = @intCast(self.builder.nodes.field_columns.count()),
        .serial = self.serial,
        .capture = capture,
    };
}

pub fn appendExpressionRows(writer: *anyopaque, source: *const Ast.ExpressionRows, forms: ?*const Ast.ExpressionForms, mode: Ast.AstPayloadOwnership, details: ?*const Ast.ExpressionDetails) Lower.Error!void {
    const self = borrow(writer);
    const target = &self.builder.nodes.expressions;

    if (details) |extra| {
        if (extra.layouts) |columns| {
            const joined = view.join(source.*, columns.*);

            return appendRows(self, target, &joined, mode);
        }

        const joined = view.join(source.*, extra.extensions.?.*);

        if (forms) |values| {
            const composed = view.join(joined, values.*);

            return appendRows(self, target, &composed, mode);
        }

        return appendRows(self, target, &joined, mode);
    }

    if (forms) |extra| {
        const joined = view.join(source.*, extra.*);

        return appendRows(self, target, &joined, mode);
    }

    return appendRows(self, target, source, mode);
}

pub fn publishAuxiliaryConstant(writer: *anyopaque, source: *const Ast.ConstantRows, slot: ?u64) Lower.Error![]const u8 {
    const self = borrow(writer);

    if (slot) |index| {
        return self.task_declarations.replaceConstant(self.allocator, @intCast(index), source);
    }

    const values = try self.task_declarations.appendConstants(self.allocator, source, false);

    return values[0];
}

pub fn joinAstDeclarationRows(writer: *anyopaque, starts: []const u32, counts: []const u32) Lower.Error!u64 {
    const self = borrow(writer);
    const result = try blocks.joinDeclarations(self.allocator, self.builder.nodes, starts, counts);
    const packed_span: packed struct(u64) { count: u32, start: u32 } = .{ .count = result.len, .start = result.start };

    return @bitCast(packed_span);
}

pub fn astColumnCount(writer: *anyopaque, column: Ast.AstColumn) u64 {
    const self = borrow(writer);
    const nodes = self.builder.nodes;

    return switch (column) {
        .SelectionArms => nodes.arm_columns.count(),
        .Expressions => nodes.expressions.tags.items.len,
        .Statements => nodes.statements.tags.items.len,
        .Fields => nodes.field_columns.count(),
        .Declarations => nodes.declaration_rows.tags.items.len,
        .AuxiliaryDeclarations => self.task_declarations.count(),
    };
}

pub fn appendAstFields(writer: *anyopaque, source: *const Ast.FieldRows, borrow_text: bool) Lower.Error!void {
    const self = borrow(writer);
    const target = &self.builder.nodes.field_columns;

    if (borrow_text) {
        _ = fields.appendBorrowingText(self.allocator, target, source) catch |err| return failure(err);
    } else {
        fields.append(self.allocator, target, source) catch |err| return failure(err);
    }
}

pub fn collectAstStatements(writer: *anyopaque, starts: []const u32, counts: []const u32, parts: []const u64, last: u64, at_tail: bool) Lower.Error!u64 {
    const self = borrow(writer);

    return packSpan(try blocks.collectStatements(self.allocator, self.builder.nodes, starts, counts, parts, last, at_tail));
}

pub fn appendAstFunctions(writer: *anyopaque, source: *const Ast.FunctionRows, parameters: ?*const Ast.FieldRows) Lower.Error!void {
    const self = borrow(writer);

    if (parameters) |fields_source| return publishAuxiliaryFunction(self, source, fields_source);

    const target = &self.builder.nodes.declaration_rows;
    const Tag = std.meta.Child(@TypeOf(target.tags.items));
    var buffer: [8]Tag = undefined;
    var scratch: std.heap.BufferFirstAllocator = .init(std.mem.sliceAsBytes(&buffer), self.workspace);
    const allocator = scratch.allocator();
    const tags = try allocator.alloc(Tag, source.offsets.len);

    defer allocator.free(tags);
    @memset(tags, .Function);

    const joined = view.join(source.*, .{ .tags = @as([]const Tag, tags) });

    return appendRows(self, target, &joined, .BorrowingText);
}

pub fn appendStatementRows(writer: *anyopaque, source: *const Ast.StatementRows, variables: ?*const Ast.StatementVariables, mode: Ast.AstPayloadOwnership) Lower.Error!void {
    const self = borrow(writer);

    if (mode == .Hoisted) {
        const joined = view.join(source.*, variables.?.*);

        return self.hoistReferences(&joined);
    }

    const target = &self.builder.nodes.statements;

    if (mode == .Selected or mode == .SelectedBorrowingText) {
        if (variables) |extra| {
            const joined = view.join(source.*, extra.*);

            if (mode == .Selected) {
                sparse.append(self.allocator, target, &joined) catch |err| return failure(err);
            } else {
                sparse.appendBorrowingText(self.allocator, target, &joined) catch |err| return failure(err);
            }
        } else {
            if (mode == .Selected) {
                sparse.append(self.allocator, target, source) catch |err| return failure(err);
            } else {
                sparse.appendBorrowingText(self.allocator, target, source) catch |err| return failure(err);
            }
        }

        return;
    }

    if (variables) |extra| {
        const joined = view.join(source.*, extra.*);

        return appendRows(self, target, &joined, mode);
    }

    return appendRows(self, target, source, mode);
}

fn appendRows(self: *Lower, target: anytype, source: anytype, mode: Ast.AstPayloadOwnership) Lower.Error!void {
    const result = switch (mode) {
        .Owned => dense.append(self.allocator, target, source),
        .BorrowingText => dense.appendBorrowingText(self.allocator, target, source),
        .Borrowed => dense.appendBorrowed(self.allocator, target, source),
        .Selected, .SelectedBorrowingText, .Hoisted => unreachable,
    };

    return result catch |err| failure(err);
}

const Span = packed struct(u64) { count: u32, start: u32 };

pub fn packSpan(block: node.Block) u64 {
    return @bitCast(Span{ .start = block.start, .count = block.len });
}

pub fn unpackSpan(span: u64) node.Block {
    const decoded: Span = @bitCast(span);

    return .{ .start = decoded.start, .len = decoded.count };
}

fn publishAuxiliaryFunction(self: *Lower, functions: *const Ast.FunctionRows, parameters: *const Ast.FieldRows) Lower.Error!void {
    const Tag = std.meta.Child(@TypeOf(self.builder.nodes.declaration_rows.tags.items));
    const imported = fields.appendBorrowingText(self.allocator, &self.builder.nodes.field_columns, parameters) catch |err| return failure(err);
    const rows = view.join(functions.*, .{ .tags = @as([]const Tag, &.{.Function}) });

    try self.task_declarations.appendFunction(self.allocator, &rows, imported.start);
}

pub fn executeSpan(self: *Lower, comptime fragment: type, input: fragment.Input) Lower.Error!node.Block {
    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const encoded = fragment.executeIn(memory.allocator(), input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    return unpackSpan(encoded);
}

pub fn failure(err: anyerror) Lower.Error {
    return switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        error.InvalidAst => @panic("invalid AST fragment publication"),
        else => unreachable,
    };
}
