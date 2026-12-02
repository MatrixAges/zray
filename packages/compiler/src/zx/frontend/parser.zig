const std = @import("std");
const zx = @import("zx");
const ast = zx.ast;
const Self = @This();

allocator: std.mem.Allocator,
source: []const u8,
tokens: []const zx.syntax.Token,
reporter: *zx.Reporter,
index: usize = 0,
depth: usize = 0,
state_block_depth: usize = 0,
condition_end: ?usize = null,
pub fn current(self: *const Self) zx.syntax.Token {
    return self.tokens[self.index];
}

pub fn at(self: *const Self, text: []const u8) bool {
    return std.mem.eql(u8, self.current().text(self.source), text);
}

pub fn take(self: *Self, text: []const u8) bool {
    if (!self.at(text)) return false;

    self.index += 1;

    return true;
}

pub fn expect(self: *Self, text: []const u8) zx.Error!void {
    if (!self.take(text)) return self.reporter.fail(.syntax, self.current().span, text);
}

pub fn lineBreak(self: *const Self) bool {
    if (self.index == 0) return false;

    const gap = self.source[self.tokens[self.index - 1].span.end..self.current().span.start];

    return std.mem.indexOfAny(u8, gap, "\r\n") != null;
}

pub fn endStatement(self: *Self) zx.Error!void {
    if (self.at(";")) return self.reporter.fail(.syntax, self.current().span, "semicolons are not allowed in ZX");
    if (self.current().kind == .eof or self.at("}") or self.lineBreak()) return;

    return self.reporter.fail(.syntax, self.current().span, "expected a newline, closing block or end of source");
}

pub fn name(self: *Self) zx.Error!ast.Name {
    const token = self.current();

    if (token.kind != .identifier) return self.reporter.fail(.syntax, token.span, "expected an identifier");

    self.index += 1;

    return .{ .text = token.text(self.source), .span = token.span };
}

pub fn property(self: *Self) zx.Error!ast.Name {
    const token = self.current();

    if (token.kind != .identifier and token.kind != .keyword) return self.reporter.fail(.syntax, token.span, "expected an identifier");

    self.index += 1;

    return .{ .text = token.text(self.source), .span = token.span };
}

pub fn enter(self: *Self) zx.Error!void {
    if (self.depth >= 256) return self.reporter.fail(.unsupported, self.current().span, "syntax nesting exceeds 256 levels");

    self.depth += 1;
}

pub fn program(self: *Self) zx.Error!ast.Program {
    return GrammarProgram.parse(self);
}

pub fn typeNode(self: *Self) zx.Error!*const ast.Type {
    return GrammarTypes.parse(self);
}

pub fn statement(self: *Self) zx.Error!ast.Statement {
    return GrammarStatements.parse(self);
}

pub fn expression(self: *Self, minimum: u8) zx.Error!*const ast.Expression {
    if (self.at(";")) return self.reporter.fail(.syntax, self.current().span, "semicolons are not allowed in ZX");

    return GrammarExpressions.parse(self, minimum);
}

pub fn block(self: *Self) zx.Error!ast.Block {
    try self.enter();

    defer self.depth -= 1;
    const start = self.current().span.start;

    try self.expect("{");

    var statements: std.ArrayList(ast.Statement) = .empty;

    while (!self.take("}")) try statements.append(self.allocator, try self.statement());

    return .{ .span = self.range(start), .statements = try statements.toOwnedSlice(self.allocator) };
}

pub fn range(self: *const Self, start: usize) zx.Span {
    return .{ .start = start, .end = self.tokens[self.index - 1].span.end };
}

pub fn make(self: *Self, start: usize, value: @FieldType(ast.Expression, "value")) zx.Error!*ast.Expression {
    var child_depth: u16 = 0;

    switch (value) {
        .field => |field| child_depth = field.target.depth,
        .index => |item| child_depth = @max(item.target.depth, item.index.depth),
        .capture, .propagate, .task, .await_task, .cancel_task => |child| child_depth = child.depth,
        .unary => |unary| child_depth = unary.operand.depth,
        .binary => |binary| child_depth = @max(binary.left.depth, binary.right.depth),
        .pipeline => |pipe| child_depth = @max(pipe.input.depth, pipe.stage.depth),
        .conditional => |conditional| child_depth = @max(conditional.condition.depth, conditional.yes.depth, conditional.no.depth),
        .match_expr => |selection| {
            child_depth = selection.fallback.depth;

            if (selection.subject) |subject| child_depth = @max(child_depth, subject.depth);
            for (selection.arms) |arm| child_depth = @max(child_depth, arm.condition.depth, arm.result.depth);
        },
        .object => |fields| for (fields) |field| {
            child_depth = @max(child_depth, field.value.depth);
        },
        .list => |items| for (items) |item| {
            child_depth = @max(child_depth, item.depth);
        },
        .call => |call| {
            child_depth = call.callee.depth;

            for (call.arguments) |argument| child_depth = @max(child_depth, argument.depth);
        },
        .lambda => |lambda| child_depth = lambda.body.depth,
        .template => |parts| for (parts) |part| {
            if (part == .expression) child_depth = @max(child_depth, part.expression.depth);
        },
        else => {},
    }

    if (child_depth >= 256) return self.reporter.fail(.unsupported, self.range(start), "expression nesting exceeds 256 levels");

    const result = try self.allocator.create(ast.Expression);

    const terms: u16 = switch (value) {
        .pipeline => |item| item.stage.condition_terms,
        .unary => |item| if (item.operator == .not) item.operand.condition_terms else 1,
        .binary => |item| if (item.operator == .logical_and or item.operator == .logical_or) @min(GrammarCondition.term_limit, item.left.condition_terms + item.right.condition_terms) else 1,
        else => 1,
    };

    const condition_list = switch (value) {
        .pipeline => |item| item.stage.condition_list,
        .unary => |item| item.operator == .not and item.operand.condition_list,
        else => false,
    };

    result.* = .{ .span = self.range(start), .depth = child_depth + 1, .condition_list = condition_list, .condition_terms = terms, .value = value };

    return result;
}

