const std = @import("std");
const compiler = @import("compiler");
const lint = @import("lint");
const testing = std.testing;

fn reject(body: []const u8, reason: []const u8) !void {
    const allocator = testing.allocator;

    const source = try std.fmt.allocPrint(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {{
        \\    {s}
        \\}}
        \\
    , .{body});

    defer allocator.free(source);

    const result = try compiler.compile(allocator, source, "negative.zx");

    defer result.deinit(allocator);

    try testing.expect(result == .diagnostic);

    if (std.mem.indexOf(u8, result.diagnostic.message, reason) == null) {
        std.debug.print("{s}: expected '{s}', got '{s}'\n", .{ body, reason, result.diagnostic.message });

        return error.WrongDiagnostic;
    }
}

test "bitwise mixing requires explicit parentheses" {
    inline for (.{ "a + b & c", "a & b + c", "a << 2 + 1", "a & b && c", "a && b & c", "a ?? b & 1" }) |expr| {
        try reject("const a = in\n    const b = in\n    const c = in\n\n    return " ++ expr, "without parentheses");
    }
}

test "integer operands, unsigned shifts and unsigned reversal are enforced" {
    inline for (.{ "1.5 & 2.0", "true | false", "1.5 +% 2.5", "1.5 -| 0.5" }) |expr| {
        try reject("return " ++ expr, "integer");
    }

    try reject("const bad = ~true\n\n    return bad ? in : 0", "integer");
    try reject("const bad = ~1.5\n\n    return bad == 0.0 ? in : 0", "integer");
    try reject("const shift: i32 = -1\n\n    return in << shift", "unsigned integer shift amount");
    try reject("const shift: i64 = 1\n\n    return in >> shift", "unsigned integer shift amount");

    inline for (.{ "i32 = -1", "f64 = 1.5", "bool = true" }) |decl| {
        try reject("const x: " ++ decl ++ "\n\n    return x.bit_reverse", "unsigned integer");
    }
}

test "formatting preserves operator tokens and nested closing angles" {
    const allocator = testing.allocator;
    const fixture = @embedFile("sj1_ops.zx");
    const first = try compiler.format(allocator, fixture, "sj1_ops.zx");

    defer first.deinit(allocator);

    try testing.expect(first == .source);
    try testing.expectEqualStrings(fixture, first.source);

    const second = try compiler.format(allocator, first.source, "sj1_ops.zx");

    defer second.deinit(allocator);

    try testing.expect(second == .source);
    try testing.expectEqualStrings(first.source, second.source);

    const warnings = try lint.source.collectSourceShortcuts(allocator, second.source);

    defer allocator.free(warnings);

    try testing.expectEqual(0, warnings.len);
}
