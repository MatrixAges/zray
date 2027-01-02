const std = @import("std");
const frontend = @import("compiler");
const zx = @import("zx");

fn reject(main: []const u8, dependency: []const u8, code: @FieldType(zx.Diagnostic, "code")) !void {
    var result = try frontend.project.analyze(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main },
        .{ .path = "dep.zx", .source = dependency },
    }, .{ .entry = "main.zx", .root_dir = "/project" });

    defer result.deinit();

    try std.testing.expect(result.value == .diagnostic);
    try std.testing.expectEqual(code, result.value.diagnostic.code);
    try std.testing.expectEqual(@as(?usize, 0), result.value.diagnostic.source_index);
}

test "modules negative: missing dependency" {
    try reject("import type { Value } from \"./absent\"\n export type Result = Value\n", "export type Value = u64\n", .module);
}

test "modules negative: missing exported name" {
    try reject("import type { Missing } from \"./dep\"\n export type Result = Missing\n", "export type Value = u64\n", .module);
}

test "modules negative: value import must be enum" {
    try reject("import { Value } from \"./dep\"\n export type Result = Value\n", "export type Value = u64\n", .module);
}

test "modules negative: default import requires executable" {
    try reject("import compute from \"./dep\"\n export type Input = u64\n export type Output = u64\n export default function (in: Input): Output { return in }", "export type Value = u64\n", .module);
}

test "modules negative: duplicate imported binding" {
    try reject("import type { Value } from \"./dep\"\n import type { Value } from \"./dep\"\n export type Result = Value\n", "export type Value = u64\n", .name);
}

test "modules negative: relative extension rejected" {
    try reject("import type { Value } from \"./dep.zx\"\n export type Result = Value\n", "export type Value = u64\n", .module);
}

test "modules negative: bare path rejected" {
    try reject("import type { Value } from \"dep.zx\"\n export type Result = Value\n", "export type Value = u64\n", .module);
}

test "modules negative: RX import rejected" {
    try reject("import type { Value } from \"./dep.rx\"\n export type Result = Value\n", "export type Value = u64\n", .module);
}

test "modules negative: call missing input" {
    try reject("import compute from \"./dep\"\n export type Input = u64\n export type Output = u64\n export default function (in: Input): Output { return compute() }", "export type Input = u64\n export type Output = u64\n export default function (in: Input): Output { return in }", .type_mismatch);
}

test "modules negative: call excess arguments" {
    try reject("import compute from \"./dep\"\n export type Input = u64\n export type Output = u64\n export default function (in: Input): Output { return compute(in, in) }", "export type Input = u64\n export type Output = u64\n export default function (in: Input): Output { return in }", .type_mismatch);
}

test "modules negative: call wrong input" {
    try reject("import compute from \"./dep\"\n export type Input = u64\n export type Output = u64\n export default function (in: Input): Output { return compute(true) }", "export type Input = u64\n export type Output = u64\n export default function (in: Input): Output { return in }", .type_mismatch);
}

test "modules negative: local value shadows function" {
    try reject("import compute from \"./dep\"\n export type Input = u64\n export type Output = u64\n export default function (in: Input): Output { const compute = 1\n return compute(in) }", "export type Input = u64\n export type Output = u64\n export default function (in: Input): Output { return in }", .type_mismatch);
}

test "modules negative: DX-142 duplicate export function name rejected" {
    try reject(
        \\export function dup(x: u64): u64 { return x }
        \\export function dup(x: u64): u64 { return x + 1 }
    ,
        "",
        .name,
    );
}

test "modules negative: DX-142 export function colliding with default, private, const, type, and re-export rejected" {
    try reject(
        \\export type Input = u64
        \\export type Output = u64
        \\export function compute(x: u64): u64 { return x }
        \\export default function compute(in: Input): Output { return in }
    ,
        "",
        .name,
    );

    try reject(
        \\export function helper(x: u64): u64 { return x }
        \\function helper(x: u64): u64 { return x + 1 }
    ,
        "",
        .name,
    );

    try reject(
        \\export const value: u64 = 1
        \\export function value(x: u64): u64 { return x }
    ,
        "",
        .name,
    );

    try reject(
        \\export type Item = u64
        \\export function Item(x: u64): u64 { return x }
    ,
        "",
        .name,
    );

    try reject(
        \\export { foo } from "./dep"
        \\export function foo(x: u64): u64 { return x }
    ,
        "export const foo: u64 = 1\n",
        .name,
    );
}

test "modules negative: DX-142 unused private helper in multi-export-function module rejected" {
    var result = try frontend.project.analyze(std.testing.allocator, &.{
        .{
            .path = "main.zx",
            .source =
                \\export function a(x: u64): u64 { return x + 1 }
                \\export function b(x: u64): u64 { return x + 2 }
                \\function deadHelper(x: u64): u64 { return x * 2 }
            ,
        },
    }, .{ .entry = "main.zx", .root_dir = "/project" });

    defer result.deinit();

    try std.testing.expect(result.value == .diagnostic);
    try std.testing.expectEqual(.contract, result.value.diagnostic.code);
    try std.testing.expect(std.mem.indexOf(u8, result.value.diagnostic.message, "unused private function") != null);
}

test "modules negative: DX-142 export function returning Seq or Cursor or declaring requires rejected" {
    try reject(
        \\export function gen(x: u64): Seq<u64> {
        \\    yield x
        \\}
    ,
        "",
        .contract,
    );

    try reject(
        \\export function cur(x: u64): Cursor<u64> {
        \\    yield x
        \\}
    ,
        "",
        .contract,
    );

    try reject(
        \\export function checked(x: u64): u64 requires(x > 0) {
        \\    return x
        \\}
    ,
        "",
        .contract,
    );
}

fn rejectMessage(
    main: []const u8,
    code: @FieldType(zx.Diagnostic, "code"),
    expected_substr: []const u8,
    forbidden_substr: ?[]const u8,
) !void {
    var result = try frontend.project.analyze(std.testing.allocator, &.{
        .{ .path = "main.zx", .source = main },
    }, .{ .entry = "main.zx", .root_dir = "/project" });

    defer result.deinit();

    try std.testing.expect(result.value == .diagnostic);
    try std.testing.expectEqual(code, result.value.diagnostic.code);
    try std.testing.expect(std.mem.indexOf(u8, result.value.diagnostic.message, expected_substr) != null);

    if (forbidden_substr) |forbidden| {
        try std.testing.expect(std.mem.indexOf(u8, result.value.diagnostic.message, forbidden) == null);
    }
}

test "modules negative: DX-147 export function name diagnostics identify exported functions" {
    try rejectMessage(
        \\export function $bad(x: u64): u64 { return x }
    ,
        .contract,
        "exported function names",
        "private function",
    );

    try rejectMessage(
        \\export function loop(x: u64): u64 { return x }
    ,
        .name,
        "exported function name",
        "private function",
    );

    try rejectMessage(
        \\export function dup(x: u64): u64 { return x }
        \\export function dup(x: u64): u64 { return x + 1 }
    ,
        .name,
        "duplicate exported function name",
        null,
    );

    try rejectMessage(
        \\export type Input = u64
        \\export type Output = u64
        \\export default function same(in: Input): Output { return in }
        \\export function same(x: u64): u64 { return x }
    ,
        .name,
        "exported function name cannot match default export function",
        null,
    );
}