const GrammarCondition = struct {
    const Parser = Self;
    const Expression = zx.ast.Expression;
    pub const term_limit: u16 = 4;
    const Connector = enum { and_value, or_value, xor_value, nand_value, nor_value };

    pub fn parse(parser: *Parser) zx.Error!*const Expression {
        const start = parser.current().span.start;
        const saved = parser.condition_end;

        defer parser.condition_end = saved;

        try parser.expect("-");

        parser.condition_end = boundary(parser);

        var result = try negate(parser, try negate(parser, try parser.expression(0)));

        while (!parser.at(")")) {
            if (!parser.at("-") or !parser.lineBreak()) return parser.reporter.fail(.syntax, parser.current().span, "expected a condition bullet or )");

            parser.index += 1;

            const text = parser.current().text(parser.source);
            const connector: Connector = if (std.mem.eql(u8, text, "and") or std.mem.eql(u8, text, "&&")) .and_value else if (std.mem.eql(u8, text, "or") or std.mem.eql(u8, text, "||")) .or_value else if (std.mem.eql(u8, text, "xor")) .xor_value else if (std.mem.eql(u8, text, "nand")) .nand_value else if (std.mem.eql(u8, text, "nor")) .nor_value else return parser.reporter.fail(.syntax, parser.current().span, "expected and, or, xor, nand, nor, && or || after condition bullet");

            if (parser.lineBreak()) return parser.reporter.fail(.syntax, parser.current().span, "expected and, or, xor, nand, nor, && or || after condition bullet");

            parser.index += 1;
            parser.condition_end = boundary(parser);
            const right = try parser.expression(0);
            const terms = @min(term_limit, result.condition_terms + right.condition_terms);
            const left_value = if (connector == .xor_value) try negate(parser, result) else result;
            const right_value = if (connector == .xor_value) try negate(parser, right) else right;

            const operator: zx.syntax.Operator = switch (connector) {
                .and_value, .nand_value => .logical_and,
                .or_value, .nor_value => .logical_or,
                .xor_value => .not_equal,
            };

            result = try mark(parser, try parser.make(start, .{ .binary = .{ .operator = operator, .left = left_value, .right = right_value } }), terms);

            if (connector == .nand_value or connector == .nor_value) result = try negate(parser, result);
        }

        result.span.start = start;

        return result;
    }
    fn negate(parser: *Parser, value: *const Expression) zx.Error!*Expression {
        return mark(parser, try parser.make(value.span.start, .{ .unary = .{ .operator = .not, .operand = value } }), value.condition_terms);
    }
    fn mark(parser: *Parser, result: *Expression, terms: u16) zx.Error!*Expression {
        _ = parser;
        result.condition_list = true;
        result.condition_terms = terms;

        return result;
    }
    fn boundary(parser: *const Parser) usize {
        var index = parser.index;
        var depth: usize = 0;

        while (index < parser.tokens.len) : (index += 1) {
            const token = parser.tokens[index];
            const text = token.text(parser.source);
            const closing = std.mem.eql(u8, text, ")") or std.mem.eql(u8, text, "]") or std.mem.eql(u8, text, "}");
            const line_break = index > 0 and std.mem.indexOfAny(u8, parser.source[parser.tokens[index - 1].span.end..token.span.start], "\r\n") != null;

            if (token.kind == .eof or (depth == 0 and (closing or (line_break and std.mem.eql(u8, text, "-"))))) return index;
            if (closing) depth -= 1;
            if (std.mem.eql(u8, text, "(") or std.mem.eql(u8, text, "[") or std.mem.eql(u8, text, "{")) depth += 1;
        }

        return index;
    }
};

