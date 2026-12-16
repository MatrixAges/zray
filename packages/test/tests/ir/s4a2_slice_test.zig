const std = @import("std");
const compiler = @import("compiler");

fn compileZx(allocator: std.mem.Allocator, source: []const u8) ![:0]u8 {
    const result = try compiler.compile(allocator, source, "s4a2_slice_test.zx");

    switch (result) {
        .diagnostic => |issue| {
            defer result.deinit(allocator);
            std.debug.print("unexpected compile diagnostic: {s}\n", .{issue.message});

            return error.TestUnexpectedCompileFailure;
        },
        .source => |code| {
            defer allocator.free(code);

            const zcode = try allocator.allocSentinel(u8, code.len, 0);

            errdefer allocator.free(zcode);
            @memcpy(zcode, code);

            var ast = try std.zig.Ast.parse(allocator, zcode, .{ .mode = .zig });

            defer ast.deinit(allocator);

            if (ast.errors.len != 0) {
                std.debug.print("emitted invalid zig:\n{s}\n", .{zcode});

                return error.TestInvalidEmittedZig;
            }

            return zcode;
        },
    }
}

fn expectAnalyzeFailure(source: []const u8) !void {
    var result = try compiler.project.analyze(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = source },
    }, .{
        .entry = "main.zx",
        .root_dir = "/project",
    });

    defer result.deinit();

    try std.testing.expect(result.value == .diagnostic);
}

fn executeInBody(code: []const u8) []const u8 {
    const start = std.mem.indexOf(u8, code, "pub fn executeIn(").?;

    return code[start..];
}

test "S4-A2a: zero-copy arr.slice(s, e) omits OutOfMemory and keeps IndexOutOfBounds" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { xs: u64[], s: u64, e: u64 }
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.xs.slice(in.s, in.e)
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, executeInBody(code), "IndexOutOfBounds") != null);
    try std.testing.expect(std.mem.indexOf(u8, executeInBody(code), "OutOfMemory") == null);
    try std.testing.expect(std.mem.indexOf(u8, executeInBody(code), "InvalidUtf8Boundary") == null);
}

test "S4-A2a: zero-copy str.slice(s, e) omits OutOfMemory and emits IndexOutOfBounds + InvalidUtf8Boundary" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { text: string, s: u64, e: u64 }
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    return in.text.slice(in.s, in.e)
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, executeInBody(code), "IndexOutOfBounds") != null);
    try std.testing.expect(std.mem.indexOf(u8, executeInBody(code), "InvalidUtf8Boundary") != null);
    try std.testing.expect(std.mem.indexOf(u8, executeInBody(code), "OutOfMemory") == null);
}

test "S4-A2a: legacy 0-arg arr.slice() preserves allocating clone semantics" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { xs: u64[] }
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.xs.slice()
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, executeInBody(code), "OutOfMemory") != null);
}

test "S4-A2a: invalid slice arities are rejected with diagnostics" {
    try expectAnalyzeFailure(
        \\export type Input = { xs: u64[] }
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.xs.slice(1)
        \\}
    );

    try expectAnalyzeFailure(
        \\export type Input = { text: string }
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    return in.text.slice()
        \\}
    );

    try expectAnalyzeFailure(
        \\export type Input = { text: string }
        \\
        \\export type Output = string
        \\
        \\export default function (in: Input): Output {
        \\    return in.text.slice(1)
        \\}
    );
}
