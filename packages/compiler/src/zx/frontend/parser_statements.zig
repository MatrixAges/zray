const std = @import("std");
const zx = @import("zx");
const Parser = @import("parser.zig");
const ast = zx.ast;
const grammar = @import("combinators.zig");
const StatementValue = @FieldType(ast.Statement, "value");
const Expression = grammar.reference(*const ast.Expression, expression);
const Name = grammar.reference(ast.Name, Parser.name);
const Type = grammar.reference(*const ast.Type, Parser.typeNode);
const Block = grammar.reference(ast.Block, Parser.block);
const Annotation = grammar.sequence(.{ grammar.token(":"), Type });
const Binding = grammar.sequence(.{ Name, grammar.optional(Annotation), grammar.required(grammar.token("="), "expected ="), Expression });
const Declaration = grammar.choice(.{ Pattern, grammar.map(Binding, StatementValue, constant) });
const Constant = grammar.sequence(.{ grammar.token("const"), Declaration, grammar.reference(void, Parser.endStatement) });
const Return = grammar.sequence(.{ grammar.token("return"), grammar.reference(StatementValue, result), grammar.reference(void, Parser.endStatement) });
const ConditionExpression = grammar.reference(*const ast.Expression, condition);
const Condition = grammar.sequence(.{ grammar.required(grammar.token("("), "expected ("), ConditionExpression, grammar.required(grammar.token(")"), "expected )"), Block });
const Else = grammar.sequence(.{ grammar.token("else"), grammar.reference(ast.Block, alternative) });
const Branch = grammar.sequence(.{ grammar.token("if"), Condition, grammar.optional(Else) });
const Switch = grammar.sequence(.{ grammar.token("switch"), grammar.reference(StatementValue, switchStatement) });

const Statement = grammar.choice(.{
    grammar.map(Constant, StatementValue, takeSecond(Constant)),
    grammar.map(Return, StatementValue, takeSecond(Return)),
    grammar.map(Branch, StatementValue, branch),
    grammar.map(Switch, StatementValue, takeSecond(Switch)),
    InjectedStore,
    Evaluation,
});

pub fn parse(parser: *Parser) zx.Error!ast.Statement {
    try parser.enter();

    defer parser.depth -= 1;
    const start = parser.current().span.start;
    const value = try grammar.run(Statement, parser, "expected const, if, switch, return or a Store setter; ordinary mutation is forbidden");

    return .{ .span = parser.range(start), .value = value };
}

fn condition(parser: *Parser) zx.Error!*const ast.Expression {
    return if (parser.at("-") and parser.lineBreak()) @import("parser_condition.zig").parse(parser) else expression(parser);
}

fn expression(parser: *Parser) zx.Error!*const ast.Expression {
    return parser.expression(0);
}

fn takeSecond(comptime Rule: type) fn (*Parser, Rule.Value) zx.Error!StatementValue {
    return struct {
        fn build(_: *Parser, values: Rule.Value) zx.Error!StatementValue {
            return values[1];
        }
    }.build;
}

fn constant(_: *Parser, values: Binding.Value) zx.Error!StatementValue {
    return .{ .constant = .{ .name = values[0], .annotation = if (values[1]) |annotation| annotation[1] else null, .value = values[3] } };
}

fn result(parser: *Parser) zx.Error!StatementValue {
    const next_statement = parser.lineBreak() and (parser.at("const") or parser.at("return") or parser.at("if") or parser.at("switch") or std.mem.startsWith(u8, parser.current().text(parser.source), "$"));

    return .{ .result = if (parser.at("}") or parser.current().kind == .eof or next_statement) null else try expression(parser) };
}

fn branch(_: *Parser, values: Branch.Value) zx.Error!StatementValue {
    return .{ .branch = .{ .condition = values[1][1], .yes = values[1][3], .no = if (values[2]) |otherwise| otherwise[1] else null } };
}

fn alternative(parser: *Parser) zx.Error!ast.Block {
    if (!parser.at("if")) return parser.block();

    const nested = try parser.allocator.alloc(ast.Statement, 1);

    nested[0] = try parse(parser);

    return .{ .span = nested[0].span, .statements = nested };
}

fn store(parser: *Parser) zx.Error!StatementValue {
    const target = try expression(parser);

    try parser.expect("=");

    const value = try expression(parser);

    try parser.endStatement();

    return .{ .store_set = .{ .target = target, .value = value } };
}