const GrammarExpressions = struct {
    const Parser = Self;

    pub fn parse(parser: *Parser, minimum: u8) zx.Error!*const ast.Expression {
        return parseExpression(parser, minimum, true);
    }
    pub fn pattern(parser: *Parser) zx.Error!*const ast.Expression {
        return parseExpression(parser, 0, false);
    }

    const BinaryFamily = enum { coalesce, logical };

    fn parseExpression(parser: *Parser, minimum: u8, allow_lambda: bool) zx.Error!*const ast.Expression {
        var family: ?BinaryFamily = null;

        return parseBinary(parser, minimum, allow_lambda, &family);
    }
    fn parseBinary(parser: *Parser, minimum: u8, allow_lambda: bool, family: *?BinaryFamily) zx.Error!*const ast.Expression {
        try parser.enter();

        defer parser.depth -= 1;
        var left = try primary(parser, allow_lambda);

        while (true) {
            if (parser.condition_end == parser.index) break;

            if (minimum == 0 and parser.take("->")) {
                var stage_family: ?BinaryFamily = null;
                const stage = try parseBinary(parser, 1, allow_lambda, &stage_family);

                family.* = null;
                left = try parser.make(left.span.start, .{ .pipeline = .{ .input = left, .stage = stage } });

                continue;
            }

            const operator = zx.syntax.Operator.parse(parser.current().text(parser.source)) orelse break;

            if (operator.precedence() < minimum) break;

            const next_family: ?BinaryFamily = switch (operator) {
                .coalesce => .coalesce,
                .logical_and, .logical_or => .logical,
                else => null,
            };

            if (next_family) |next| {
                if (family.*) |previous| {
                    if (previous != next) return parser.reporter.fail(.syntax, parser.current().span, "?? cannot be mixed with && or || without parentheses");
                }

                family.* = next;
            }

            parser.index += 1;

            const right = try parseBinary(parser, operator.precedence() + 1, allow_lambda, family);

            left = try parser.make(left.span.start, .{ .binary = .{ .operator = operator, .left = left, .right = right } });
        }

        if (minimum == 0 and parser.take("?")) {
            const yes = try parseExpression(parser, 0, allow_lambda);

            try parser.expect(":");

            const no = try parseExpression(parser, 0, allow_lambda);
            left = try parser.make(left.span.start, .{ .conditional = .{ .condition = left, .yes = yes, .no = no } });
        }

        return left;
    }
    fn primary(parser: *Parser, allow_lambda: bool) zx.Error!*const ast.Expression {
        try parser.enter();

        defer parser.depth -= 1;
        const token = parser.current();
        var result: *const ast.Expression = undefined;

        if (parser.take("async")) {
            return parser.make(token.span.start, .{ .task = try primary(parser, allow_lambda) });
        } else if (parser.take("await")) {
            return parser.make(token.span.start, .{ .await_task = try primary(parser, allow_lambda) });
        } else if (parser.take("cancel")) {
            return parser.make(token.span.start, .{ .cancel_task = try primary(parser, allow_lambda) });
        } else if (parser.take("try")) {
            if (parser.current().span.start == token.span.end and parser.take("!")) {
                return parser.make(token.span.start, .{ .propagate = try primary(parser, allow_lambda) });
            }

            return parser.make(token.span.start, .{ .capture = try primary(parser, allow_lambda) });
        } else if (parser.take("match")) {
            result = try matchExpression(parser, token.span.start);
        } else if (parser.take("!")) {
            return parser.make(token.span.start, .{ .unary = .{ .operator = .not, .operand = try primary(parser, allow_lambda) } });
        } else if (parser.take("-")) {
            return parser.make(token.span.start, .{ .unary = .{ .operator = .negate, .operand = try primary(parser, allow_lambda) } });
        } else if (allow_lambda and isLambda(parser)) {
            return lambda(parser, false);
        } else if (parser.take("(")) {
            result = if (parser.at("-") and parser.lineBreak()) try GrammarCondition.parse(parser) else try parse(parser, 0);

            try parser.expect(")");
        } else if (parser.take("{")) {
            var fields: std.ArrayList(ast.Field) = .empty;

            while (!parser.take("}")) {
                if (parser.take("...")) {
                    const value = try parse(parser, 0);

                    try fields.append(parser.allocator, .{ .name = .{ .text = "", .span = value.span }, .value = value, .spread = true });
                } else {
                    const keyword = parser.current().kind == .keyword;
                    var identifier = try parser.property();
                    var dotted = false;

                    while (parser.take(".")) {
                        dotted = true;
                        const segment = try parser.property();
                        identifier.span.end = segment.span.end;
                    }

                    if (dotted) identifier.text = parser.source[identifier.span.start..identifier.span.end];
                    if ((keyword or dotted) and !parser.at(":")) return parser.reporter.fail(.syntax, parser.current().span, "expected :");

                    const value = if (parser.take(":")) try parse(parser, 0) else try parser.make(identifier.span.start, .{ .identifier = identifier });

                    try fields.append(parser.allocator, .{ .name = identifier, .value = value });
                }

                if (!parser.take(",") and !parser.at("}")) try parser.expect(",");
            }

            result = try parser.make(token.span.start, .{ .object = try fields.toOwnedSlice(parser.allocator) });
        } else if (parser.take("[")) {
            result = try parser.make(token.span.start, .{ .list = try arguments(parser, "]", false) });
        } else if (parser.take("null")) {
            result = try parser.make(token.span.start, .null_value);
        } else if (parser.take("true") or parser.take("false")) {
            result = try parser.make(token.span.start, .{ .boolean = std.mem.eql(u8, token.text(parser.source), "true") });
        } else if (token.kind == .template) {
            parser.index += 1;
            result = try parser.make(token.span.start, .{ .template = try Template.parse(parser, token) });
        } else if (token.kind == .number or token.kind == .string) {
            parser.index += 1;
            result = try parser.make(token.span.start, if (token.kind == .number) .{ .number = token.text(parser.source) } else .{ .string = token.text(parser.source) });
        } else {
            result = try parser.make(token.span.start, .{ .identifier = try parser.name() });
        }

        while (true) {
            if (parser.take(".")) {
                result = try parser.make(token.span.start, .{ .field = .{ .target = result, .name = try parser.property() } });
            } else if (parser.take("[")) {
                const index = try parse(parser, 0);

                try parser.expect("]");

                result = try parser.make(token.span.start, .{ .index = .{ .target = result, .index = index } });
            } else {
                const generic = result.value == .field and isGenericMethod(result.value.field.name.text) and parser.take("<");
                const type_argument = if (generic) try parser.typeNode() else null;

                if (generic) try parser.expect(">");

                if (!parser.take("(")) {
                    if (generic) try parser.expect("(");

                    break;
                }

                const iteration = result.value == .identifier and std.mem.eql(u8, result.value.identifier.text, "loop");
                result = try parser.make(token.span.start, .{ .call = .{ .callee = result, .arguments = try arguments(parser, ")", iteration), .type_argument = type_argument } });
            }
        }

        return result;
    }
    fn arguments(parser: *Parser, closing: []const u8, iteration: bool) zx.Error![]const *const ast.Expression {
        var items: std.ArrayList(*const ast.Expression) = .empty;

        while (!parser.take(closing)) {
            const value = if (iteration and items.items.len == 1 and parser.at("{")) try GrammarIteration.options(parser) else try parse(parser, 0);

            try items.append(parser.allocator, value);

            if (!parser.take(",") and !parser.at(closing)) try parser.expect(",");
        }

        return items.toOwnedSlice(parser.allocator);
    }
    fn isLambda(parser: *const Parser) bool {
        var index = parser.index;
        const parenthesized = parser.at("(");

        if (parenthesized) index += 1;

        while (index < parser.tokens.len) {
            if (parenthesized and std.mem.eql(u8, parser.tokens[index].text(parser.source), ")")) {
                index += 1;

                break;
            }

            if (parser.tokens[index].kind != .identifier) return false;

            index += 1;

            if (!parenthesized) break;
            if (index >= parser.tokens.len) return false;

            const text = parser.tokens[index].text(parser.source);

            if (std.mem.eql(u8, text, ",")) index += 1 else if (!std.mem.eql(u8, text, ")")) return false;
        }

        return index < parser.tokens.len and std.mem.eql(u8, parser.tokens[index].text(parser.source), "=>");
    }

    pub fn stateCallback(parser: *Parser) zx.Error!*const ast.Expression {
        return if (isLambda(parser)) lambda(parser, true) else parse(parser, 0);
    }
    fn lambda(parser: *Parser, updating: bool) zx.Error!*const ast.Expression {
        const saved_depth = parser.state_block_depth;
        parser.state_block_depth = 0;
        defer parser.state_block_depth = saved_depth;
        const start = parser.current().span.start;
        const parenthesized = parser.take("(");
        var parameters: std.ArrayList(ast.Name) = .empty;

        if (parenthesized) {
            while (!parser.take(")")) {
                try parameters.append(parser.allocator, try parser.name());
                if (!parser.take(",") and !parser.at(")")) try parser.expect(",");
            }
        } else try parameters.append(parser.allocator, try parser.name());

        try parser.expect("=>");

        const value_block = parser.at("{") and parser.index + 1 < parser.tokens.len and (std.mem.eql(u8, parser.tokens[parser.index + 1].text(parser.source), "const") or std.mem.eql(u8, parser.tokens[parser.index + 1].text(parser.source), "return"));

        const body = if (updating and parser.at("{"))
            try GrammarIteration.body(parser)

        else if (value_block)
            try GrammarIteration.valueBody(parser)
        else
            try parse(parser, 0);

        return parser.make(start, .{ .lambda = .{ .parameters = try parameters.toOwnedSlice(parser.allocator), .body = body } });
    }
    fn isGenericMethod(identifier: []const u8) bool {
        for ([_][]const u8{ "queryOne", "queryMany", "insert", "update", "delete", "transaction" }) |method| {
            if (std.mem.eql(u8, identifier, method)) return true;
        }

        return false;
    }
    fn matchExpression(parser: *Parser, start: usize) zx.Error!*const zx.ast.Expression {
        const subject = if (parser.at("{")) null else try parse(parser, 0);

        try parser.expect("{");

        var arms: std.ArrayList(zx.ast.MatchArm) = .empty;

        while (!parser.at("}")) {
            if (parser.take("_")) {
                try parser.expect("=>");

                const fallback = try parse(parser, 0);
                _ = parser.take(",");

                try parser.expect("}");

                return parser.make(start, .{ .match_expr = .{ .subject = subject, .arms = try arms.toOwnedSlice(parser.allocator), .fallback = fallback } });
            }

            const condition = try pattern(parser);

            try parser.expect("=>");

            const result = try parse(parser, 0);

            try arms.append(parser.allocator, .{ .condition = condition, .result = result });
            if (parser.at("}")) break;
            try parser.expect(",");
        }

        if (subject != null and arms.items.len > 0 and variantArmsOnly(arms.items)) {
            const slice = try arms.toOwnedSlice(parser.allocator);

            return parser.make(start, .{ .match_expr = .{ .subject = subject, .arms = slice, .fallback = slice[slice.len - 1].result, .has_fallback = false } });
        }

        return parser.reporter.fail(.syntax, parser.current().span, "match requires a final _ => result branch");
    }

    fn variantArmsOnly(arms: []const zx.ast.MatchArm) bool {
        for (arms) |arm| switch (arm.condition.value) {
            .field => {},
            .call => |call| if (call.callee.value != .field) return false,
            else => return false,
        };

        return true;
    }
};

