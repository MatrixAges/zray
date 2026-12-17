const std = @import("std");
const compiler = @import("compiler");
const lint = @import("lint");
const testing = std.testing;

const fixture =
    \\export type Input = Vec<u8, 16>
    \\
    \\export type Output = Vec<u8, 16>
    \\
    \\export default function (in: Input): Output {
    \\    const v: Vec<u8, 16> = Vec.splat(7)
    \\
    \\    return in.gt(v).select(in, v)
    \\}
    \\
;

test "formatting vector types, splats and chained methods is idempotent" {
    const allocator = testing.allocator;
    const first = try compiler.format(allocator, fixture, "vector.zx");

    defer first.deinit(allocator);

    try testing.expect(first == .source);
    try testing.expectEqualStrings(fixture, first.source);

    const second = try compiler.format(allocator, first.source, "vector.zx");

    defer second.deinit(allocator);

    try testing.expect(second == .source);
    try testing.expectEqualStrings(first.source, second.source);

    const warnings = try lint.source.collectSourceShortcuts(allocator, second.source);

    defer allocator.free(warnings);

    try testing.expectEqual(0, warnings.len);

    const result = try compiler.compile(allocator, second.source, "vector.zx");

    defer result.deinit(allocator);

    try testing.expect(result == .source);
}

fn reject(comptime input: []const u8, comptime body: []const u8, reason: []const u8) !void {
    const source = "export type Input = " ++ input ++ "\n\n" ++
        "export type Output = u8\n\n" ++
        "export default function (in: Input): Output {\n    " ++ body ++ "\n}\n";

    const result = try compiler.compile(testing.allocator, source, "negative.zx");

    defer result.deinit(testing.allocator);
    errdefer std.debug.print("{s}\nexpected {s}\n", .{ source, reason });

    try testing.expect(result == .diagnostic);
    try testing.expect(std.mem.indexOf(u8, result.diagnostic.message, reason) != null);
}

test "vector type arguments, element types and lane counts" {
    inline for (.{ "Vec<u8, 3>", "Vec<u8, 128>" }) |input|
        try reject(input, "return in[0]", "Vec lane count");

    inline for (.{ "Vec<string, 4>", "Vec<void, 4>" }) |input|
        try reject(input, "return in[0]", "Vec element type");

    inline for (.{ "Vec<u8>", "Vec<u8, 4, 4>" }) |input|
        try reject(input, "return in[0]", "requires 2 type arguments");
}

test "vector literal, select, splat and constant index diagnostics" {
    const input = "Vec<u8, 16>";

    try reject(input, "const v: Vec<u8, 4> = [\n        1,\n        2\n    ]\n\n    return v[0]", "vector literal length");
    try reject(input, "return in.select(in, in)[0]", "select requires a boolean vector");
    try reject(input, "const v: Vec<u8, 4> = Vec.splat(1)\n\n    return in.eq(in).select(in, v)[0]", "expression type does not match its context");
    try reject(input, "const v = Vec.splat(1)\n\n    return v[0]", "Vec.splat requires a vector target type");
    try reject(input, "return in[16]", "vector index is out of bounds");
}
