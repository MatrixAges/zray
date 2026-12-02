const std = @import("std");
const compiler = @import("compiler");

const fixtures = [_]compiler.project.Source{
    .{ .path = "main.zx", .source = @embedFile("fixtures/main.zx") },
    .{ .path = "types.zx", .source = @embedFile("fixtures/types.zx") },
    .{ .path = "eval_expr.zx", .source = @embedFile("fixtures/eval_expr.zx") },
    .{ .path = "wildcard_score.zx", .source = @embedFile("fixtures/wildcard_score.zx") },
    .{ .path = "op_score.zx", .source = @embedFile("fixtures/op_score.zx") },
    .{ .path = "make_wrapped.zx", .source = @embedFile("fixtures/make_wrapped.zx") },
};

fn verifyEmittedUnion(types_src: []const u8, body_src: []const u8) !void {
    inline for (.{
        .{ types_src, "union(enum)" },
        .{ types_src, "Empty: void" },
        .{ types_src, "Literal: u64" },
        .{ types_src, "Binary:" },
        .{ types_src, "Diagnostic:" },
        .{ types_src, "enum {" },
        .{ body_src, "switch (" },
        .{ body_src, ".Empty =>" },
        .{ body_src, ".Literal => |" },
        .{ body_src, ".Binary => |" },
        .{ body_src, ".Diagnostic => |" },
        .{ body_src, "else =>" },
    }) |check| {
        if (std.mem.indexOf(u8, check[0], check[1]) == null) {
            std.debug.print("missing emitted fragment: {s}\n", .{check[1]});

            return error.MissingEmittedFragment;
        }
    }
}

test "tagged union emits Zig union(enum) and switch payload captures in bundle and standalone output" {
    var analysis = try compiler.project.analyze(std.testing.allocator, &fixtures, .{ .entry = "main.zx", .root_dir = "/project" });

    defer analysis.deinit();

    try std.testing.expect(analysis.value == .ir);
    try std.testing.expect(try compiler.validateIr(std.testing.allocator, analysis.value.ir) == null);

    const bundle = try compiler.zig.emitBundle(std.testing.allocator, analysis.value.ir);

    defer bundle.deinit(std.testing.allocator);

    try verifyEmittedUnion(bundle.types, bundle.source);

    var pure = try compiler.project.analyze(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = "export enum Op { Add, Mul }\nexport type Issue = { line: u32, code: u32 }\nexport enum Expr { Empty, Literal(u64), Binary({ op: Op, left: u32, right: u32 }), Diagnostic(Issue) }\nexport type Input = Expr\nexport type Output = u64\nexport default function (in: Input): Output {\n    return match in {\n        Expr.Empty => 0,\n        Expr.Literal(v) => v,\n        Expr.Binary(node) => match node.op { Op.Add => 1, _ => 2 },\n        Expr.Diagnostic(issue) => 3,\n        _ => 4,\n    }\n}\n" },
    }, .{ .entry = "main.zx", .root_dir = "/project" });

    defer pure.deinit();

    try std.testing.expect(pure.value == .ir);

    const standalone = try compiler.zig.emit(std.testing.allocator, pure.value.ir);

    defer std.testing.allocator.free(standalone);

    try verifyEmittedUnion(standalone, standalone);
}

test "tagged union preserves union(enum) and switch emission across library roundtrip" {
    var analysis = try compiler.project.analyze(std.testing.allocator, &fixtures, .{ .entry = "main.zx", .root_dir = "/project" });

    defer analysis.deinit();

    try std.testing.expect(analysis.value == .ir);

    var library = try compiler.library.link(std.testing.allocator, &.{.{ .name = "run", .analysis = &analysis }});

    defer library.deinit();

    const bytes = try compiler.library.codec.encode(std.testing.allocator, &library);

    defer std.testing.allocator.free(bytes);

    var decoded = try compiler.library.codec.decode(std.testing.allocator, bytes);

    defer decoded.deinit();

    const program = try decoded.module(0);

    try std.testing.expect(try compiler.validateIr(std.testing.allocator, program) == null);

    const bundle = try compiler.zig.emitBundle(std.testing.allocator, program);

    defer bundle.deinit(std.testing.allocator);

    try verifyEmittedUnion(bundle.types, bundle.source);
}