const GrammarIteration = struct {
    const Parser = Self;

    pub fn options(parser: *Parser) zx.Error!*const ast.Expression {
        const start = parser.current().span.start;

        try parser.expect("{");

        var fields: std.ArrayList(ast.Field) = .empty;

        while (!parser.take("}")) {
            if (parser.take("...")) {
                const value = try parser.expression(0);

                try fields.append(parser.allocator, .{ .name = .{ .text = "", .span = value.span }, .value = value, .spread = true });
            } else {
                const token = parser.current();
                const condition = parser.take("while") or parser.take("return");
                const identifier = if (condition) ast.Name{ .text = token.text(parser.source), .span = token.span } else try parser.name();
                const updating = std.mem.eql(u8, identifier.text, "next") or std.mem.eql(u8, identifier.text, "do");

                const value = if (parser.take(":"))
                    if (updating) try GrammarExpressions.stateCallback(parser) else try parser.expression(0)
                else value: {
                    if (condition) try parser.expect(":");

                    break :value try parser.make(identifier.span.start, .{ .identifier = identifier });
                };

                try fields.append(parser.allocator, .{ .name = identifier, .value = value });
            }

            if (!parser.take(",") and !parser.at("}")) try parser.expect(",");
        }

        return parser.make(start, .{ .object = try fields.toOwnedSlice(parser.allocator) });
    }
    pub fn body(parser: *Parser) zx.Error!*const ast.Expression {
        const start = parser.current().span.start;

        parser.state_block_depth += 1;
        defer parser.state_block_depth -= 1;
        const state_body = try parser.block();

        return parser.make(start, .{ .state_block = state_body });
    }
    pub fn valueBody(parser: *Parser) zx.Error!*const ast.Expression {
        const start = parser.current().span.start;
        const state_body = try parser.block();

        return parser.make(start, .{ .state_block = state_body });
    }

    pub fn statement(parser: *Parser) zx.Error!@FieldType(ast.Statement, "value") {
        const target = try parser.expression(8);
        var operator: ?zx.syntax.Operator = null;

        if (!parser.take("=")) {
            const candidate = zx.syntax.Operator.parse(parser.current().text(parser.source)) orelse {
                if (target.value != .call and target.value != .await_task and target.value != .cancel_task and target.value != .propagate) return parser.reporter.fail(.syntax, target.span, "expected a state update, call, await or cancel");

                try parser.endStatement();

                return .{ .evaluate = target };
            };

            switch (candidate) {
                .add, .subtract, .multiply, .divide, .remainder => {},
                else => return parser.reporter.fail(.syntax, parser.current().span, "expected a state update or a standalone call"),
            }

            parser.index += 1;

            try parser.expect("=");

            operator = candidate;
        }

        const value = try parser.expression(0);

        try parser.endStatement();

        return .{ .state_update = .{ .target = target, .value = value, .operator = operator } };
    }
};

