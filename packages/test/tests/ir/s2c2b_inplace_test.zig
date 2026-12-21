const std = @import("std");
const compiler = @import("compiler");

fn compileZx(allocator: std.mem.Allocator, source: []const u8) ![:0]u8 {
    const result = try compiler.compile(allocator, source, "s2c2b_inplace_test.zx");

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

fn executeInBody(code: []const u8) []const u8 {
    const start = std.mem.indexOf(u8, code, "pub fn executeIn(").?;

    return code[start..];
}

test "S2-C2b: exclusive filter emits a loop without ArrayListUnmanaged" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { xs: u64[] }
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.xs.push(1).value.filter(x => x.is_positive).value
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "while (") != null);
    try std.testing.expect(std.mem.indexOf(u8, executeInBody(code), "IndexOutOfBounds") == null);
    try std.testing.expect(std.mem.indexOf(u8, code, "ArrayListUnmanaged") == null);
}

test "S2-C2b: aliased or callback-capturing filter avoids mutable casts and ArrayListUnmanaged" {
    const allocator = std.testing.allocator;

    const aliased = try compileZx(allocator,
        \\export type Input = { xs: u64[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const ys = in.xs.push(1).value
        \\    const filtered = ys.filter(x => x.is_positive).value
        \\
        \\    return filtered.length + ys.length
        \\}
    );

    defer allocator.free(aliased);

    try std.testing.expect(std.mem.indexOf(u8, executeInBody(aliased), "@constCast(") == null);
    try std.testing.expect(std.mem.indexOf(u8, aliased, "ArrayListUnmanaged") == null);

    const captured = try compileZx(allocator,
        \\export type Input = { xs: u64[] }
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const ys = in.xs.push(1).value
        \\
        \\    return ys.filter(x => x < ys.length).value
        \\}
    );

    defer allocator.free(captured);

    try std.testing.expect(std.mem.indexOf(u8, executeInBody(captured), "@constCast(") == null);
    try std.testing.expect(std.mem.indexOf(u8, captured, "ArrayListUnmanaged") == null);
}

test "S2-C2b: scalar and SIMD maps omit bounds checks while cross-type and aliased maps avoid mutable casts" {
    const allocator = std.testing.allocator;

    const scalar_map = try compileZx(allocator,
        \\export type Item = { v: u64 }
        \\
        \\export type Input = { xs: Item[] }
        \\
        \\export type Output = Item[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.xs.push({ v: 1 }).value.map(x => ({ v: x.v + 1 })).value
        \\}
    );

    defer allocator.free(scalar_map);

    try std.testing.expect(std.mem.indexOf(u8, executeInBody(scalar_map), "IndexOutOfBounds") == null);

    const simd_in_place = try compileZx(allocator,
        \\export type Input = { xs: u32[] }
        \\
        \\export type Output = u32[]
        \\
        \\export default function (in: Input): Output {
        \\    return copy(in.xs).push(1).value.map(x => x + 3).value
        \\}
    );

    defer allocator.free(simd_in_place);

    try std.testing.expect(std.mem.indexOf(u8, simd_in_place, "@Vector(") != null);
    try std.testing.expect(std.mem.indexOf(u8, simd_in_place, "@splat(") != null);
    try std.testing.expect(std.mem.indexOf(u8, executeInBody(simd_in_place), "IndexOutOfBounds") == null);

    const cross_type = try compileZx(allocator,
        \\export type Input = { xs: u64[] }
        \\
        \\export type Output = bool[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.xs.push(1).value.map(x => x.is_positive).value
        \\}
    );

    defer allocator.free(cross_type);

    try std.testing.expect(std.mem.indexOf(u8, executeInBody(cross_type), "@constCast(") == null);

    const aliased = try compileZx(allocator,
        \\export type Input = { xs: u32[], k: u32 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const ys = copy(in.xs).push(1).value
        \\    const mapped = ys.map(x => x + in.k).value
        \\
        \\    return mapped.length + ys.length
        \\}
    );

    defer allocator.free(aliased);

    try std.testing.expect(std.mem.indexOf(u8, executeInBody(aliased), "@constCast(") == null);
}

test "S2-C2b: exclusive splice shifts in place with copyForwards/copyBackwards while aliased/self-aliased allocate" {
    const allocator = std.testing.allocator;

    const in_place = try compileZx(allocator,
        \\export type Input = { xs: u64[], rep: u64[] }
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.xs.push(1).value.splice(0, 1, in.rep).value
        \\}
    );

    defer allocator.free(in_place);

    try std.testing.expect(std.mem.indexOf(u8, in_place, "copyForwards") != null);
    try std.testing.expect(std.mem.indexOf(u8, in_place, ".dupe(") != null);

    const aliased = try compileZx(allocator,
        \\export type Input = { xs: u64[], rep: u64[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const ys = in.xs
        \\    const out = ys.splice(0, 1, in.rep).value
        \\
        \\    return out.length + ys.length
        \\}
    );

    defer allocator.free(aliased);

    try std.testing.expect(std.mem.indexOf(u8, aliased, "copyForwards") == null);

    const self_aliased = try compileZx(allocator,
        \\export type Input = { xs: u64[] }
        \\
        \\export type Output = u64[]
        \\
        \\export default function (in: Input): Output {
        \\    const ys = in.xs.push(1).value
        \\
        \\    return ys.splice(0, 1, ys).value
        \\}
    );

    defer allocator.free(self_aliased);

    try std.testing.expect(std.mem.indexOf(u8, self_aliased, "copyForwards") == null);
}
