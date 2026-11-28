const std = @import("std");
const zx = @import("zx");

pub fn convert(allocator: std.mem.Allocator, source: []const u8, output: anytype) !zx.ast.Program {
    const program = output;
    const context = try convertTables(allocator, source, program);
    const header = @import("../syntax/header.zig").View(@TypeOf(program)){ .source = source, .storage = program };
    const imports = try allocator.alloc(zx.ast.Import, program.imports.len);

    for (program.imports, imports) |item, *value| {
        const names = try allocator.alloc(zx.ast.Name, @intCast(item.count));

        for (names, program.import_names[@intCast(item.first)..][0..names.len]) |*name, position| name.* = context.name(position);

        const sources = try allocator.alloc(zx.ast.Name, names.len);

        for (sources, program.import_sources[@intCast(item.first)..][0..sources.len]) |*name, position| name.* = context.name(position);

        value.* = .{
            .exported = item.exported,
            .wildcard = item.wildcard,
            .source_names = sources,
            .kind = switch (item.kind) {
                .Function => .function,
                .Enumeration => .enumeration,
                .TypeOnly => .type_only,
            },
            .names = names,
            .path = source[@intCast(item.path.start + 1)..@intCast(item.path.end - 1)],
            .span = Context.span(item.span),
        };
    }

    const declarations = try allocator.alloc(zx.ast.Declaration, program.declarations.len);

    for (program.declarations, declarations) |item, *value| {
        const declared_type = if (item.enumeration) blk: {
            const names = try allocator.alloc(zx.ast.Name, @intCast(item.count));

            for (names, program.members[@intCast(item.first)..][0..names.len]) |*name, position| name.* = context.name(position);

            const enumeration = try allocator.create(zx.ast.Type);

            enumeration.* = .{ .enumeration = names };

            break :blk enumeration;
        } else context.typeValue(item.value);

        value.* = .{ .name = context.name(item.name), .span = Context.span(item.span), .value = declared_type };
    }

    const contracts = try allocator.alloc(zx.ast.Contract, program.contracts.len);
    const constants = try allocator.alloc(zx.ast.Constant, program.constants.len);

    for (program.constants, constants) |item, *value| {
        const constant = try convertTables(allocator, source, item);

        value.* = .{
            .name = constant.name(item.name),
            .annotation = constant.typeValue(item.annotation),
            .value = constant.expression(item.value),
            .span = Context.span(item.span),
        };
    }

    for (program.contracts, contracts) |item, *value| value.* = .{
        .kind = if (item.ensures) .ensures else .requires,
        .predicate = context.expression(item.predicate),
        .span = Context.span(item.span),
    };

    return .{
        .imports = imports,
        .declarations = declarations,
        .constants = constants,
        .contracts = contracts,
        .has_store = program.has_store,
        .function_name = header.functionName(),
        .function_start = @intCast(program.function_start),
        .body = if (program.body) |index| context.block(index) else null,
    };
}

pub fn lexed(allocator: std.mem.Allocator, input: anytype) !zx.syntax.Lexed {
    const tokens = try allocator.alloc(zx.syntax.Token, input.tokens.len);
    const comments = try allocator.alloc(zx.Span, input.comments.len);

    for (input.tokens, tokens) |token, *item| item.* = .{
        .kind = switch (token.kind) {
            .Identifier => .identifier,
            .Keyword => .keyword,
            .Number => .number,
            .String => .string,
            .Template => .template,
            .Punctuation => .punctuation,
            .Eof => .eof,
        },
        .span = Context.span(token.span),
    };

    for (input.comments, comments) |span, *item| item.* = Context.span(span);

    return .{ .tokens = tokens, .comments = comments };
}

pub fn expression(allocator: std.mem.Allocator, source: []const u8, output: anytype) !*const zx.ast.Expression {
    const context = try convertTables(allocator, source, output);

    return context.expression(output.result);
}