const GrammarStatements = struct {
    const Parser = Self;
    const grammar = @import("../frontend.zig").grammar;
    const StatementValue = @FieldType(ast.Statement, "value");
    const Expression = grammar.reference(*const ast.Expression, GrammarStatements.expression);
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
        return if (parser.at("-") and parser.lineBreak()) GrammarCondition.parse(parser) else GrammarStatements.expression(parser);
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

        return .{ .result = if (parser.at("}") or parser.current().kind == .eof or next_statement) null else try GrammarStatements.expression(parser) };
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
        const target = try GrammarStatements.expression(parser);

        try parser.expect("=");

        const value = try GrammarStatements.expression(parser);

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
            if (parser.current().kind != .identifier and !parser.at("(") and !parser.at("[") and !parser.at("await") and !parser.at("cancel") and !parser.at("try")) return .miss;
            if (parser.state_block_depth != 0) return .{ .hit = try GrammarIteration.statement(parser) };

            const value = try parser.expression(0);

            if (value.value != .call and value.value != .pipeline and value.value != .await_task and value.value != .cancel_task and value.value != .propagate) return parser.reporter.fail(.syntax, value.span, "only calls, pipelines, await and cancel can be used as standalone expressions");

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
    fn named(parser: *Parser, identifier: ast.Name) std.mem.Allocator.Error!*const ast.BindingPattern {
        const pattern = try parser.allocator.create(ast.BindingPattern);

        pattern.* = .{ .span = identifier.span, .value = .{ .name = identifier } };

        return pattern;
    }
};

const GrammarProgram = struct {
    const Parser = Self;
    const grammar = @import("../frontend.zig").grammar;
    const Header = struct { identifier: ?ast.Name, has_store: bool, contracts: []const ast.Contract };
    const Exports = struct { imports: []const ast.Import, declarations: []const ast.Declaration, constants: []const ast.Constant };
    const Function = grammar.sequence(.{ grammar.token("export"), grammar.token("default"), grammar.required(grammar.token("function"), "expected function"), grammar.reference(Header, header), grammar.reference(ast.Block, Parser.block) });

    pub fn parse(parser: *Parser) zx.Error!ast.Program {
        const prefix = try exports(parser);
        const function = try grammar.run(grammar.optional(Function), parser, "expected a ZX file");

        if (parser.current().kind != .eof) return parser.reporter.fail(.contract, parser.current().span, "imports and types must precede the single default function");
        if (function) |value| return .{ .imports = prefix.imports, .declarations = prefix.declarations, .constants = prefix.constants, .function_name = value[3].identifier, .function_start = value[0].span.start, .body = value[4], .has_store = value[3].has_store, .contracts = value[3].contracts };

        var reexports = false;

        for (prefix.imports) |item| reexports = reexports or item.exported;
        if (prefix.declarations.len == 0 and prefix.constants.len == 0 and !reexports) return parser.reporter.fail(.contract, parser.current().span, "a pure type file must export at least one type or enum");

        return .{ .imports = prefix.imports, .declarations = prefix.declarations, .constants = prefix.constants, .function_start = parser.source.len, .body = null };
    }
    fn exports(parser: *Parser) zx.Error!Exports {
        var imports: std.ArrayList(ast.Import) = .empty;
        var declarations: std.ArrayList(ast.Declaration) = .empty;
        var constants: std.ArrayList(ast.Constant) = .empty;

        while (parser.index + 1 < parser.tokens.len) {
            if (parser.at("import")) {
                try imports.append(parser.allocator, try importDeclaration(parser));

                continue;
            }

            if (!parser.at("export")) break;

            const kind = parser.tokens[parser.index + 1].text(parser.source);
            const type_reexport = std.mem.eql(u8, kind, "type") and parser.index + 2 < parser.tokens.len and (std.mem.eql(u8, parser.tokens[parser.index + 2].text(parser.source), "{") or std.mem.eql(u8, parser.tokens[parser.index + 2].text(parser.source), "*"));

            if (type_reexport or std.mem.eql(u8, kind, "{") or std.mem.eql(u8, kind, "*")) {
                try imports.append(parser.allocator, try importDeclaration(parser));
            } else if (std.mem.eql(u8, kind, "type") or std.mem.eql(u8, kind, "enum")) {
                try declarations.append(parser.allocator, try grammar.run(Declarations.Rule, parser, "expected a type or enum declaration"));
            } else if (std.mem.eql(u8, kind, "const")) {
                try constants.append(parser.allocator, try exportedConstant(parser));
            } else break;
        }

        return .{ .imports = try imports.toOwnedSlice(parser.allocator), .declarations = try declarations.toOwnedSlice(parser.allocator), .constants = try constants.toOwnedSlice(parser.allocator) };
    }
    fn header(parser: *Parser) zx.Error!Header {
        const identifier = if (parser.current().kind == .identifier) try parser.name() else null;

        try parser.expect("(");
        try parser.expect("in");
        try parser.expect(":");
        try parser.expect("Input");

        var has_store = false;

        if (parser.take(",") and !parser.at(")")) {
            try parser.expect("{");
            try parser.expect("$store");
            try parser.expect("}");

            has_store = true;
            _ = parser.take(",");
        }

        try parser.expect(")");
        try parser.expect(":");
        try parser.expect("Output");

        return .{ .identifier = identifier, .has_store = has_store, .contracts = try functionContracts(parser) };
    }
    fn exportedConstant(parser: *Parser) zx.Error!zx.ast.Constant {
        const start = parser.current().span.start;

        try parser.expect("export");
        try parser.expect("const");

        const identifier = try parser.name();

        try parser.expect(":");

        const annotation = try parser.typeNode();

        try parser.expect("=");

        const value = try parser.expression(0);

        try parser.endStatement();

        return .{ .name = identifier, .annotation = annotation, .value = value, .span = parser.range(start) };
    }
    fn functionContracts(parser: *Parser) zx.Error![]const zx.ast.Contract {
        var contracts: std.ArrayList(zx.ast.Contract) = .empty;
        var has_ensures = false;

        while (parser.at("requires") or parser.at("ensures")) {
            const start = parser.current().span.start;

            const kind: zx.syntax.ContractKind = if (parser.take("requires")) .requires else blk: {
                try parser.expect("ensures");

                break :blk .ensures;
            };

            if (kind == .requires and has_ensures) return parser.reporter.fail(.contract, parser.current().span, "requires clauses must precede ensures clauses");

            has_ensures = has_ensures or kind == .ensures;

            try parser.expect("(");

            const predicate = try parser.expression(0);

            try parser.expect(")");
            try contracts.append(parser.allocator, .{ .kind = kind, .predicate = predicate, .span = parser.range(start) });
        }

        return contracts.toOwnedSlice(parser.allocator);
    }
    fn importDeclaration(parser: *Parser) zx.Error!ast.Import {
        const start = parser.current().span.start;
        const exported = parser.take("export");

        if (!exported) try parser.expect("import");

        const type_only = parser.take("type");
        const wildcard = exported and parser.take("*");
        const named = wildcard or parser.take("{");
        var names: std.ArrayList(ast.Name) = .empty;
        var sources: std.ArrayList(ast.Name) = .empty;

        if (!wildcard) {
            while (true) {
                if (named and parser.take("}")) break;

                const source = if (named and parser.at("default")) value: {
                    const token = parser.current();
                    parser.index += 1;

                    break :value ast.Name{ .text = token.text(parser.source), .span = token.span };
                } else try parser.name();

                const identifier = if (named and parser.take("as")) (if (exported) try binding(parser) else try parser.name()) else source;

                if (!exported and std.mem.eql(u8, identifier.text, "default")) return parser.reporter.fail(.syntax, identifier.span, "default imports in braces require an alias");
                try names.append(parser.allocator, identifier);
                try sources.append(parser.allocator, source);
                if (!named) break;
                if (parser.take("}")) break;
                try parser.expect(",");
            }
        }

        if (!wildcard and names.items.len == 0) return parser.reporter.fail(.syntax, parser.current().span, "an import must bind at least one name");
        if (type_only and !named) return parser.reporter.fail(.syntax, parser.current().span, "type imports require named bindings");
        if (exported and !named) return parser.reporter.fail(.syntax, parser.current().span, "re-exports require named bindings or *");
        try parser.expect("from");

        const token = parser.current();

        if (token.kind != .string) return parser.reporter.fail(.syntax, token.span, "import path must be a string literal");

        parser.index += 1;

        const text = token.text(parser.source);
        const path = try StringLiteral.decode(parser.allocator, text[1 .. text.len - 1]);

        try parser.endStatement();

        return .{ .kind = if (type_only) .type_only else if (named) .enumeration else .function, .names = try names.toOwnedSlice(parser.allocator), .source_names = try sources.toOwnedSlice(parser.allocator), .exported = exported, .wildcard = wildcard, .path = path, .span = parser.range(start) };
    }
    fn binding(parser: *Parser) zx.Error!ast.Name {
        if (!parser.at("default")) return parser.name();

        const token = parser.current();

        parser.index += 1;

        return .{ .text = token.text(parser.source), .span = token.span };
    }
};

