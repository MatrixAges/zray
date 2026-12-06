const std = @import("std");
const zx = @import("zx");
const view = @import("view.zig");
const rows = @import("import_payloads.zig").Dense;
const payloads = @import("import_payloads.zig");
const Storage = @import("storage.zig");
pub const Error = rows.Error;

/// All payloads must outlive the target; column descriptors receive owned storage.
pub fn appendBorrowed(allocator: std.mem.Allocator, target: *Storage, comptime Source: type, source: anytype) Error!void {
    const Module = Descriptor(Source);
    const expressions = expressionColumns(Module, source);
    const statements = statementColumns(Module, source);
    const declarations = declarationColumns(Module, source);

    return appendColumns(allocator, target, .{
        .expressions = expressions,
        .statements = statements,
        .declarations = declarations,
        .fields = if (@hasField(Module, "fields")) source.fields else {},
    });
}

/// Publishes already bound column views borrowing all payloads.
fn appendColumns(allocator: std.mem.Allocator, target: *Storage, source: anytype) Error!void {
    const entry = zx.facade.Operation(@import("generated_genz_emit_facade"), "NodeModuleCommit", "node_module_commit");
    const Input = @typeInfo(@TypeOf(entry.executeValue)).@"fn".param_types[1].?;
    const Rows = zx.facade.DerefField(Input, "expressions");
    const Field = zx.facade.DerefOptionalField(Input, "fields");
    const expressions = source.expressions;
    const statements = source.statements;
    const declarations = source.declarations;
    const has_fields = @TypeOf(source.fields) != void;
    var expression_binding: payloads.Binding(@TypeOf(&target.expressions), @TypeOf(expressions), .dense) = .{};
    var statement_binding: if (@TypeOf(statements) == void) void else payloads.Binding(@TypeOf(&target.statements), @TypeOf(statements), .dense) = if (@TypeOf(statements) == void) {} else .{};
    var declaration_binding: if (@TypeOf(declarations) == void) void else payloads.Binding(@TypeOf(&target.declaration_rows), @TypeOf(declarations), .dense) = if (@TypeOf(declarations) == void) {} else .{};
    var field_binding: payloads.Plain = .{};
    const field_columns = if (has_fields) payloads.Plain.bindFields(&target.field_columns, source.fields, true) else {};
    var field_lengths: [if (has_fields) field_columns.len else 0]?u64 = undefined;
    const expression_view = expression_binding.bind(Rows, &allocator, &target.expressions, &expressions, false, true);

    const statement_view = if (@TypeOf(statements) != void)
        statement_binding.bind(Rows, &allocator, &target.statements, &statements, false, true)

    else {};

    const declaration_view = if (@TypeOf(declarations) != void)
        declaration_binding.bind(Rows, &allocator, &target.declaration_rows, &declarations, false, true)

    else {};

    const field_view = if (has_fields)
        field_binding.bind(Field, &allocator, &field_columns, &field_lengths, source.fields.name.len, target.field_columns.count(), true)

    else {};

    const input: Input = .{
        .expressions = zx.facade.ref(@FieldType(Input, "expressions"), &expression_view),
        .statements = if (@TypeOf(statements) != void) zx.facade.ref(@FieldType(Input, "statements"), &statement_view) else null,
        .fields = if (has_fields) zx.facade.ref(@FieldType(Input, "fields"), &field_view) else null,
        .declarations = if (@TypeOf(declarations) != void) zx.facade.ref(@FieldType(Input, "declarations"), &declaration_view) else null,
    };

    var scratch_buf: [2048]u8 = undefined;
    var arena = zx.Arena.init(payloads.scratch_backing);

    defer arena.deinit();

    var fallback = std.heap.BufferFirstAllocator.init(&scratch_buf, arena.allocator());

    const result = entry.executeValue(fallback.allocator(), input) catch |err| {
        if (@TypeOf(declarations) != void) declaration_binding.rollback(&allocator);
        if (has_fields) field_binding.rollback(&allocator);
        if (@TypeOf(statements) != void) statement_binding.rollback(&allocator);

        expression_binding.rollback(&allocator);

        return payloads.failure(err);
    };

    payloads.appendHeaders(&target.expressions, expressions.tags, result.expressions);

    if (@TypeOf(statements) != void) payloads.appendHeaders(&target.statements, statements.tags, result.statements);
    if (@TypeOf(declarations) != void) payloads.appendHeaders(&target.declaration_rows, declarations.tags, result.declarations);

    return payloads.status(result.check);
}