pub const Context = struct {
    fn init(allocator: std.mem.Allocator, source: []const u8, tables: anytype) !Tables(@TypeOf(tables)) {
        return .{
            .allocator = allocator,
            .source = source,
            .tables = tables,
            .types = try allocator.alloc(zx.ast.Type, tables.types.nodes.len),
            .expressions = try allocator.alloc(zx.ast.Expression, tables.expressions.nodes.len),
            .blocks = try allocator.alloc(zx.ast.Block, tables.blocks.blocks.len),
            .patterns = try allocator.alloc(zx.ast.BindingPattern, tables.blocks.names.len),
        };
    }
    fn Tables(comptime Storage: type) type {
        return struct {
            allocator: std.mem.Allocator,
            source: []const u8,
            tables: Storage,
            types: []zx.ast.Type,
            expressions: []zx.ast.Expression,
            blocks: []zx.ast.Block,
            patterns: []zx.ast.BindingPattern,
            pub fn text(self: @This(), value: anytype) []const u8 {
                return self.source[@intCast(value.start)..@intCast(value.end)];
            }
            pub fn name(self: @This(), value: anytype) zx.ast.Name {
                return .{ .text = self.text(value), .span = span(value) };
            }
            pub fn expression(self: @This(), index: u64) *const zx.ast.Expression {
                return &self.expressions[@intCast(index)];
            }
            pub fn typeValue(self: @This(), index: u64) *const zx.ast.Type {
                return &self.types[@intCast(index)];
            }
            pub fn block(self: @This(), index: u64) zx.ast.Block {
                return self.blocks[@intCast(index)];
            }
        };
    }
    pub fn span(value: anytype) zx.Span {
        return .{ .start = @intCast(value.start), .end = @intCast(value.end) };
    }

    pub const operator = @import("../syntax/program.zig").BinaryOperator.get;
};

fn fillTypes(context: anytype) !void {
    const tree = context.tables.types;
    const order = context.tables.type_order;
    const fields_start = tree.nodes.len;
    const items_start = fields_start + tree.fields.len;

    for (tree.nodes, context.types, order[0..fields_start]) |node, *value, first| {
        value.* = switch (node.kind) {
            .Named => .{ .named = context.name(node.name) },
            .Optional => .{ .optional = context.typeValue(node.child) },
            .List => .{ .list = context.typeValue(node.child) },
            .Application => .{ .application = .{ .name = context.name(node.name), .argument = context.typeValue(node.child) } },
            .Intersection => .{ .intersection = .{ .left = context.typeValue(node.child), .right = context.typeValue(node.head), .span = .{ .start = @intCast(node.name.start), .end = @intCast(node.name.end) } } },
            .Selection => blk: {
                const keys = try context.allocator.alloc(zx.ast.Name, @intCast(node.count));
                var head = first;

                for (keys) |*key| {
                    const index: usize = @intCast(head - 1);
                    const edge = tree.items[index];
                    key.* = context.name(tree.nodes[@intCast(edge.value)].name);
                    head = order[items_start + index];
                }

                break :blk .{ .selection = .{ .name = context.name(node.name), .base = context.typeValue(node.child), .keys = keys } };
            },
            .Group => unreachable,
            .Object => blk: {
                const fields = try context.allocator.alloc(zx.ast.TypeField, @intCast(node.count));
                var head = first;

                for (fields) |*field| {
                    const index: usize = @intCast(head - 1);
                    const edge = tree.fields[index];
                    field.* = .{ .name = context.name(edge.name), .value = context.typeValue(edge.value) };
                    head = order[fields_start + index];
                }

                break :blk .{ .object = fields };
            },
            .Tuple => blk: {
                const items = try context.allocator.alloc(*const zx.ast.Type, @intCast(node.count));
                var head = first;

                for (items) |*item| {
                    const index: usize = @intCast(head - 1);
                    const edge = tree.items[index];
                    item.* = context.typeValue(edge.value);
                    head = order[items_start + index];
                }

                break :blk .{ .tuple = items };
            },
        };
    }
}

fn convertTables(allocator: std.mem.Allocator, source: []const u8, tables: anytype) !Context.Tables(@TypeOf(tables)) {
    const context = try Context.init(allocator, source, tables);

    try fillTypes(context);
    try BlockAdapter.fill(context);
    try ExpressionAdapter.fill(context);

    return context;
}

