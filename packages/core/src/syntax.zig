const std = @import("std");
const Span = @import("source.zig").Span;
pub const borrow = Borrowed;
pub const header = Header;
pub const ContractKind = enum { requires, ensures };

pub const Token = struct {
    kind: enum { identifier, keyword, number, string, template, punctuation, eof },
    span: Span,
    pub fn text(self: Token, source: []const u8) []const u8 {
        return source[self.span.start..self.span.end];
    }
};

pub const Lexed = struct {
    tokens: []const Token,
    comments: []const Span,
};

pub fn isKeyword(name: []const u8) bool {
    const keywords = [_][]const u8{
        "export", "type", "default", "function", "const", "if",     "else",
        "return", "true", "false",   "import",   "enum",  "switch", "null",
        "let",    "var",  "for",     "while",    "new",   "throw",  "async",
        "await",  "case", "break",   "match",    "try",   "cancel",
    };

    for (keywords) |keyword| {
        if (std.mem.eql(u8, name, keyword)) return true;
    }

    return false;
}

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
    .{ .operator = .add, .spelling = "+", .precedence = 6 },
    .{ .operator = .subtract, .spelling = "-", .precedence = 6 },
    .{ .operator = .multiply, .spelling = "*", .precedence = 7 },
    .{ .operator = .divide, .spelling = "/", .precedence = 7 },
    .{ .operator = .remainder, .spelling = "%", .precedence = 7 },
};

comptime {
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

    pub fn typeKind(reference: anytype) std.meta.Tag(ast.Type) {
        if (@TypeOf(reference) == *const ast.Type or @TypeOf(reference) == *ast.Type) return std.meta.activeTag(reference.*);

        return reference.view.kind(reference.ref);
    }

    pub fn typeChild(reference: anytype) @TypeOf(reference) {
        if (@TypeOf(reference) == *const ast.Type or @TypeOf(reference) == *ast.Type) return switch (reference.*) {
            .optional, .list => |child| child,
            .application => |application| application.argument,
            else => unreachable,
        };

        return .{ .view = reference.view, .ref = reference.view.child(reference.ref) };
    }

    pub fn bindingKind(pattern: anytype) std.meta.Tag(@FieldType(ast.BindingPattern, "value")) {
        if (@TypeOf(pattern) == *const ast.BindingPattern or @TypeOf(pattern) == *ast.BindingPattern) return std.meta.activeTag(pattern.value);

        return pattern.kind();
    }

    pub fn bindingName(pattern: anytype) ast.Name {
        if (@TypeOf(pattern) == *const ast.BindingPattern or @TypeOf(pattern) == *ast.BindingPattern) return pattern.value.name;

        return pattern.name();
    }
    pub fn bindingCount(pattern: anytype) usize {
        if (@TypeOf(pattern) == *const ast.BindingPattern or @TypeOf(pattern) == *ast.BindingPattern) return switch (pattern.value) {
            .name => 0,
            .object => |items| items.len,
            .sequence => |items| items.len,
        };

        return pattern.count();
    }

    pub fn bindingChild(pattern: anytype, index: usize) ?@TypeOf(pattern) {
        if (@TypeOf(pattern) == *const ast.BindingPattern or @TypeOf(pattern) == *ast.BindingPattern) return switch (pattern.value) {
            .object => |fields| fields[index].pattern,
            .sequence => |items| items[index],
            .name => unreachable,
        };

        return pattern.child(index);
    }

    pub fn bindingKey(pattern: anytype, index: usize) ast.Name {
        if (@TypeOf(pattern) == *const ast.BindingPattern or @TypeOf(pattern) == *ast.BindingPattern) return pattern.value.object[index].key;

        return pattern.key(index);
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
        pub fn declarationCount(self: Native) usize {
            return self.program.declarations.len;
        }
        pub fn declarationAt(self: Native, index: usize) Declaration {
            const item = self.program.declarations[index];

            return .{ .name = item.name, .span = item.span };
        }
        pub fn constantCount(self: Native) usize {
            return self.program.constants.len;
        }
        pub fn constantAt(self: Native, index: usize) Declaration {
            const item = self.program.constants[index];

            return .{ .name = item.name, .span = item.span };
        }
        pub fn functionStart(self: Native) usize {
            return self.program.function_start;
        }
        pub fn functionName(self: Native) ?ast.Name {
            return self.program.function_name;
        }

        pub fn hasBody(self: Native) bool {
            return self.program.body != null;
        }
    };
    pub fn span(position: anytype) Span {
        return .{ .start = @intCast(position.start), .end = @intCast(position.end) };
    }
};
