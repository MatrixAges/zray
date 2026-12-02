const std = @import("std");
const compiler = @import("compiler");

fn expectDiagnostic(sources: []const compiler.project.Source, expected: anytype) !void {
    var result = try compiler.project.analyze(std.testing.allocator, sources, .{ .entry = "main.zx", .root_dir = "/project" });

    defer result.deinit();

    try std.testing.expect(result.value == .diagnostic);

    if (result.value.diagnostic.code != expected) {
        std.debug.print("got {t}: {s}\n", .{ result.value.diagnostic.code, result.value.diagnostic.message });
    }

    try std.testing.expectEqual(expected, result.value.diagnostic.code);
}

test "tagged union accepts valid variants and flat enums" {
    var result = try compiler.project.analyze(std.testing.allocator, &.{
        .{ .path = "types.zx", .source = @embedFile("fixtures/types.zx") },
        .{ .path = "eval_expr.zx", .source = @embedFile("fixtures/eval_expr.zx") },
        .{ .path = "wildcard_score.zx", .source = @embedFile("fixtures/wildcard_score.zx") },
        .{ .path = "op_score.zx", .source = @embedFile("fixtures/op_score.zx") },
        .{ .path = "make_wrapped.zx", .source = @embedFile("fixtures/make_wrapped.zx") },
        .{ .path = "main.zx", .source = @embedFile("fixtures/main.zx") },
    }, .{ .entry = "main.zx", .root_dir = "/project" });

    defer result.deinit();

    if (result.value == .diagnostic) std.debug.print("unexpected: {s}\n", .{result.value.diagnostic.message});
    try std.testing.expect(result.value == .ir);
    try std.testing.expect(try compiler.validateIr(std.testing.allocator, result.value.ir) == null);
}

test "tagged union rejects empty enum declaration" {
    try expectDiagnostic(&.{
        .{ .path = "main.zx", .source = "export enum Empty {}\nexport type Input = u32\nexport type Output = u32\nexport default function (in: Input): Output { return in }\n" },
    }, .type_mismatch);
}

test "tagged union rejects duplicate variant names" {
    try expectDiagnostic(&.{
        .{ .path = "main.zx", .source = "export enum Dup { Literal(u32), Literal(u64) }\nexport type Input = u32\nexport type Output = u32\nexport default function (in: Input): Output { return in }\n" },
    }, .name);
}

test "tagged union rejects void payload" {
    try expectDiagnostic(&.{
        .{ .path = "main.zx", .source = "export enum Bad { Unit(void), Num(u32) }\nexport type Input = u32\nexport type Output = u32\nexport default function (in: Input): Output { return in }\n" },
    }, .type_mismatch);
}

test "tagged union rejects generic task payload type" {
    try expectDiagnostic(&.{
        .{ .path = "main.zx", .source = "export enum Bad { Work(task<u32>), Done }\nexport type Input = u32\nexport type Output = u32\nexport default function (in: Input): Output { return in }\n" },
    }, .unsupported);
}

test "tagged union rejects direct recursive union" {
    try expectDiagnostic(&.{
        .{ .path = "main.zx", .source = "export enum Rec { Base(u32), Next(Rec) }\nexport type Input = u32\nexport type Output = u32\nexport default function (in: Input): Output { return in }\n" },
    }, .type_mismatch);
}

test "tagged union rejects constructor payload type mismatch" {
    try expectDiagnostic(&.{
        .{ .path = "main.zx", .source = "export enum Val { Empty, Num(u64) }\nexport type Input = u64\nexport type Output = Val\nexport default function (in: Input): Output { return Val.Num(\"bad\") }\n" },
    }, .type_mismatch);
}

test "tagged union rejects constructor missing payload or unit with payload" {
    try expectDiagnostic(&.{
        .{ .path = "main.zx", .source = "export enum Val { Empty, Num(u64) }\nexport type Input = u64\nexport type Output = Val\nexport default function (in: Input): Output { return Val.Num }\n" },
    }, .type_mismatch);

    try expectDiagnostic(&.{
        .{ .path = "main.zx", .source = "export enum Val { Empty, Num(u64) }\nexport type Input = u64\nexport type Output = Val\nexport default function (in: Input): Output { return Val.Empty(1) }\n" },
    }, .type_mismatch);
}

test "tagged union match rejects non-exhaustive match without wildcard" {
    try expectDiagnostic(&.{
        .{ .path = "main.zx", .source = "export enum Val { Empty, Num(u64) }\nexport type Input = Val\nexport type Output = u64\nexport default function (in: Input): Output {\n    return match in {\n        Val.Num(v) => v,\n    }\n}\n" },
    }, .type_mismatch);
}

test "tagged union match rejects duplicate variant arm" {
    try expectDiagnostic(&.{
        .{ .path = "main.zx", .source = "export enum Val { Empty, Num(u64) }\nexport type Input = Val\nexport type Output = u64\nexport default function (in: Input): Output {\n    return match in {\n        Val.Empty => 0,\n        Val.Num(a) => a,\n        Val.Num(b) => b,\n    }\n}\n" },
    }, .type_mismatch);
}

test "tagged union match rejects missing payload binding on payload variant" {
    try expectDiagnostic(&.{
        .{ .path = "main.zx", .source = "export enum Val { Empty, Num(u64) }\nexport type Input = Val\nexport type Output = u64\nexport default function (in: Input): Output {\n    return match in {\n        Val.Empty => 0,\n        Val.Num => 1,\n    }\n}\n" },
    }, .type_mismatch);
}

test "tagged union rejects wrong constructor arity and mutually recursive unions" {
    try expectDiagnostic(&.{
        .{ .path = "main.zx", .source = "export enum Val { Empty, Num(u64) }\nexport type Input = u64\nexport type Output = Val\nexport default function (in: Input): Output { return Val.Num(1, 2) }\n" },
    }, .type_mismatch);

    try expectDiagnostic(&.{
        .{ .path = "main.zx", .source = "export enum A { Next(B) }\nexport enum B { Back(A) }\nexport type Input = u32\nexport type Output = u32\nexport default function (in: Input): Output { return in }\n" },
    }, .type_mismatch);
}

test "flat enum preserves missing fallback rejection" {
    try expectDiagnostic(&.{
        .{ .path = "main.zx", .source = "export enum Op { Add, Mul }\nexport type Input = Op\nexport type Output = u32\nexport default function (in: Input): Output {\n    return match in {\n        Op.Add => 1,\n        Op.Mul => 2,\n    }\n}\n" },
    }, .syntax);
}
