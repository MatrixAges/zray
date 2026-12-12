const std = @import("std");
const compiler = @import("compiler");

fn expectDiagnostic(
    allocator: std.mem.Allocator,
    source: []const u8,
    expected_substr: []const u8,
) !void {
    var result = try compiler.analyzeProject(
        allocator,
        &.{.{ .path = "main.zx", .source = source }},
        .{ .entry = "main.zx" },
    );

    defer result.deinit();

    if (result.value != .diagnostic) {
        std.debug.print("expected compile diagnostic containing '{s}', but compiled cleanly\n", .{expected_substr});

        return error.TestExpectedCompileError;
    }

    if (std.mem.indexOf(u8, result.value.diagnostic.message, expected_substr) == null) {
        std.debug.print(
            "expected diagnostic containing '{s}', got ({s}): {s}\n",
            .{ expected_substr, @tagName(result.value.diagnostic.code), result.value.diagnostic.message },
        );

        return error.TestUnexpectedDiagnosticMessage;
    }
}

test "generator G1a: parse plain function returning Seq<T>, Output = Seq<T>, private helper, yield and yield ..." {
    const allocator = std.testing.allocator;

    const direct_source =
        \\export type Input = u64
        \\
        \\function helper(limit: u64): Seq<u64> {
        \\    yield limit + 1
        \\}
        \\
        \\export default function (in: Input): Seq<u64> {
        \\    yield in
        \\    yield ...helper(in)
        \\}
        \\
    ;

    var parsed = try compiler.parse(allocator, direct_source, "main.zx");

    defer parsed.deinit();

    try std.testing.expect(parsed.value == .parsed);

    const ast = parsed.value.parsed.ast;

    try std.testing.expect(ast.generator);
    try std.testing.expect(ast.generator_return_type != null);
    try std.testing.expect(ast.private_functions.len == 1);
    try std.testing.expect(ast.private_functions[0].generator);
    try std.testing.expect(ast.private_functions[0].body.statements.len == 1);
    try std.testing.expect(ast.private_functions[0].body.statements[0].value == .yield_value);

    const body = ast.body orelse return error.TestMissingBody;

    try std.testing.expectEqual(@as(usize, 2), body.statements.len);
    try std.testing.expect(body.statements[0].value == .yield_value);
    try std.testing.expect(body.statements[1].value == .yield_all);

    const alias_source =
        \\export type Input = u64
        \\
        \\export type Output = Seq<u64>
        \\
        \\export default function (in: Input): Output {
        \\    yield in
        \\}
        \\
    ;

    var alias_parsed = try compiler.parse(allocator, alias_source, "alias.zx");

    defer alias_parsed.deinit();

    try std.testing.expect(alias_parsed.value == .parsed);
    try std.testing.expect(alias_parsed.value.parsed.ast.generator);
    try std.testing.expect(alias_parsed.value.parsed.ast.generator_return_type != null);
}

test "generator G1a: format preserves function Seq<T>, yield, yield ...expr and is idempotent" {
    const allocator = std.testing.allocator;

    const unformatted =
        \\export type Input = u64
        \\
        \\function helper(n: u64): Seq<u64> {
        \\yield n + 1
        \\}
        \\
        \\export default function (in: Input): Seq<u64> {
        \\yield in
        \\yield ...helper(in)
        \\}
        \\
    ;

    var first = try compiler.format(allocator, unformatted, "main.zx");

    defer first.deinit(allocator);

    if (first == .diagnostic) {
        std.debug.print("unexpected format diagnostic: {s}\n", .{first.diagnostic.message});

        return error.TestUnexpectedFormatError;
    }

    const expected =
        \\export type Input = u64
        \\
        \\export default function (in: Input): Seq<u64> {
        \\    yield in
        \\
        \\    yield ...helper(in)
        \\}
        \\
        \\function helper(n: u64): Seq<u64> {
        \\    yield n + 1
        \\}
        \\
    ;

    try std.testing.expectEqualStrings(expected, first.source);

    var second = try compiler.format(allocator, first.source, "main.zx");

    defer second.deinit(allocator);

    try std.testing.expect(second == .source);
    try std.testing.expectEqualStrings(first.source, second.source);
}