const GrammarTypes = struct {
    const Parser = Self;
    const grammar = @import("../frontend.zig").grammar;
    const Type = grammar.reference(*const ast.Type, parse);
    const Field = grammar.sequence(.{ grammar.reference(ast.Name, Parser.property), grammar.optional(grammar.token("?")), grammar.required(grammar.token(":"), "expected :"), Type, grammar.optional(grammar.token(",")) });
    const Object = grammar.sequence(.{ grammar.token("{"), grammar.reference([]const ast.TypeField, fields), grammar.required(grammar.token("}"), "expected }") });
    const Tuple = grammar.sequence(.{ grammar.token("["), grammar.separated(Type, ",", "]"), grammar.required(grammar.token("]"), "expected ]") });
    const Argument = grammar.sequence(.{ grammar.token("<"), Type, grammar.required(grammar.token(">"), "expected >") });
    const Named = grammar.sequence(.{ grammar.reference(ast.Name, qualifiedName), grammar.optional(Argument) });
    const Group = grammar.sequence(.{ grammar.token("("), Type, grammar.required(grammar.token(")"), "expected )") });

    const Primary = grammar.choice(.{
        grammar.map(Object, ast.Type, object),
        grammar.map(Tuple, ast.Type, tuple),
        grammar.map(Group, ast.Type, group),
        grammar.map(Named, ast.Type, named),
    });

    const Suffix = grammar.choice(.{
        grammar.map(grammar.token("?"), SuffixKind, optional),
        grammar.map(grammar.sequence(.{ grammar.token("["), grammar.required(grammar.token("]"), "expected ]") }), SuffixKind, list),
    });

    const SuffixKind = enum { optional, list };

    pub fn parse(parser: *Parser) zx.Error!*const ast.Type {
        try parser.enter();

        defer parser.depth -= 1;

        var result: *const ast.Type = try wrap(parser, try grammar.run(Primary, parser, "expected a type"));

        while (true) {
            if (result.* == .named and parser.at("(")) {
                const identifier = result.named;

                if (std.mem.lastIndexOfScalar(u8, identifier.text, '.')) |dot| {
                    var end = dot;

                    while (end != 0 and std.ascii.isWhitespace(identifier.text[end - 1])) end -= 1;

                    var start = dot + 1;

                    while (start < identifier.text.len and std.ascii.isWhitespace(identifier.text[start])) start += 1;

                    const base = try wrap(parser, .{ .named = .{
                        .text = identifier.text[0..end],
                        .span = .{ .start = identifier.span.start, .end = identifier.span.start + end },
                    } });

                    result = try selection(parser, base, .{
                        .text = identifier.text[start..],
                        .span = .{ .start = identifier.span.start + start, .end = identifier.span.end },
                    });

                    continue;
                }
            }

            const suffix = try grammar.run(grammar.optional(Suffix), parser, "expected a type suffix");

            if (suffix) |kind| {
                result = try wrap(parser, switch (kind) {
                    .optional => .{ .optional = result },
                    .list => .{ .list = result },
                });
            } else if (parser.take(".")) {
                result = try selection(parser, result, try parser.name());
            } else break;
        }

        const operator = parser.current();

        if (parser.take("&")) return wrap(parser, .{ .intersection = .{ .left = result, .right = try parse(parser), .span = operator.span } });

        return result;
    }
    fn selection(parser: *Parser, base: *const ast.Type, identifier: ast.Name) zx.Error!*const ast.Type {
        try parser.expect("(");

        var keys: std.ArrayList(ast.Name) = .empty;

        while (!parser.take(")")) {
            const token = parser.current();

            if (token.kind != .string) return parser.reporter.fail(.syntax, token.span, "expected a type method with static string keys");

            parser.index += 1;
            const span = zx.Span{ .start = token.span.start + 1, .end = token.span.end - 1 };

            try keys.append(parser.allocator, .{ .text = parser.source[span.start..span.end], .span = span });

            if (!parser.at(")")) try parser.expect(",");
        }

        return wrap(parser, .{ .selection = .{ .name = identifier, .base = base, .keys = try keys.toOwnedSlice(parser.allocator) } });
    }
    fn qualifiedName(parser: *Parser) zx.Error!ast.Name {
        const first = try parser.name();
        var span = first.span;

        while (parser.take(".")) span.end = (try parser.name()).span.end;

        return .{ .text = parser.source[span.start..span.end], .span = span };
    }
    fn object(_: *Parser, values: Object.Value) zx.Error!ast.Type {
        return .{ .object = values[1] };
    }
    fn tuple(_: *Parser, values: Tuple.Value) zx.Error!ast.Type {
        return .{ .tuple = values[1] };
    }
    fn group(_: *Parser, values: Group.Value) zx.Error!ast.Type {
        return values[1].*;
    }
    fn named(_: *Parser, values: Named.Value) zx.Error!ast.Type {
        return if (values[1]) |argument| .{ .application = .{ .name = values[0], .argument = argument[1] } } else .{ .named = values[0] };
    }
    fn optional(_: *Parser, _: zx.syntax.Token) zx.Error!SuffixKind {
        return .optional;
    }

    fn list(_: *Parser, _: grammar.sequence(.{ grammar.token("["), grammar.required(grammar.token("]"), "expected ]") }).Value) zx.Error!SuffixKind {
        return .list;
    }
    const FieldRule = struct {
        pub const Value = ast.TypeField;

        pub fn parse(parser: *Parser) zx.Error!grammar.Match(Value) {
            if (parser.at("}")) return .miss;

            const values = try grammar.run(Field, parser, "expected a type field");

            if (values[4] == null and !parser.at("}") and !parser.lineBreak()) return parser.reporter.fail(.syntax, parser.current().span, "expected a comma or newline between type fields");

            return .{ .hit = .{ .name = values[0], .value = if (values[1] != null) try wrap(parser, .{ .optional = values[3] }) else values[3] } };
        }
    };
    fn fields(parser: *Parser) zx.Error![]const ast.TypeField {
        return grammar.run(grammar.many(FieldRule), parser, "expected object fields");
    }
    fn wrap(parser: *Parser, value: ast.Type) zx.Error!*ast.Type {
        const result = try parser.allocator.create(ast.Type);

        result.* = value;

        return result;
    }
};

