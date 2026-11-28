const std = @import("std");
const zx = @import("zx");
const model = Context.Abi;
const borrow = @import("../../../../ir/canonical/borrow.zig");
pub const Result = struct { syntax: *const model.Syntax, native: *const model.Native };

pub fn convert(comptime contents: enum { header, full }, allocator: std.mem.Allocator, program: zx.ast.Program) std.mem.Allocator.Error!Result {
    var context = Context{ .allocator = allocator, .types = .{ .allocator = allocator } };
    const body = if (program.body) |value| try context.block(if (contents == .full) value else .{ .span = value.span, .statements = &.{} }) else null;
    const source_imports = if (contents == .full) program.imports else &.{};
    const imports = try allocator.alloc(*const model.Import, source_imports.len);
    var import_spans: std.ArrayList(*const model.Span) = .empty;
    var import_sources: std.ArrayList(*const model.Span) = .empty;
    var import_names: std.ArrayList([]const u8) = .empty;

    for (source_imports, imports) |item, *value| {
        const first = import_names.items.len;

        for (item.names, 0..) |name, index| {
            const source = (if (item.source_names.len == 0) item.names else item.source_names)[index];

            try import_sources.append(allocator, try context.span(source.span));
            try import_spans.append(allocator, try context.span(name.span));
            try import_names.append(allocator, name.text);
        }

        value.* = try context.keep(model.Import, .{
            .exported = item.exported,
            .wildcard = item.wildcard,
            .kind = switch (item.kind) {
                .function => .Function,
                .enumeration => .Enumeration,
                .type_only => .TypeOnly,
            },
            .span = try context.span(item.span),
            .path = &model.empty_span,
            .first = first,
            .count = item.names.len,
        });
    }

    const source_contracts = if (contents == .full) program.contracts else &.{};
    const contracts = try allocator.alloc(*const model.Contract, source_contracts.len);

    for (source_contracts, contracts) |item, *value| value.* = try context.keep(model.Contract, .{
        .ensures = item.kind == .ensures,
        .predicate = try context.expression(item.predicate),
        .span = try context.span(item.span),
    });

    const roots = try allocator.alloc(struct { annotation: u64, value: u64 }, program.constants.len);

    for (program.constants, roots) |item, *root| {
        try context.constant_names.append(allocator, item.name.text);

        root.* = .{
            .annotation = try context.typeReference(item.annotation),
            .value = try context.expression(item.value),
        };
    }

    const tables = try context.finish(program.declarations, import_names.items, if (program.function_name) |name| name.text else null);
    const constants = try allocator.alloc(*const model.Constant, program.constants.len);

    for (program.constants, roots, constants) |item, root, *value| value.* = try context.keep(model.Constant, .{
        .name = try context.span(item.name.span),
        .span = try context.span(item.span),
        .annotation = root.annotation,
        .value = root.value,
        .types = &model.empty_types,
        .type_order = &.{},
        .expressions = tables.expressions,
        .blocks = tables.blocks,
    });

    const fields = .{
        .types = &model.empty_types,
        .type_order = &.{},
        .expressions = tables.expressions,
        .blocks = tables.blocks,
        .tokens = @as(@FieldType(model.Syntax, "tokens"), &.{}),
        .comments = @as(@FieldType(model.Syntax, "comments"), &.{}),
        .imports = imports,
        .import_names = import_spans.items,
        .import_sources = import_sources.items,
        .declarations = @as(@FieldType(model.Syntax, "declarations"), &.{}),
        .constants = constants,
        .members = @as(@FieldType(model.Syntax, "members"), &.{}),
        .contracts = contracts,
        .has_store = program.has_store,
        .function_start = program.function_start,
        .body = body,
        .diagnostic = null,
    };

    var syntax_value: model.Syntax = undefined;

    inline for (@typeInfo(model.Syntax).@"struct".field_names) |name| {
        @field(syntax_value, name) = if (comptime std.mem.eql(u8, name, "function_name"))
            if (program.function_name) |function| try context.span(function.span) else null
        else
            @field(fields, name);
    }

    const syntax = try context.keep(model.Syntax, syntax_value);

    return .{ .syntax = syntax, .native = tables.native };
}