fn expressionColumns(comptime Module: type, source: anytype) ExpressionView(Module) {
    if (@hasField(Module, "context")) {
        const Context = Descriptor(@FieldType(Module, "context"));
        const context = source.context;
        const expressions = zx.columns.view(Descriptor(@FieldType(Context, "expressions")), context.expressions);
        const forms = zx.columns.view(Descriptor(@FieldType(Context, "forms")), context.forms);

        return if (@hasField(Module, "extra")) view.join(view.join(expressions, forms), zx.columns.view(Descriptor(@FieldType(Module, "extra")), source.extra)) else view.join(expressions, forms);
    }

    return zx.columns.view(Descriptor(@FieldType(Module, "expressions")), source.expressions);
}

fn statementColumns(comptime Module: type, source: anytype) StatementView(Module) {
    if (!@hasField(Module, "statements")) return;

    const statements = zx.columns.view(Descriptor(@FieldType(Module, "statements")), source.statements);
    const commands = if (@hasField(Module, "variables")) view.join(statements, zx.columns.view(Descriptor(@FieldType(Module, "variables")), source.variables)) else statements;

    if (@hasField(Module, "statement_forms") or @hasField(Module, "loops")) {
        const name = if (@hasField(Module, "statement_forms")) "statement_forms" else "loops";
        const extra = zx.columns.view(Descriptor(@FieldType(Module, name)), @field(source, name));

        return view.join(commands, extra);
    }

    return commands;
}

fn declarationColumns(comptime Module: type, source: anytype) DeclarationView(Module) {
    if (!@hasField(Module, "declarations") and !@hasField(Module, "functions")) return;

    const name = if (@hasField(Module, "declarations")) "declarations" else "functions";

    return zx.columns.view(Descriptor(@FieldType(Module, name)), @field(source, name));
}

fn ExpressionView(comptime Module: type) type {
    if (!@hasField(Module, "context")) return Descriptor(@FieldType(Module, "expressions"));

    const Context = Descriptor(@FieldType(Module, "context"));
    const Expressions = Descriptor(@FieldType(Context, "expressions"));
    const Forms = Descriptor(@FieldType(Context, "forms"));
    const Columns = view.Joined(Expressions, Forms);

    return if (@hasField(Module, "extra")) view.Joined(Columns, Descriptor(@FieldType(Module, "extra"))) else Columns;
}

fn StatementView(comptime Module: type) type {
    if (!@hasField(Module, "statements")) return void;

    const Statements = Descriptor(@FieldType(Module, "statements"));
    const Commands = if (@hasField(Module, "variables")) view.Joined(Statements, Descriptor(@FieldType(Module, "variables"))) else Statements;

    if (@hasField(Module, "statement_forms") or @hasField(Module, "loops")) {
        const name = if (@hasField(Module, "statement_forms")) "statement_forms" else "loops";

        return view.Joined(Commands, Descriptor(@FieldType(Module, name)));
    }

    return Commands;
}

fn DeclarationView(comptime Module: type) type {
    if (@hasField(Module, "declarations")) return Descriptor(@FieldType(Module, "declarations"));
    if (@hasField(Module, "functions")) return Descriptor(@FieldType(Module, "functions"));

    return void;
}

fn Descriptor(comptime Value: type) type {
    if (@typeInfo(Value) == .pointer) return std.meta.Child(Value);
    if (@hasField(Value, "zx_origin")) return std.meta.Child(std.meta.Child(@FieldType(Value, "zx_origin")));

    return Value;
}