const ExpressionAdapter = struct {
    pub fn fill(context: anytype) !void {
        const tree = context.tables.expressions;

        for (tree.nodes, context.expressions) |node, *value| {
            value.* = .{ .span = Context.span(node.span), .depth = @intCast(node.depth), .condition_list = node.condition_list, .condition_terms = @intCast(node.condition_terms), .value = switch (node.kind) {
                .Number => .{ .number = context.text(node.name) },
                .String => .{ .string = context.text(node.name) },
                .Boolean => .{ .boolean = node.flag },
                .Null => .null_value,
                .Identifier => .{ .identifier = context.name(node.name) },
                .Field => .{ .field = .{ .target = context.expression(node.first), .name = context.name(node.name) } },
                .Index => .{ .index = .{ .target = context.expression(node.first), .index = context.expression(node.second) } },
                .List => .{ .list = try arguments(context, node) },
                .Call => .{ .call = .{ .callee = context.expression(node.first), .arguments = try arguments(context, node), .type_argument = if (node.type_argument == 0) null else context.typeValue(node.type_argument - 1) } },
                .Lambda => .{ .lambda = .{ .parameters = try parameters(context, node), .body = context.expression(node.first) } },
                .Capture => .{ .capture = context.expression(node.first) },
                .Async => .{ .task = context.expression(node.first) },
                .Await => .{ .await_task = context.expression(node.first) },
                .Cancel => .{ .cancel_task = context.expression(node.first) },
                .StateBlock => .{ .state_block = context.block(node.first) },
                .Template => .{ .template = try parts(context, node) },
                .Unary => .{ .unary = .{ .operator = if (node.flag) .negate else .not, .operand = context.expression(node.first) } },
                .Binary => .{ .binary = .{ .operator = Context.operator(node.operator), .left = context.expression(node.first), .right = context.expression(node.second) } },
                .Pipeline => .{ .pipeline = .{ .input = context.expression(node.first), .stage = context.expression(node.second) } },
                .Conditional => .{ .conditional = .{ .condition = context.expression(node.first), .yes = context.expression(node.second), .no = context.expression(node.third) } },
                .Match => .{ .match_expr = .{ .subject = if (node.first == 0) null else context.expression(node.first - 1), .arms = try arms(context, node), .fallback = context.expression(node.second) } },
                .Object => .{ .object = try fields(context, node) },
            } };
        }
    }
    fn arguments(context: anytype, node: anytype) ![]*const zx.ast.Expression {
        const values = try context.allocator.alloc(*const zx.ast.Expression, @intCast(node.count));
        var head = node.head;
        var remaining = values.len;

        while (remaining != 0) {
            remaining -= 1;
            const edge = context.tables.expressions.items[@intCast(head - 1)];
            values[remaining] = context.expression(edge.value);
            head = edge.previous;
        }

        return values;
    }
    fn parameters(context: anytype, node: anytype) ![]zx.ast.Name {
        const values = try context.allocator.alloc(zx.ast.Name, @intCast(node.count));
        var head = node.head;
        var remaining = values.len;

        while (remaining != 0) {
            remaining -= 1;
            const edge = context.tables.expressions.parameters[@intCast(head - 1)];
            values[remaining] = context.name(edge.name);
            head = edge.previous;
        }

        return values;
    }
    fn parts(context: anytype, node: anytype) ![]zx.ast.TemplatePart {
        const values = try context.allocator.alloc(zx.ast.TemplatePart, @intCast(node.count));
        var head = node.head;
        var remaining = values.len;

        while (remaining != 0) {
            remaining -= 1;
            const edge = context.tables.expressions.parts[@intCast(head - 1)];
            values[remaining] = if (edge.expression) .{ .expression = context.expression(edge.value) } else .{ .text = context.text(edge.span) };
            head = edge.previous;
        }

        return values;
    }
    fn arms(context: anytype, node: anytype) ![]zx.ast.MatchArm {
        const values = try context.allocator.alloc(zx.ast.MatchArm, @intCast(node.count));
        var head = node.head;
        var remaining = values.len;

        while (remaining != 0) {
            remaining -= 1;
            const edge = context.tables.expressions.arms[@intCast(head - 1)];
            values[remaining] = .{ .condition = context.expression(edge.condition), .result = context.expression(edge.result) };
            head = edge.previous;
        }

        return values;
    }
    fn fields(context: anytype, node: anytype) ![]zx.ast.Field {
        const values = try context.allocator.alloc(zx.ast.Field, @intCast(node.count));
        var head = node.head;
        var remaining = values.len;

        while (remaining != 0) {
            remaining -= 1;
            const edge = context.tables.expressions.fields[@intCast(head - 1)];
            values[remaining] = .{ .name = if (edge.spread) .{ .text = "", .span = Context.span(edge.name) } else context.name(edge.name), .value = context.expression(edge.value), .spread = edge.spread };
            head = edge.previous;
        }

        return values;
    }
};