test "generator G1a: diagnostics reject function*, yield*, async, $store, contracts, yield placement, Seq boundary, and yield keyword" {
    const allocator = std.testing.allocator;

    // 1. exported function* rejected
    try expectDiagnostic(
        allocator,
        \\export type Input = u64
        \\
        \\export default function* (in: Input): Seq<u64> {
        \\    yield in
        \\}
        ,
        "function* is not supported",
    );

    // 2. private function* rejected
    try expectDiagnostic(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
        \\
        \\function* helper(n: u64): Seq<u64> {
        \\    yield n
        \\}
        ,
        "function* is not supported",
    );

    // 3. yield* rejected
    try expectDiagnostic(
        allocator,
        \\export type Input = u64
        \\
        \\function helper(n: u64): Seq<u64> {
        \\    yield n
        \\}
        \\
        \\export default function (in: Input): Seq<u64> {
        \\    yield* helper(in)
        \\}
        ,
        "yield* is not supported",
    );

    // 4. async function* rejected
    try expectDiagnostic(
        allocator,
        \\export type Input = u64
        \\
        \\export default async function* (in: Input): Seq<u64> {
        \\    yield in
        \\}
        ,
        "async generators are not supported",
    );

    // 5. async function returning Seq<T> rejected
    try expectDiagnostic(
        allocator,
        \\export type Input = u64
        \\
        \\export default async function (in: Input): Seq<u64> {
        \\    yield in
        \\}
        ,
        "async functions are not supported",
    );

    // 6. generator accessing $store (direct Seq<T>)
    try expectDiagnostic(
        allocator,
        \\export type Input = u64
        \\
        \\export default function (in: Input, { $store }): Seq<u64> {
        \\    yield in
        \\}
        ,
        "generator functions cannot access Store",
    );

    // 7. generator accessing $store via export type Output = Seq<T>
    try expectDiagnostic(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = Seq<u64>
        \\
        \\export default function (in: Input, { $store }): Output {
        \\    yield in
        \\}
        ,
        "generator functions cannot access Store",
    );

    // 8. generator with contracts
    try expectDiagnostic(
        allocator,
        \\export type Input = u64
        \\
        \\export default function (in: Input): Seq<u64>
        \\    requires in > 0
        \\{
        \\    yield in
        \\}
        ,
        "generator functions do not support contracts",
    );

    // 9. generator returning Seq with wrong arity
    try expectDiagnostic(
        allocator,
        \\export type Input = u64
        \\
        \\export default function (in: Input): Seq<u64, u8> {
        \\    yield in
        \\}
        ,
        "generator functions must return Seq<T>",
    );

    // 10. yield outside generator
    try expectDiagnostic(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    yield in
        \\}
        ,
        "yield can only be used inside a generator function",
    );

    // 11. yield inside callback block even inside generator
    try expectDiagnostic(
        allocator,
        \\export type Input = u64[]
        \\
        \\export default function (in: Input): Seq<u64> {
        \\    const xs = in.map(v => {
        \\        yield v
        \\    }).value
        \\
        \\    yield xs.length
        \\}
        ,
        "yield cannot be used inside a callback",
    );

    // 12. Seq<T> in non-Output type declaration rejected
    try expectDiagnostic(
        allocator,
        \\export type Input = u64
        \\
        \\export type Bad = Seq<u64>
        \\
        \\export type Output = Bad
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
        ,
        "Seq<T> can only be used as a generator return type",
    );

    // 13. nested Seq<T> inside Output object rejected
    try expectDiagnostic(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = { s: Seq<u64> }
        \\
        \\export default function (in: Input): Output {
        \\    return { s: in }
        \\}
        ,
        "Seq<T> can only be used as a generator return type",
    );

    // 14. yield is reserved as a keyword and cannot name a private function
    var kw_result = try compiler.parse(
        allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\function yield(x: u64): u64 {
        \\    return x
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
        ,
        "main.zx",
    );

    defer kw_result.deinit();

    try std.testing.expect(kw_result.value == .diagnostic);
}