pub const StringLiteral = struct {
    pub fn decode(allocator: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]const u8 {
        return decodeText(allocator, text, false);
    }
    pub fn decodeTemplate(allocator: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]const u8 {
        return decodeText(allocator, text, true);
    }
    fn decodeText(allocator: std.mem.Allocator, text: []const u8, template: bool) std.mem.Allocator.Error![]const u8 {
        var output: std.ArrayList(u8) = .empty;
        var index: usize = 0;

        while (next(text, &index, template)) |byte| try output.append(allocator, byte);

        return output.toOwnedSlice(allocator);
    }
    pub fn equal(text: []const u8, value: []const u8) bool {
        var source_index: usize = 0;
        var value_index: usize = 0;

        while (next(text, &source_index, false)) |byte| {
            if (value_index == value.len or value[value_index] != byte) return false;

            value_index += 1;
        }

        return value_index == value.len;
    }
    fn next(text: []const u8, index: *usize, template: bool) ?u8 {
        if (index.* == text.len) return null;

        const byte = text[index.*];

        index.* += 1;

        if (template and byte == '\r') {
            if (index.* < text.len and text[index.*] == '\n') index.* += 1;

            return '\n';
        }

        if (byte != '\\' or index.* == text.len) return byte;

        const escaped = text[index.*];

        index.* += 1;

        return switch (escaped) {
            'n' => '\n',
            'r' => '\r',
            't' => '\t',
            else => escaped,
        };
    }
};