const BlockAdapter = struct {
    pub fn fill(context: anytype) !void {
        const tree = context.tables.blocks;

        try fillPatterns(context);

        for (tree.blocks, context.blocks) |node, *value| {
            const statements = try context.allocator.alloc(zx.ast.Statement, @intCast(node.count));
            var head = node.head;
            var remaining = statements.len;

            while (remaining != 0) {
                remaining -= 1;
                const edge = tree.items[@intCast(head - 1)];
                statements[remaining] = try statement(context, edge.value);
                head = edge.previous;
            }

            value.* = .{ .span = Context.span(node.span), .statements = statements };
        }
    }
    fn statement(context: anytype, index: u64) !zx.ast.Statement {
        const tree = context.tables.blocks;
        const node = tree.statements[@intCast(index)];

        return .{ .span = Context.span(node.span), .value = switch (node.kind) {
            .Constant => .{ .constant = .{ .name = context.name(node.name), .annotation = if (node.annotation == 0) null else context.typeValue(node.annotation - 1), .value = context.expression(node.first) } },
            .Destructure => blk: {
                const names = try context.allocator.alloc(zx.ast.Name, @intCast(node.count));
                var head = node.head;
                var remaining = names.len;

                while (remaining != 0) {
                    remaining -= 1;
                    const edge = tree.names[@intCast(head - 1)];

                    names[remaining] = if (edge.kind == .Hole)
                        .{ .text = "_", .span = Context.span(if (node.second == 0) edge.span else tree.names[@intCast(node.second - 1)].span) }

                    else
                        context.name(edge.span);

                    head = edge.previous;
                }

                break :blk .{ .destructure = .{ .names = names, .pattern = if (node.second == 0) null else &context.patterns[@intCast(node.second - 1)], .value = context.expression(node.first) } };
            },
            .Result => .{ .result = if (node.first == 0) null else context.expression(node.first - 1) },
            .Branch => .{ .branch = .{ .condition = context.expression(node.first), .yes = context.block(node.second), .no = if (node.third == 0) null else context.block(node.third - 1) } },
            .Switch => blk: {
                const cases = try context.allocator.alloc(zx.ast.SwitchCase, @intCast(node.count));
                var head = node.head;
                var remaining = cases.len;

                while (remaining != 0) {
                    remaining -= 1;
                    const edge = tree.cases[@intCast(head - 1)];
                    cases[remaining] = .{ .value = if (edge.value == 0) null else context.expression(edge.value - 1), .body = context.block(edge.body), .span = Context.span(edge.span) };
                    head = edge.previous;
                }

                break :blk .{ .switch_stmt = .{ .subject = context.expression(node.first), .cases = cases } };
            },
            .StoreSet => .{ .store_set = .{ .target = context.expression(node.first), .value = context.expression(node.second) } },
            .Evaluate => .{ .evaluate = context.expression(node.first) },
            .StateUpdate => .{ .state_update = .{ .target = context.expression(node.first), .value = context.expression(node.second), .operator = if (node.operator == .None) null else Context.operator(node.operator) } },
        } };
    }
    fn fillPatterns(context: anytype) !void {
        const nodes = context.tables.blocks.names;

        for (nodes, context.patterns) |node, *target| {
            target.* = .{ .span = Context.span(node.span), .value = switch (node.kind) {
                .Name => .{ .name = context.name(node.span) },
                .Hole => .{ .name = .{ .text = "_", .span = Context.span(node.span) } },
                .Object => value: {
                    const fields = try context.allocator.alloc(zx.ast.BindingField, @intCast(node.count));
                    var remaining = fields.len;
                    var head = node.head;

                    while (remaining != 0) {
                        remaining -= 1;
                        const index: usize = @intCast(head - 1);
                        const child = nodes[index];
                        fields[remaining] = .{ .key = context.name(child.key), .pattern = &context.patterns[index] };
                        head = child.previous;
                    }

                    break :value .{ .object = fields };
                },
                .Sequence => value: {
                    const items = try context.allocator.alloc(?*const zx.ast.BindingPattern, @intCast(node.count));
                    var remaining = items.len;
                    var head = node.head;

                    while (remaining != 0) {
                        remaining -= 1;
                        const index: usize = @intCast(head - 1);
                        const child = nodes[index];
                        items[remaining] = if (child.kind == .Hole) null else &context.patterns[index];
                        head = child.previous;
                    }

                    break :value .{ .sequence = items };
                },
            } };
        }
    }
};
