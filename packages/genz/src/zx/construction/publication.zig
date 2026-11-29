const std = @import("std");
const zx = @import("zx");
const Lower = @import("../lower.zig");
const blocks = @import("../../node/blocks.zig");
const node = @import("../../node.zig");
const view = @import("../../node/view.zig");
const dense = @import("../../node/import_payloads.zig").Dense;
const payloads = @import("../../node/import_payloads.zig");
const plain = @import("../../node/import_payloads.zig").Plain;
const Ast = @import("execution_abi").layouts.@"zig:ast_rows";
const borrow = @import("../expressions/evaluate.zig").borrow;

pub const Writer = struct {
    sink: *Lower,
    positions: [6][]const u8,
    capture: ?Ast.AstCapture,
    pub fn init(lowering: *Lower) Writer {
        const nodes = lowering.builder.nodes;

        return .{
            .sink = lowering,
            .positions = .{
                std.mem.asBytes(&nodes.expressions.tags.items.len),
                std.mem.asBytes(&nodes.statements.tags.items.len),
                std.mem.asBytes(&nodes.field_columns.fields.name.values.items.len),
                std.mem.asBytes(&nodes.declaration_rows.tags.items.len),
                std.mem.asBytes(&nodes.arm_columns.fields.value.values.items.len),
                std.mem.asBytes(&lowering.serial),
            },
            .capture = if (lowering.capture) |capture| .{
                .name = capture.name,
                .label = capture.label,
                .failure = @backingInt(capture.failure),
            } else null,
        };
    }

    pub fn bind(self: *const Writer) Ast.AstWriter {
        return .{
            .sink = @ptrCast(self.sink),
            .positions = &self.positions,
            .capture = if (self.capture) |*capture| capture else null,
        };
    }
};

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

pub fn publishAstRows(writer: *const Ast.AstWriter, publication: *const Ast.AstPublication) Lower.Error![]const u8 {
    const self = borrow(writer.sink);
    var name: []const u8 = &.{};

    if (publication.span) |range| {
        try blocks.appendSpans(self.allocator, self.builder.nodes, range);
    } else if (publication.expression) |rows| {
        try appendExpressionRows(self, rows.source, rows.forms, rows.ownership, rows.details);
    } else if (publication.statement) |rows| {
        try appendStatementRows(self, rows.source, rows.variables, rows.ownership, rows.scopes);
    } else if (publication.field) |rows| {
        try appendAstFields(self, rows.source, rows.borrow_text);
    } else if (publication.declaration) |rows| {
        if (rows.module_constants) |source| {
            try appendRows(self, &self.builder.nodes.declaration_rows, source, .BorrowingText);
        } else {
            name = try publishAstDeclarations(self, rows.functions, rows.constants, rows.parameter_base, rows.replace_slot);
        }
    }

    if (publication.fresh_name) |fresh| {
        name = try self.allocator.dupe(u8, fresh.text);

        if (fresh.serial) |serial| self.serial = @intCast(serial);
    }

    if (publication.effects) |effects| applyEffects(self, effects.serial, effects.allocation != null);

    return name;
}

fn applyEffects(self: *Lower, serial: ?u64, allocation: bool) void {
    if (serial) |value| self.serial = @intCast(value);
    if (allocation) self.uses_allocator = true;
}

pub fn commitFragment(lowering: *Lower, state: anytype) Lower.Error!void {
    const append = state.append orelse unreachable;

    if (append.expressions) |rows| {
        const source = zx.columns.pointer(*const Ast.ExpressionRows, rows);

        try appendExpressionRows(lowering, source, null, .Owned, null);
    }

    if (append.statements) |rows| {
        const source = zx.columns.pointer(*const Ast.StatementRows, rows);

        try appendStatementRows(lowering, source, null, .Owned, null);
    }

    if (append.serial) |serial| applyEffects(lowering, serial, append.uses_allocator);
}