fn switchStatement(parser: *Parser) zx.Error!@FieldType(ast.Statement, "value") {
    try parser.expect("(");

    const subject = try parser.expression(0);

    try parser.expect(")");
    try parser.expect("{");

    var cases: std.ArrayList(ast.SwitchCase) = .empty;

    while (!parser.take("}")) {
        const start = parser.current().span.start;

        const value = if (parser.take("case")) try parser.expression(0) else blk: {
            try parser.expect("default");

            break :blk null;
        };

        try parser.expect(":");

        const body_start = parser.current().span.start;
        var statements: std.ArrayList(ast.Statement) = .empty;

        while (!parser.at("case") and !parser.at("default") and !parser.at("}")) {
            try statements.append(parser.allocator, try parse(parser));
        }

        try cases.append(parser.allocator, .{
            .value = value,
            .body = .{ .span = .{ .start = body_start, .end = parser.current().span.start }, .statements = try statements.toOwnedSlice(parser.allocator) },
            .span = parser.range(start),
        });
    }

    return .{ .switch_stmt = .{ .subject = subject, .cases = try cases.toOwnedSlice(parser.allocator) } };
}

const InjectedStore = struct {
    pub const Value = StatementValue;

    pub fn parse(parser: *Parser) zx.Error!grammar.Match(@This().Value) {
        if (!std.mem.startsWith(u8, parser.current().text(parser.source), "$")) return .miss;

        return .{ .hit = try store(parser) };
    }
};

const Evaluation = struct {
    pub const Value = StatementValue;

    pub fn parse(parser: *Parser) zx.Error!grammar.Match(@This().Value) {
        if (parser.current().kind != .identifier and !parser.at("(") and !parser.at("[") and !parser.at("await") and !parser.at("cancel")) return .miss;
        if (parser.state_block_depth != 0) return .{ .hit = try @import("parser_iteration.zig").statement(parser) };

        const value = try parser.expression(0);

        if (value.value != .call and value.value != .pipeline and value.value != .await_task and value.value != .cancel_task) return parser.reporter.fail(.syntax, value.span, "only calls, pipelines, await and cancel can be used as standalone expressions");

        try parser.endStatement();

        return .{ .hit = .{ .evaluate = value } };
    }
};

const Pattern = struct {
    pub const Value = StatementValue;

    pub fn parse(parser: *Parser) zx.Error!grammar.Match(Value) {
        if (!parser.at("{") and !parser.at("[")) return .miss;

        const pattern = try parsePattern(parser);

        try parser.expect("=");

        const value = try parser.expression(0);
        var names: std.ArrayList(ast.Name) = .empty;

        if (pattern.value == .sequence) {
            for (pattern.value.sequence) |item| {
                if (item == null) {
                    try names.append(parser.allocator, .{ .text = "_", .span = pattern.span });

                    continue;
                }

                if (item.?.value != .name) {
                    names.clearRetainingCapacity();

                    break;
                }

                try names.append(parser.allocator, item.?.value.name);
            }
        }

        return .{ .hit = .{ .destructure = .{ .names = try names.toOwnedSlice(parser.allocator), .pattern = pattern, .value = value } } };
    }
};

fn parsePattern(parser: *Parser) zx.Error!*const ast.BindingPattern {
    try parser.enter();

    defer parser.depth -= 1;
    const start = parser.current().span.start;

    const value: @FieldType(ast.BindingPattern, "value") = if (parser.take("{")) object: {
        var fields: std.ArrayList(ast.BindingField) = .empty;

        while (!parser.take("}")) {
            const token = parser.current();
            const key = try parser.property();
            const alias = parser.take(":");

            if (!alias and token.kind != .identifier) return parser.reporter.fail(.syntax, key.span, "keyword properties require a binding alias");

            const child = if (alias) try parsePattern(parser) else try named(parser, key);

            try fields.append(parser.allocator, .{ .key = key, .pattern = child });
            if (parser.take("}")) break;
            try parser.expect(",");
        }

        break :object .{ .object = try fields.toOwnedSlice(parser.allocator) };
    } else if (parser.take("[")) sequence: {
        var items: std.ArrayList(?*const ast.BindingPattern) = .empty;

        while (!parser.take("]")) {
            if (parser.take(",")) {
                try items.append(parser.allocator, null);

                continue;
            }

            try items.append(parser.allocator, try parsePattern(parser));
            if (parser.take("]")) break;
            try parser.expect(",");
        }

        break :sequence .{ .sequence = try items.toOwnedSlice(parser.allocator) };
    } else .{ .name = try parser.name() };

    const pattern = try parser.allocator.create(ast.BindingPattern);

    pattern.* = .{ .span = parser.range(start), .value = value };

    return pattern;
}

fn named(parser: *Parser, name: ast.Name) std.mem.Allocator.Error!*const ast.BindingPattern {
    const pattern = try parser.allocator.create(ast.BindingPattern);

    pattern.* = .{ .span = name.span, .value = .{ .name = name } };

    return pattern;
}
