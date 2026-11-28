const std = @import("std");
const zx = @import("zx");
const Parser = @import("parser.zig");
const ast = zx.ast;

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
        result = if (parser.at("-") and parser.lineBreak()) try @import("parser_condition.zig").parse(parser) else try parse(parser, 0);

        try parser.expect(")");
    } else if (parser.take("{")) {
        var fields: std.ArrayList(ast.Field) = .empty;

        while (!parser.take("}")) {
            if (parser.take("...")) {
                const value = try parse(parser, 0);

                try fields.append(parser.allocator, .{ .name = .{ .text = "", .span = value.span }, .value = value, .spread = true });
            } else {
                const keyword = parser.current().kind == .keyword;
                const name = try parser.property();

                if (keyword and !parser.at(":")) return parser.reporter.fail(.syntax, parser.current().span, "expected :");

                const value = if (parser.take(":")) try parse(parser, 0) else try parser.make(name.span.start, .{ .identifier = name });

                try fields.append(parser.allocator, .{ .name = name, .value = value });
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
        result = try parser.make(token.span.start, .{ .template = try @import("template.zig").parse(parser, token) });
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
        const value = if (iteration and items.items.len == 1 and parser.at("{")) try @import("parser_iteration.zig").options(parser) else try parse(parser, 0);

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
        try @import("parser_iteration.zig").body(parser)

    else if (value_block)
        try @import("parser_iteration.zig").valueBody(parser)
    else
        try parse(parser, 0);

    return parser.make(start, .{ .lambda = .{ .parameters = try parameters.toOwnedSlice(parser.allocator), .body = body } });
}

fn isGenericMethod(name: []const u8) bool {
    for ([_][]const u8{ "queryOne", "queryMany", "insert", "update", "delete", "transaction" }) |method| {
        if (std.mem.eql(u8, name, method)) return true;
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
        try parser.expect(",");
    }

    return parser.reporter.fail(.syntax, parser.current().span, "match requires a final _ => result branch");
}