const ExpressionInput = std.meta.Child(@import("generated_expression_analysis").Input);
const ExpressionSyntax = std.meta.Child(@FieldType(ExpressionInput, "syntax"));
pub const ExpressionResult = struct { syntax: *const ExpressionSyntax, native: @FieldType(ExpressionInput, "native") };

pub fn convertExpression(allocator: std.mem.Allocator, expression: *const zx.ast.Expression) std.mem.Allocator.Error!ExpressionResult {
    var context = Context{ .allocator = allocator, .types = .{ .allocator = allocator } };
    const result = try context.expression(expression);
    const tables = try context.finish(&.{}, &.{}, null);
    const syntax = try allocator.create(ExpressionSyntax);

    syntax.* = .{
        .types = borrow.pointer(@FieldType(ExpressionSyntax, "types"), &model.empty_types),
        .type_order = &.{},
        .expressions = borrow.pointer(@FieldType(ExpressionSyntax, "expressions"), tables.expressions),
        .blocks = borrow.pointer(@FieldType(ExpressionSyntax, "blocks"), tables.blocks),
        .tokens = &.{},
        .comments = &.{},
        .result = result,
        .diagnostic = null,
    };

    return .{ .syntax = syntax, .native = borrow.pointer(@typeInfo(@FieldType(ExpressionInput, "native")).optional.child, tables.native) };
}

