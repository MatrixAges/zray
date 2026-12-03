const std = @import("std");
const zx = @import("zx");
const syntax = zx.syntax.borrow;
pub const arity_message = "object selection requires one static field array";
pub const array_message = "object selection fields must be a string literal array";
pub const literal_message = "object selection fields must be string literals";

const duplicate_message = "duplicate object selection field";

pub fn name(value: []const u8) bool {
    return std.mem.eql(u8, value, "pick") or std.mem.eql(u8, value, "omit");
}

pub fn matches(expression: anytype) bool {
    if (comptime @typeInfo(@TypeOf(expression)) == .@"struct" and @hasDecl(@TypeOf(expression), "isObjectSelection")) {
        return expression.isObjectSelection();
    }

    const value = syntax.value(expression);

    if (value != .call) return false;

    const callee = syntax.value(value.call.callee);

    return callee == .field and name(callee.field.name.text);
}

pub fn validate(expression: anytype) ?zx.Diagnostic {
    return validateAt(expression, 0);
}

pub fn validateAt(expression: anytype, offset: usize) ?zx.Diagnostic {
    if (comptime @typeInfo(@TypeOf(expression)) == .@"struct" and @hasDecl(@TypeOf(expression), "selection")) {
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        return (expression.selection(scratch.allocator(), offset, false) catch unreachable).issue;
    }

    const call = syntax.value(expression).call;

    if (call.type_argument != null or call.arguments.len != offset + 1) return issue(expression.span, arity_message);

    const argument = syntax.item(call.arguments, offset);
    const value = syntax.value(argument);

    if (value != .list) return issue(argument.span, array_message);

    for (0..value.list.len) |index| {
        const key = syntax.item(value.list, index);

        if (syntax.value(key) != .string) return issue(key.span, literal_message);
    }

    return null;
}

pub fn keys(allocator: std.mem.Allocator, expression: anytype, reporter: *zx.Reporter) zx.Error![]const []const u8 {
    return keysAt(allocator, expression, reporter, 0);
}

pub fn keysAt(allocator: std.mem.Allocator, expression: anytype, reporter: *zx.Reporter, offset: usize) zx.Error![]const []const u8 {
    if (comptime @typeInfo(@TypeOf(expression)) == .@"struct" and @hasDecl(@TypeOf(expression), "selection")) {
        const result = try expression.selection(allocator, offset, true);

        if (result.issue) |diagnostic| return reporter.fail(diagnostic.code, diagnostic.span, diagnostic.message);

        return result.names;
    }

    if (validateAt(expression, offset)) |diagnostic| return reporter.fail(diagnostic.code, diagnostic.span, diagnostic.message);

    const values = syntax.value(syntax.item(syntax.value(expression).call.arguments, offset)).list;
    const result = try allocator.alloc([]const u8, values.len);

    for (result, 0..) |*key, index| {
        const source = syntax.item(values, index);
        const text = syntax.value(source).string;

        key.* = try decodeString(allocator, text[1 .. text.len - 1]);

        for (result[0..index]) |previous| {
            if (std.mem.eql(u8, previous, key.*)) return reporter.fail(.name, source.span, duplicate_message);
        }
    }

    return result;
}

fn decodeString(allocator: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]const u8 {
    var output: std.ArrayList(u8) = .empty;
    var index: usize = 0;

    while (index < text.len) {
        const byte = text[index];

        index += 1;

        if (byte == '\\' and index < text.len) {
            const escaped = text[index];

            index += 1;

            try output.append(allocator, switch (escaped) {
                'n' => '\n',
                'r' => '\r',
                't' => '\t',
                else => escaped,
            });
        } else {
            try output.append(allocator, byte);
        }
    }

    return output.toOwnedSlice(allocator);
}

fn issue(span: zx.Span, message: []const u8) zx.Diagnostic {
    return .{ .code = .type_mismatch, .span = span, .message = message };
}