pub const Template = struct {
    const Parser = Self;

    pub fn end(source: []const u8, start: usize, reporter: *zx.Reporter, depth: usize) zx.Error!usize {
        if (depth > 256) return reporter.fail(.syntax, .{ .start = start, .end = start + 1 }, "template nesting exceeds 256 levels");

        var offset = start + 1;

        while (offset < source.len) {
            if (source[offset] == '`') return offset + 1;

            if (source[offset] == '\\') {
                if (offset + 1 < source.len and std.mem.indexOfScalar(u8, "\"\\nrt`$", source[offset + 1]) == null) return reporter.fail(.lexical, .{ .start = offset, .end = offset + 2 }, "unsupported template escape");

                offset += @min(@as(usize, 2), source.len - offset);
            } else if (std.mem.startsWith(u8, source[offset..], "${")) {
                offset = try interpolationEnd(source, offset + 2, reporter, depth + 1) + 1;
            } else offset += 1;
        }

        return reporter.fail(.lexical, .{ .start = start, .end = source.len }, "unterminated template string");
    }
    pub fn interpolationEnd(source: []const u8, start: usize, reporter: *zx.Reporter, depth: usize) zx.Error!usize {
        var braces: usize = 0;
        var offset = start;

        while (offset < source.len) {
            const byte = source[offset];

            if (byte == '}' and braces == 0) return offset;
            if (byte == '{') braces += 1;
            if (byte == '}') braces -= 1;

            if (byte == '`') {
                offset = try end(source, offset, reporter, depth + 1);

                continue;
            }

            if (byte == '"') {
                offset += 1;

                while (offset < source.len and source[offset] != '"') : (offset += 1) {
                    if (source[offset] == '\\' and offset + 1 < source.len) offset += 1;
                }
            } else if (std.mem.startsWith(u8, source[offset..], "//")) {
                while (offset < source.len and source[offset] != '\n' and source[offset] != '\r') : (offset += 1) {}
            } else if (std.mem.startsWith(u8, source[offset..], "/*")) {
                const relative = std.mem.indexOf(u8, source[offset + 2 ..], "*/") orelse return reporter.fail(.lexical, .{ .start = offset, .end = source.len }, "unterminated comment in template");

                offset += relative + 3;
            }

            if (offset < source.len) offset += 1;
        }

        return reporter.fail(.lexical, .{ .start = start, .end = source.len }, "unterminated template interpolation");
    }
    pub fn parse(parser: *Parser, token: zx.syntax.Token) zx.Error![]const zx.ast.TemplatePart {
        var parts: std.ArrayList(zx.ast.TemplatePart) = .empty;
        var offset = token.span.start + 1;
        var text_start = offset;

        while (offset < token.span.end - 1) {
            if (parser.source[offset] == '\\') {
                offset += 2;

                continue;
            }

            if (!std.mem.startsWith(u8, parser.source[offset..], "${")) {
                offset += 1;

                continue;
            }

            try parts.append(parser.allocator, .{ .text = parser.source[text_start..offset] });

            const start = offset + 2;
            const finish = try interpolationEnd(parser.source, start, parser.reporter, 0);

            const lexed = @import("lexer").lex(parser.allocator, parser.source[start..finish], parser.reporter) catch |err| {
                if (parser.reporter.diagnostic) |*issue| {
                    issue.span.start += start;
                    issue.span.end += start;
                }

                return err;
            };

            const tokens = try parser.allocator.dupe(zx.syntax.Token, lexed.tokens);

            for (tokens) |*item| {
                item.span.start += start;
                item.span.end += start;
            }

            var nested = Parser{ .allocator = parser.allocator, .source = parser.source, .tokens = tokens, .reporter = parser.reporter, .depth = parser.depth + 1 };
            const parsed = try nested.expression(0);

            if (nested.current().kind != .eof) return parser.reporter.fail(.syntax, nested.current().span, "expected end of template interpolation");
            try parts.append(parser.allocator, .{ .expression = parsed });

            offset = finish + 1;
            text_start = offset;
        }

        try parts.append(parser.allocator, .{ .text = parser.source[text_start .. token.span.end - 1] });

        return parts.toOwnedSlice(parser.allocator);
    }
};

pub const Declarations = struct {
    const Parser = Self;
    const grammar = @import("../frontend.zig").grammar;
    const Name = grammar.reference(ast.Name, Parser.name);
    const Type = grammar.reference(*const ast.Type, Parser.typeNode);
    const Variant = grammar.reference(ast.EnumVariant, enumVariant);
    const TypeDecl = grammar.sequence(.{ grammar.token("export"), grammar.token("type"), Name, grammar.required(grammar.token("="), "expected ="), Type, grammar.reference(void, Parser.endStatement) });
    const EnumDecl = grammar.sequence(.{ grammar.token("export"), grammar.token("enum"), Name, grammar.required(grammar.token("{"), "expected {"), grammar.separated(Variant, ",", "}"), grammar.required(grammar.token("}"), "expected }") });
    pub const Rule = grammar.choice(.{ grammar.map(TypeDecl, ast.Declaration, typeDeclaration), grammar.map(EnumDecl, ast.Declaration, enumDeclaration) });

    fn enumVariant(parser: *Parser) zx.Error!ast.EnumVariant {
        const variant_name = try Parser.name(parser);

        const payload = if (parser.take("(")) blk: {
            const value = try Parser.typeNode(parser);

            try parser.expect(")");

            break :blk value;
        } else null;

        return .{ .name = variant_name, .payload = payload };
    }
    fn typeDeclaration(parser: *Parser, values: TypeDecl.Value) zx.Error!ast.Declaration {
        return .{ .name = values[2], .value = values[4], .span = parser.range(values[0].span.start) };
    }
    fn enumDeclaration(parser: *Parser, values: EnumDecl.Value) zx.Error!ast.Declaration {
        const value = try parser.allocator.create(ast.Type);
        var has_payload = false;

        for (values[4]) |variant| if (variant.payload != null) {
            has_payload = true;

            break;
        };

        if (has_payload) {
            value.* = .{ .tagged_union = values[4] };
        } else {
            const names = try parser.allocator.alloc(ast.Name, values[4].len);

            for (values[4], 0..) |variant, index| names[index] = variant.name;

            value.* = .{ .enumeration = names };
        }

        return .{ .name = values[2], .value = value, .span = parser.range(values[0].span.start) };
    }
};