pub fn appendExpressionRows(self: *Lower, source: *const Ast.ExpressionRows, forms: ?*const Ast.ExpressionForms, mode: Ast.AstPayloadOwnership, details: ?*const Ast.ExpressionDetails) Lower.Error!void {
    const target = &self.builder.nodes.expressions;

    if (details) |extra| {
        if (extra.selection) |selection| {
            const joined = view.join(source.*, selection.columns.*);

            plain.appendArms(self.allocator, &self.builder.nodes.arm_columns, selection.arms) catch |err| return failure(err);

            if (forms) |values| {
                const composed = view.join(joined, values.*);

                return appendRows(self, target, &composed, mode);
            }

            return appendRows(self, target, &joined, mode);
        }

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

fn publishAstDeclarations(self: *Lower, functions: ?*const Ast.FunctionRows, constants: ?*const Ast.ConstantRows, parameter_base: ?u32, replace_slot: ?u64) Lower.Error![]const u8 {
    if (functions) |source| {
        if (parameter_base) |base| {
            try self.task_declarations.appendFunction(self.allocator, source, base);
        } else {
            try appendRows(self, &self.builder.nodes.declaration_rows, source, .BorrowingText);
        }

        return &.{};
    }

    const source = constants.?;

    if (replace_slot) |index| {
        return self.task_declarations.replaceConstant(self.allocator, @intCast(index), source);
    }

    const values = try self.task_declarations.appendConstants(self.allocator, source, false);

    return values[0];
}

pub fn publishPrototype(self: *Lower, result: anytype, comptime external: bool) Lower.Error!node.Function {
    if (!result.valid) return error.OutOfMemory;

    const values = view.join(result.expressions.*, result.forms.*);
    const expressions = view.join(values, result.extra.*);

    try appendRows(self, &self.builder.nodes.expressions, &expressions, .BorrowingText);

    return .{
        .name = if (external) try self.allocator.dupe(u8, result.name) else result.name,
        .parameters = @import("../../node/storage.zig").materializeFields(self.allocator, result.parameters) catch |err| return failure(err),
        .return_type = @fromBackingInt(result.return_type),
        .body = .{},
        .exported = if (external) false else result.exported,
        .inlined = if (external) false else result.inlined,
    };
}

pub fn appendAllocator(self: *Lower, with_io: bool) Lower.Error!node.ExpressionId {
    const entry = @import("generated_allocator_type");
    const Input = std.meta.Child(entry.Input);

    const bases: std.meta.Child(@FieldType(Input, "bases")) = .{
        .capture = null,
        .expression_base = @intCast(self.builder.nodes.expressions.tags.items.len),
        .statement_base = @intCast(self.builder.nodes.statements.tags.items.len),
        .field_base = @intCast(self.builder.nodes.field_columns.count()),
        .serial = self.serial,
    };

    const input: Input = .{
        .with_io = with_io,
        .bases = &bases,
        .declaration_base = @intCast(self.builder.nodes.declaration_rows.tags.items.len),
    };

    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const result = entry.executeIn(memory.allocator(), &input) catch |err| return failure(err);

    if (!result.valid) return error.OutOfMemory;

    const values = view.join(result.expressions.*, result.forms.*);
    const expressions = view.join(values, result.extra.*);

    try appendRows(self, &self.builder.nodes.expressions, &expressions, .BorrowingText);
    try appendRows(self, &self.builder.nodes.statements, result.statements, .BorrowingText);
    try appendRows(self, &self.builder.nodes.declaration_rows, result.declarations, .BorrowingText);
    try appendAstFields(self, zx.columns.pointer(*const Ast.FieldRows, result.fields), true);

    return @fromBackingInt(result.root);
}

fn appendAstFields(self: *Lower, source: *const Ast.FieldRows, borrow_text: bool) Lower.Error!void {
    const target = &self.builder.nodes.field_columns;

    if (borrow_text) {
        _ = plain.appendFields(self.allocator, target, source, true) catch |err| return failure(err);
    } else {
        _ = plain.appendFields(self.allocator, target, source, false) catch |err| return failure(err);
    }
}

pub fn appendStatementRows(self: *Lower, source: *const Ast.StatementRows, variables: ?*const Ast.StatementVariables, mode: Ast.AstPayloadOwnership, scopes: ?*const Ast.StatementScopeColumns) Lower.Error!void {
    if (mode == .Hoisted) {
        const joined = view.join(source.*, variables.?.*);

        return self.hoistReferences(&joined);
    }

    const target = &self.builder.nodes.statements;

    if (scopes) |range| {
        const joined = view.join(view.join(source.*, variables.?.*), .{
            .scope_start = range.starts,
            .scope_len = range.counts,
        });

        return appendRows(self, target, &joined, mode);
    }

    if (mode == .Selected or mode == .SelectedBorrowingText) {
        return switch (mode) {
            .Selected => appendSelected(self, target, source, variables, false),
            .SelectedBorrowingText => appendSelected(self, target, source, variables, true),
            else => unreachable,
        };
    }

    if (variables) |extra| {
        const joined = view.join(source.*, extra.*);

        return appendRows(self, target, &joined, mode);
    }

    return appendRows(self, target, source, mode);
}

fn appendSelected(self: *Lower, target: anytype, source: *const Ast.StatementRows, variables: ?*const Ast.StatementVariables, comptime borrow_text: bool) Lower.Error!void {
    if (variables) |extra| {
        const joined = view.join(source.*, extra.*);

        return payloads.append(self.allocator, target, &joined, .selected, true, borrow_text) catch |err| failure(err);
    }

    return payloads.append(self.allocator, target, source, .selected, true, borrow_text) catch |err| failure(err);
}

pub fn appendRows(self: *Lower, target: anytype, source: anytype, mode: Ast.AstPayloadOwnership) Lower.Error!void {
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

pub fn borrowExpressionColumns(comptime Target: type, self: *const Lower) Target {
    const rows = &self.builder.nodes.expressions;
    const conditional = &rows.payloads.conditional.fields;

    return .{
        .tags = view.slice(@FieldType(Target, "tags"), rows.tags.items),
        .offsets = rows.offsets.items,
        .tuple = view.slice(@FieldType(Target, "tuple"), rows.payloads.tuple.values.items),
        .conditional_condition = view.slice(@FieldType(Target, "conditional_condition"), conditional.condition.values.items),
        .conditional_yes = view.slice(@FieldType(Target, "conditional_yes"), conditional.yes.values.items),
        .conditional_no = view.slice(@FieldType(Target, "conditional_no"), conditional.no.values.items),
        .conditional_capture = view.slice(@FieldType(Target, "conditional_capture"), conditional.capture.values.items),
        .conditional_error_capture = view.slice(@FieldType(Target, "conditional_error_capture"), conditional.error_capture.values.items),
    };
}
