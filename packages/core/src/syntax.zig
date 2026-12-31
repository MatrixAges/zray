const std = @import("std");
const Span = @import("source.zig").Span;
pub const borrow = Borrowed;
pub const header = Header;
pub const ContractKind = enum { requires, ensures };

pub const Token = struct {
    kind: enum { identifier, keyword, number, string, char, template, punctuation, eof },
    span: Span,
    pub fn text(self: Token, source: []const u8) []const u8 {
        return source[self.span.start..self.span.end];
    }
};

pub const Lexed = struct {
    tokens: []const Token,
    comments: []const Span,
};

pub const Operator = enum {
    coalesce,
    add,
    subtract,
    multiply,
    divide,
    remainder,
    equal,
    not_equal,
    less,
    less_equal,
    greater,
    greater_equal,
    logical_and,
    logical_or,
    bit_or,
    bit_xor,
    bit_and,
    shift_left,
    shift_right,
    wrap_add,
    wrap_sub,
    sat_sub,
    wrap_mul,
    pub fn parse(text: []const u8) ?Operator {
        for (operators) |rule| {
            if (std.mem.eql(u8, text, rule.spelling)) return rule.operator;
        }

        return null;
    }
    pub fn precedence(self: Operator) u8 {
        for (operators) |rule| {
            if (rule.operator == self) return rule.precedence;
        }

        unreachable;
    }
};

pub const OperatorRule = struct { operator: Operator, spelling: []const u8, precedence: u8 };

pub const operators = [_]OperatorRule{
    .{ .operator = .coalesce, .spelling = "??", .precedence = 1 },
    .{ .operator = .logical_or, .spelling = "||", .precedence = 2 },
    .{ .operator = .logical_and, .spelling = "&&", .precedence = 3 },
    .{ .operator = .equal, .spelling = "==", .precedence = 4 },
    .{ .operator = .not_equal, .spelling = "!=", .precedence = 4 },
    .{ .operator = .less, .spelling = "<", .precedence = 5 },
    .{ .operator = .less_equal, .spelling = "<=", .precedence = 5 },
    .{ .operator = .greater, .spelling = ">", .precedence = 5 },
    .{ .operator = .greater_equal, .spelling = ">=", .precedence = 5 },
    .{ .operator = .bit_or, .spelling = "|", .precedence = 6 },
    .{ .operator = .bit_xor, .spelling = "^", .precedence = 7 },
    .{ .operator = .bit_and, .spelling = "&", .precedence = 8 },
    .{ .operator = .shift_left, .spelling = "<<", .precedence = 9 },
    .{ .operator = .shift_right, .spelling = ">>", .precedence = 9 },
    .{ .operator = .add, .spelling = "+", .precedence = 10 },
    .{ .operator = .subtract, .spelling = "-", .precedence = 10 },
    .{ .operator = .wrap_add, .spelling = "+%", .precedence = 10 },
    .{ .operator = .wrap_sub, .spelling = "-%", .precedence = 10 },
    .{ .operator = .sat_sub, .spelling = "-|", .precedence = 10 },
    .{ .operator = .multiply, .spelling = "*", .precedence = 11 },
    .{ .operator = .divide, .spelling = "/", .precedence = 11 },
    .{ .operator = .remainder, .spelling = "%", .precedence = 11 },
    .{ .operator = .wrap_mul, .spelling = "*%", .precedence = 11 },
};

comptime {
    @setEvalBranchQuota(3000);

    for (std.enums.values(Operator)) |operator| {
        var count: usize = 0;

        for (operators) |rule| {
            if (rule.operator == operator) count += 1;
        }

        if (count != 1) @compileError("every operator must have exactly one grammar rule");
    }

    for (operators, 0..) |rule, index| {
        for (operators[0..index]) |previous| {
            if (std.mem.eql(u8, previous.spelling, rule.spelling)) @compileError("operator spellings must be unique");
        }
    }
}

pub const Borrowed = struct {
    const ast = @import("ast.zig");

    pub fn value(expression: anytype) ExpressionValue(@TypeOf(expression)) {
        if (comptime nativeExpression(@TypeOf(expression))) return expression.value;

        return expression.read();
    }
    fn ExpressionValue(comptime Ref: type) type {
        return if (nativeExpression(Ref)) @FieldType(ast.Expression, "value") else Ref.Value;
    }
    fn nativeExpression(comptime Ref: type) bool {
        return Ref == *const ast.Expression or Ref == *ast.Expression;
    }

    pub fn item(collection: anytype, index: usize) Item(@TypeOf(collection)) {
        return switch (@typeInfo(@TypeOf(collection))) {
            .pointer, .array => collection[index],
            else => collection.at(index),
        };
    }

    fn Item(comptime Collection: type) type {
        return switch (@typeInfo(Collection)) {
            .pointer => |pointer| if (pointer.size == .slice) pointer.child else @typeInfo(pointer.child).array.child,
            .array => |array| array.child,
            else => Collection.Item,
        };
    }
};

pub const Header = struct {
    const ast = @import("ast.zig");

    pub const Import = struct {
        kind: @FieldType(ast.Import, "kind"),
        exported: bool = false,
        wildcard: bool = false,
        path: []const u8,
        span: Span,
    };

    pub const Prefix = ast.Prefix;
    pub const Declaration = struct { name: ast.Name, span: Span };
    pub const Native = struct {
        program: ast.Program,
        pub fn importCount(self: Native) usize {
            return self.program.imports.len;
        }
        pub fn importBindingCount(self: Native) usize {
            var count: usize = 0;

            for (self.program.imports) |*item| count += item.names.len;

            return count;
        }
        pub fn importAt(self: Native, index: usize) Import {
            const item = self.program.imports[index];

            return .{ .kind = item.kind, .exported = item.exported, .wildcard = item.wildcard, .path = item.path, .span = item.span };
        }
        pub fn importNameCount(self: Native, index: usize) usize {
            return self.program.imports[index].names.len;
        }
        pub fn importNameAt(self: Native, index: usize, name: usize) ast.Name {
            return self.program.imports[index].names[name];
        }
        pub fn importSourceAt(self: Native, index: usize, name: usize) ast.Name {
            const item = self.program.imports[index];

            return (if (item.source_names.len == 0) item.names else item.source_names)[name];
        }
        pub fn prefixCount(self: Native) usize {
            return self.program.prefixes.len;
        }
        pub fn prefixAt(self: Native, index: usize) Prefix {
            return self.program.prefixes[index];
        }
        pub fn functionName(self: Native) ?ast.Name {
            return self.program.function_name;
        }
    };
    pub fn span(position: anytype) Span {
        return .{ .start = @intCast(position.start), .end = @intCast(position.end) };
    }
};