const Context = struct {
    const NativeTypes = @import("../../../types/resolve.zig").NativeInput;
    const TypeModel = @import("../../../types/resolve.zig").Abi;
    const Self = @This();
    pub const Expression = struct { source: *const zx.ast.Expression, target: *model.Node, index: usize };
    pub const Body = struct { source: zx.ast.Block, target: *model.Block };
    pub const Pending = union(enum) { expression: Expression, block: Body };
    allocator: std.mem.Allocator,
    types: NativeTypes,
    pending: std.ArrayList(Pending) = .empty,
    references: std.AutoHashMapUnmanaged(*const zx.ast.Expression, u64) = .empty,
    nodes: std.ArrayList(*const model.Node) = .empty,
    items: std.ArrayList(*const model.Edge) = .empty,
    fields: std.ArrayList(*const model.Field) = .empty,
    parameters: std.ArrayList(*const model.Parameter) = .empty,
    parts: std.ArrayList(*const model.Part) = .empty,
    arms: std.ArrayList(*const model.Arm) = .empty,
    statements: std.ArrayList(*const model.Statement) = .empty,
    blocks: std.ArrayList(*const model.Block) = .empty,
    block_items: std.ArrayList(*const model.BlockItem) = .empty,
    names: std.ArrayList(*const model.Name) = .empty,
    cases: std.ArrayList(*const model.Case) = .empty,
    constant_names: std.ArrayList([]const u8) = .empty,
    expression_names: std.ArrayList([]const u8) = .empty,
    expression_values: std.ArrayList([]const u8) = .empty,
    field_names: std.ArrayList([]const u8) = .empty,
    parameter_names: std.ArrayList([]const u8) = .empty,
    template_values: std.ArrayList([]const u8) = .empty,
    statement_names: std.ArrayList([]const u8) = .empty,
    destructure_names: std.ArrayList([]const u8) = .empty,
    binding_keys: std.ArrayList([]const u8) = .empty,
    type_references: std.ArrayList(*const TypeModel.Reference) = .empty,
    pub fn expression(self: *Self, source: *const zx.ast.Expression) std.mem.Allocator.Error!u64 {
        if (self.references.get(source)) |index| return index;

        const index = self.nodes.items.len;
        const target = try self.allocator.create(model.Node);

        try self.references.put(self.allocator, source, index);
        try self.nodes.append(self.allocator, target);
        try self.expression_names.append(self.allocator, "");
        try self.expression_values.append(self.allocator, "");
        try self.pending.append(self.allocator, .{ .expression = .{ .source = source, .target = target, .index = index } });

        return index;
    }
    pub fn block(self: *Self, source: zx.ast.Block) std.mem.Allocator.Error!u64 {
        const index = self.blocks.items.len;
        const target = try self.allocator.create(model.Block);

        try self.blocks.append(self.allocator, target);
        try self.pending.append(self.allocator, .{ .block = .{ .source = source, .target = target } });

        return index;
    }
    pub fn typeReference(self: *Self, source: *const zx.ast.Type) std.mem.Allocator.Error!u64 {
        const value = try self.types.reference(source);
        const index = self.type_references.items.len;

        try self.type_references.append(self.allocator, value);

        return index;
    }
    pub fn span(self: *Self, source: zx.Span) std.mem.Allocator.Error!*const model.Span {
        return self.keep(model.Span, .{ .start = source.start, .end = source.end });
    }

    pub fn keep(self: *Self, comptime T: type, value: T) std.mem.Allocator.Error!*const T {
        const result = try self.allocator.create(T);

        result.* = value;

        return result;
    }

    pub const Finished = struct { expressions: *const model.Expressions, blocks: *const model.Blocks, native: *const model.Native };

    pub fn finish(context: *Self, declarations: []const zx.ast.Declaration, import_names: []const []const u8, function_name: ?[]const u8) std.mem.Allocator.Error!Finished {
        while (context.pending.pop()) |pending| switch (pending) {
            .expression => |value| try ExpressionRows.fill(context, value),
            .block => |value| try BlockRows.fill(context, value),
        };

        const types = try context.types.prepare(declarations, null);

        const text = try context.keep(model.Text, .{
            .constant_names = context.constant_names.items,
            .expression_names = context.expression_names.items,
            .expression_values = context.expression_values.items,
            .field_names = context.field_names.items,
            .parameter_names = context.parameter_names.items,
            .template_values = context.template_values.items,
            .statement_names = context.statement_names.items,
            .destructure_names = context.destructure_names.items,
            .binding_keys = context.binding_keys.items,
            .type_references = borrow.slice(@FieldType(model.Text, "type_references"), @as([]const *const TypeModel.Reference, context.type_references.items)),
        });

        const native_fields = .{
            .types = borrow.pointer(@FieldType(model.Native, "types"), types.source),
            .text = text,
            .import_names = import_names,
            .function_name = function_name,
        };

        var native_value: model.Native = undefined;

        inline for (@typeInfo(model.Native).@"struct".field_names) |name| @field(native_value, name) = @field(native_fields, name);

        const native = try context.keep(model.Native, native_value);

        const expressions = try context.keep(model.Expressions, .{
            .nodes = context.nodes.items,
            .items = context.items.items,
            .fields = context.fields.items,
            .parameters = context.parameters.items,
            .parts = context.parts.items,
            .arms = context.arms.items,
        });

        const blocks = try context.keep(model.Blocks, .{
            .statements = context.statements.items,
            .blocks = context.blocks.items,
            .items = context.block_items.items,
            .names = context.names.items,
            .cases = context.cases.items,
        });

        return .{ .expressions = expressions, .blocks = blocks, .native = native };
    }
    pub const Abi = struct {
        const Input = @import("../root.zig").Abi.Input;
        pub const Syntax = std.meta.Child(@FieldType(Input, "syntax"));
        pub const Native = std.meta.Child(@typeInfo(@FieldType(Input, "native")).optional.child);
        pub const Text = std.meta.Child(@FieldType(Native, "text"));
        pub const Expressions = std.meta.Child(@FieldType(Syntax, "expressions"));
        pub const Blocks = std.meta.Child(@FieldType(Syntax, "blocks"));
        pub const Node = Item(Expressions, "nodes");
        pub const Edge = Item(Expressions, "items");
        pub const Field = Item(Expressions, "fields");
        pub const Parameter = Item(Expressions, "parameters");
        pub const Part = Item(Expressions, "parts");
        pub const Arm = Item(Expressions, "arms");
        pub const Statement = Item(Blocks, "statements");
        pub const Block = Item(Blocks, "blocks");
        pub const BlockItem = Item(Blocks, "items");
        pub const Name = Item(Blocks, "names");
        pub const Case = Item(Blocks, "cases");
        pub const Import = Item(Syntax, "imports");
        pub const Declaration = Item(Syntax, "declarations");
        pub const Constant = Item(Syntax, "constants");
        pub const Contract = Item(Syntax, "contracts");
        pub const Span = std.meta.Child(@FieldType(Node, "span"));
        pub const Operator = @FieldType(Node, "operator");
        pub const empty_span: Span = .{ .start = 0, .end = 0 };
        pub const empty_types: std.meta.Child(@FieldType(Syntax, "types")) = .{ .nodes = &.{}, .fields = &.{}, .items = &.{} };

        fn Item(comptime Table: type, comptime field: []const u8) type {
            return std.meta.Child(std.meta.Child(@FieldType(Table, field)));
        }
    };
    const ExpressionRows = struct {
        const operator = @import("../../../../frontend/module_result.zig").IndexedSyntax.BinaryOperator;

        pub fn fill(context: *Context, pending: Context.Expression) std.mem.Allocator.Error!void {
            const source = pending.source;

            var node: model.Node = .{
                .kind = .Null,
                .condition_list = source.condition_list,
                .condition_terms = source.condition_terms,
                .span = try context.span(source.span),
                .depth = source.depth,
                .name = &model.empty_span,
                .flag = false,
                .operator = .None,
                .first = 0,
                .second = 0,
                .third = 0,
                .head = 0,
                .count = 0,
                .type_argument = 0,
            };

            switch (source.value) {
                .number, .string => |value| {
                    node.kind = if (source.value == .number) .Number else .String;
                    context.expression_values.items[pending.index] = value;
                },
                .boolean => |value| {
                    node.kind = .Boolean;
                    node.flag = value;
                },
                .null_value => {},
                .identifier => |name| {
                    node.kind = .Identifier;
                    node.name = try context.span(name.span);
                    context.expression_names.items[pending.index] = name.text;
                },
                .field => |value| {
                    node.kind = .Field;
                    node.first = try context.expression(value.target);
                    node.name = try context.span(value.name.span);
                    context.expression_names.items[pending.index] = value.name.text;
                },
                .index => |value| {
                    node.kind = .Index;
                    node.first = try context.expression(value.target);
                    node.second = try context.expression(value.index);
                },
                .capture, .task, .await_task, .cancel_task => |value| {
                    node.kind = switch (source.value) {
                        .capture => .Capture,
                        .task => .Async,
                        .await_task => .Await,
                        .cancel_task => .Cancel,
                        else => unreachable,
                    };

                    node.first = try context.expression(value);
                },
                .list => |values| {
                    node.kind = .List;
                    node.head = try arguments(context, values);
                    node.count = values.len;
                },
                .call => |value| {
                    node.kind = .Call;
                    node.first = try context.expression(value.callee);
                    node.head = try arguments(context, value.arguments);
                    node.count = value.arguments.len;
                    node.type_argument = if (value.type_argument) |argument| try context.typeReference(argument) + 1 else 0;
                },
                .lambda => |value| {
                    node.kind = .Lambda;
                    node.first = try context.expression(value.body);
                    node.head = try parameters(context, value.parameters);
                    node.count = value.parameters.len;
                },
                .state_block => |value| {
                    node.kind = .StateBlock;
                    node.first = try context.block(value);
                },
                .template => |values| {
                    node.kind = .Template;
                    node.head = try parts(context, values, source.span);
                    node.count = values.len;
                },
                .unary => |value| {
                    node.kind = .Unary;
                    node.first = try context.expression(value.operand);
                    node.flag = value.operator == .negate;
                },
                .binary => |value| {
                    node.kind = .Binary;
                    node.operator = operator.fromNative(model.Operator, value.operator);
                    node.first = try context.expression(value.left);
                    node.second = try context.expression(value.right);
                },
                .pipeline => |value| {
                    node.kind = .Pipeline;
                    node.first = try context.expression(value.input);
                    node.second = try context.expression(value.stage);
                },
                .conditional => |value| {
                    node.kind = .Conditional;
                    node.first = try context.expression(value.condition);
                    node.second = try context.expression(value.yes);
                    node.third = try context.expression(value.no);
                },
                .match_expr => |value| {
                    node.kind = .Match;
                    node.first = if (value.subject) |subject| try context.expression(subject) + 1 else 0;
                    node.second = try context.expression(value.fallback);
                    node.head = try arms(context, value.arms);
                    node.count = value.arms.len;
                },
                .object => |values| {
                    node.kind = .Object;
                    node.head = try fields(context, values);
                    node.count = values.len;
                },
            }

            pending.target.* = node;
        }
        fn arguments(context: *Context, values: []const *const zx.ast.Expression) std.mem.Allocator.Error!u64 {
            var head: u64 = 0;

            for (values) |value| {
                const index = try context.expression(value);

                try context.items.append(context.allocator, try context.keep(model.Edge, .{ .value = index, .previous = head }));

                head = context.items.items.len;
            }

            return head;
        }
        fn parameters(context: *Context, values: []const zx.ast.Name) std.mem.Allocator.Error!u64 {
            var head: u64 = 0;

            for (values) |value| {
                try context.parameters.append(context.allocator, try context.keep(model.Parameter, .{ .name = try context.span(value.span), .previous = head }));
                try context.parameter_names.append(context.allocator, value.text);

                head = context.parameters.items.len;
            }

            return head;
        }
        fn fields(context: *Context, values: []const zx.ast.Field) std.mem.Allocator.Error!u64 {
            var head: u64 = 0;

            for (values) |value| {
                try context.fields.append(context.allocator, try context.keep(model.Field, .{
                    .name = try context.span(value.name.span),
                    .value = try context.expression(value.value),
                    .spread = value.spread,
                    .previous = head,
                }));

                try context.field_names.append(context.allocator, value.name.text);

                head = context.fields.items.len;
            }

            return head;
        }
        fn parts(context: *Context, values: []const zx.ast.TemplatePart, source_span: zx.Span) std.mem.Allocator.Error!u64 {
            var head: u64 = 0;

            for (values) |value| {
                const child = value == .expression;

                try context.parts.append(context.allocator, try context.keep(model.Part, .{
                    .span = try context.span(if (child) value.expression.span else source_span),
                    .value = if (child) try context.expression(value.expression) else 0,
                    .expression = child,
                    .previous = head,
                }));

                try context.template_values.append(context.allocator, if (child) "" else value.text);

                head = context.parts.items.len;
            }

            return head;
        }
        fn arms(context: *Context, values: []const zx.ast.MatchArm) std.mem.Allocator.Error!u64 {
            var head: u64 = 0;

            for (values) |value| {
                try context.arms.append(context.allocator, try context.keep(model.Arm, .{
                    .condition = try context.expression(value.condition),
                    .result = try context.expression(value.result),
                    .previous = head,
                }));

                head = context.arms.items.len;
            }

            return head;
        }
    };
    const BlockRows = struct {
        const operator = @import("../../../../frontend/module_result.zig").IndexedSyntax.BinaryOperator;

        pub fn fill(context: *Context, pending: Context.Body) std.mem.Allocator.Error!void {
            var head: u64 = 0;

            for (pending.source.statements) |value| {
                const index = try statement(context, value);

                try context.block_items.append(context.allocator, try context.keep(model.BlockItem, .{ .value = index, .previous = head }));

                head = context.block_items.items.len;
            }

            pending.target.* = .{ .span = try context.span(pending.source.span), .head = head, .count = pending.source.statements.len };
        }
        fn statement(context: *Context, source: zx.ast.Statement) std.mem.Allocator.Error!u64 {
            const index = context.statements.items.len;
            var name: []const u8 = "";

            var node: model.Statement = .{
                .kind = .Result,
                .span = try context.span(source.span),
                .name = &model.empty_span,
                .annotation = 0,
                .first = 0,
                .second = 0,
                .third = 0,
                .head = 0,
                .count = 0,
                .operator = .None,
            };

            switch (source.value) {
                .evaluate => |value| {
                    node.kind = .Evaluate;
                    node.first = try context.expression(value);
                },
                .state_update => |value| {
                    node.kind = .StateUpdate;
                    node.first = try context.expression(value.target);
                    node.second = try context.expression(value.value);
                    node.operator = if (value.operator) |op| operator.fromNative(model.Operator, op) else .None;
                },
                .constant => |value| {
                    node.kind = .Constant;
                    node.name = try context.span(value.name.span);
                    node.annotation = if (value.annotation) |annotation| try context.typeReference(annotation) + 1 else 0;
                    node.first = try context.expression(value.value);
                    name = value.name.text;
                },
                .destructure => |value| {
                    node.kind = .Destructure;
                    node.first = try context.expression(value.value);
                    node.count = value.names.len;

                    if (value.pattern) |pattern| {
                        const id = try appendPattern(context, pattern, 0, null);
                        const root = context.names.items[@intCast(id)];
                        node.second = id + 1;
                        node.head = root.head;
                        node.count = root.count;
                    } else for (value.names) |binding| {
                        try context.names.append(context.allocator, try context.keep(model.Name, .{
                            .span = try context.span(binding.span),
                            .previous = node.head,
                            .kind = .Name,
                            .key = &model.empty_span,
                            .head = 0,
                            .count = 0,
                        }));

                        try context.destructure_names.append(context.allocator, binding.text);
                        try context.binding_keys.append(context.allocator, "");

                        node.head = context.names.items.len;
                    }
                },
                .branch => |value| {
                    node.kind = .Branch;
                    node.first = try context.expression(value.condition);
                    node.second = try context.block(value.yes);
                    node.third = if (value.no) |alternative| try context.block(alternative) + 1 else 0;
                },
                .switch_stmt => |value| {
                    node.kind = .Switch;
                    node.first = try context.expression(value.subject);
                    node.count = value.cases.len;

                    for (value.cases) |item| {
                        try context.cases.append(context.allocator, try context.keep(model.Case, .{
                            .span = try context.span(item.span),
                            .value = if (item.value) |child| try context.expression(child) + 1 else 0,
                            .body = try context.block(item.body),
                            .previous = node.head,
                        }));

                        node.head = context.cases.items.len;
                    }
                },
                .store_set => |value| {
                    node.kind = .StoreSet;
                    node.first = try context.expression(value.target);
                    node.second = try context.expression(value.value);
                },
                .result => |value| node.first = if (value) |child| try context.expression(child) + 1 else 0,
            }

            try context.statements.append(context.allocator, try context.keep(model.Statement, node));
            try context.statement_names.append(context.allocator, name);

            return index;
        }
        fn appendPattern(context: *Context, source: *const zx.ast.BindingPattern, previous: u64, key: ?zx.ast.Name) std.mem.Allocator.Error!u64 {
            var head: u64 = 0;
            var count: u64 = 0;
            var name: []const u8 = "";

            const kind: @FieldType(model.Name, "kind") = switch (source.value) {
                .name => |binding| value: {
                    name = binding.text;

                    break :value .Name;
                },
                .object => |fields| value: {
                    for (fields) |field| {
                        head = try appendPattern(context, field.pattern, head, field.key) + 1;
                        count += 1;
                    }

                    break :value .Object;
                },
                .sequence => |items| value: {
                    for (items) |item| {
                        if (item) |child| {
                            head = try appendPattern(context, child, head, null) + 1;
                        } else {
                            try context.names.append(context.allocator, try context.keep(model.Name, .{
                                .span = try context.span(source.span),
                                .previous = head,
                                .kind = .Hole,
                                .key = &model.empty_span,
                                .head = 0,
                                .count = 0,
                            }));

                            try context.destructure_names.append(context.allocator, "_");
                            try context.binding_keys.append(context.allocator, "");

                            head = context.names.items.len;
                        }

                        count += 1;
                    }

                    break :value .Sequence;
                },
            };

            const index = context.names.items.len;

            try context.names.append(context.allocator, try context.keep(model.Name, .{
                .span = try context.span(source.span),
                .previous = previous,
                .kind = kind,
                .key = if (key) |field| try context.span(field.span) else &model.empty_span,
                .head = head,
                .count = count,
            }));

            try context.destructure_names.append(context.allocator, name);
            try context.binding_keys.append(context.allocator, if (key) |field| field.text else "");

            return index;
        }
    };
};
