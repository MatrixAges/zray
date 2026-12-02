const std = @import("std");
const compiler = @import("compiler");
const allocation_testing = @import("allocation_testing");

fn expectRejected(allocator: std.mem.Allocator, sources: []const compiler.project.Source) !void {
    var result = try compiler.project.analyze(allocator, sources, .{ .entry = "main.zx", .root_dir = "/project" });

    defer result.deinit();

    try std.testing.expect(result.value == .diagnostic);
    try std.testing.expectEqual(.type_mismatch, result.value.diagnostic.code);
}

test "single-scalar object wrapper rejects raw u32 argument" {
    try expectRejected(std.testing.allocator, &.{
        .{ .path = "types.zx", .source = "export type ExprId = { id: u32 }\n" },
        .{ .path = "helper.zx", .source = "import type { ExprId } from \"./types\"\nexport type Input = ExprId\nexport type Output = u32\nexport default function (in: Input): Output { return in.id }\n" },
        .{ .path = "main.zx", .source = "import helper from \"./helper\"\nexport type Input = u32\nexport type Output = u32\nexport default function (in: Input): Output { return helper(in) }\n" },
    });
}

test "u32 parameter rejects single-scalar object wrapper argument" {
    try expectRejected(std.testing.allocator, &.{
        .{ .path = "types.zx", .source = "export type ExprId = { id: u32 }\n" },
        .{ .path = "helper.zx", .source = "export type Input = u32\nexport type Output = u32\nexport default function (in: Input): Output { return in + 1 }\n" },
        .{ .path = "main.zx", .source = "import helper from \"./helper\"\nimport type { ExprId } from \"./types\"\nexport type Input = u32\nexport type Output = u32\nexport default function (in: Input): Output { const id: ExprId = { id: in }\nreturn helper(id) }\n" },
    });
}

test "single-scalar object wrapper rejects differently named scalar wrapper" {
    try expectRejected(std.testing.allocator, &.{
        .{ .path = "types.zx", .source = "export type ExprId = { id: u32 }\nexport type StmtId = { stmt: u32 }\n" },
        .{ .path = "helper.zx", .source = "import type { ExprId } from \"./types\"\nexport type Input = ExprId\nexport type Output = u32\nexport default function (in: Input): Output { return in.id }\n" },
        .{ .path = "main.zx", .source = "import helper from \"./helper\"\nimport type { StmtId } from \"./types\"\nexport type Input = u32\nexport type Output = u32\nexport default function (in: Input): Output { const stmt: StmtId = { stmt: in }\nreturn helper(stmt) }\n" },
    });
}

test "single-scalar object wrapper rejects single-element tuple wrapper" {
    try expectRejected(std.testing.allocator, &.{
        .{ .path = "types.zx", .source = "export type ExprId = { id: u32 }\nexport type SlotTuple = [u32]\n" },
        .{ .path = "helper.zx", .source = "import type { ExprId } from \"./types\"\nexport type Input = ExprId\nexport type Output = u32\nexport default function (in: Input): Output { return in.id }\n" },
        .{ .path = "main.zx", .source = "import helper from \"./helper\"\nimport type { SlotTuple } from \"./types\"\nexport type Input = u32\nexport type Output = u32\nexport default function (in: Input): Output { const slot: SlotTuple = [in]\nreturn helper(slot) }\n" },
    });
}

test "single-enum wrapper enforces nominal isolation across distinct enums with identical members" {
    const sources = [_]compiler.project.Source{
        .{ .path = "left.zx", .source = "export enum LeftKind { First, Second }\nexport type LeftWrapper = { kind: LeftKind }\n" },
        .{ .path = "right.zx", .source = "export enum RightKind { First, Second }\nexport type RightWrapper = { kind: RightKind }\n" },
        .{ .path = "helper.zx", .source = "import type { LeftWrapper } from \"./left\"\nexport type Input = LeftWrapper\nexport type Output = u32\nexport default function (in: Input): Output { return 1 }\n" },
        .{ .path = "main.zx", .source = "import helper from \"./helper\"\nimport { RightKind } from \"./right\"\nimport type { RightWrapper } from \"./right\"\nexport type Input = u32\nexport type Output = u32\nexport default function (in: Input): Output { const wrapped: RightWrapper = { kind: RightKind.First }\nreturn helper(wrapped) }\n" },
    };

    try expectRejected(std.testing.allocator, &sources);
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, expectRejected, .{&sources});
}
