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

    pub const operator = @import("../syntax/operator.zig").get;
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
    try @import("blocks.zig").fill(context);
    try @import("expressions.zig").fill(context);

    return context;
}
