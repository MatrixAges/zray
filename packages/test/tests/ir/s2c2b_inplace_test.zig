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

test "S2-C2b: exclusive filter uses in-place two-pointer compaction without ArrayListUnmanaged" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { xs: u64[] }
        \\export type Output = u64[]
        \\export default function (in: Input): Output {
        \\    return in.xs.push(1)[0].filter(x => x > 0)
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "@constCast(") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "ArrayListUnmanaged") == null);
}

test "S2-C2b: aliased or callback-capturing filter keeps fresh ArrayListUnmanaged buffer" {
    const allocator = std.testing.allocator;

    const aliased = try compileZx(allocator,
        \\export type Input = { xs: u64[] }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    const ys = in.xs.push(1)[0]
        \\    const filtered = ys.filter(x => x > 0)
        \\    return filtered.length + ys.length
        \\}
    );

    defer allocator.free(aliased);

    try std.testing.expect(std.mem.indexOf(u8, aliased, "ArrayListUnmanaged") != null);

    const captured = try compileZx(allocator,
        \\export type Input = { xs: u64[] }
        \\export type Output = u64[]
        \\export default function (in: Input): Output {
        \\    const ys = in.xs.push(1)[0]
        \\    return ys.filter(x => x < ys.length)
        \\}
    );

    defer allocator.free(captured);

    try std.testing.expect(std.mem.indexOf(u8, captured, "ArrayListUnmanaged") != null);
}

test "S2-C2b: exclusive same-size map reuses buffer on scalar and SIMD paths while cross-type and aliased allocate" {
    const allocator = std.testing.allocator;

    const scalar_in_place = try compileZx(allocator,
        \\export type Item = { v: u64 }
        \\export type Input = { xs: Item[] }
        \\export type Output = Item[]
        \\export default function (in: Input): Output {
        \\    return in.xs.push({ v: 1 })[0].map(x => { v: x.v + 1 })
        \\}
    );

    defer allocator.free(scalar_in_place);

    try std.testing.expect(std.mem.indexOf(u8, scalar_in_place, "@constCast(") != null);

    const simd_in_place = try compileZx(allocator,
        \\export type Input = { xs: u32[], k: u32 }
        \\export type Output = u32[]
        \\export default function (in: Input): Output {
        \\    return in.xs.push(1)[0].map(x => x + in.k)
        \\}
    );

    defer allocator.free(simd_in_place);

    try std.testing.expect(std.mem.indexOf(u8, simd_in_place, "@Vector(") != null);
    try std.testing.expect(std.mem.indexOf(u8, simd_in_place, "@constCast(") != null);

    const cross_type = try compileZx(allocator,
        \\export type Input = { xs: u64[] }
        \\export type Output = bool[]
        \\export default function (in: Input): Output {
        \\    return in.xs.push(1)[0].map(x => x > 0)
        \\}
    );

    defer allocator.free(cross_type);

    try std.testing.expect(std.mem.indexOf(u8, cross_type, "allocator.alloc(") != null);
    try std.testing.expect(std.mem.indexOf(u8, cross_type, "@constCast(") == null);

    const aliased = try compileZx(allocator,
        \\export type Input = { xs: u32[], k: u32 }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    const ys = in.xs.push(1)[0]
        \\    const mapped = ys.map(x => x + in.k)
        \\    return mapped.length + ys.length
        \\}
    );

    defer allocator.free(aliased);

    try std.testing.expect(std.mem.indexOf(u8, aliased, "allocator.alloc(") != null);
    try std.testing.expect(std.mem.indexOf(u8, aliased, "@constCast(") == null);
}

test "S2-C2b: exclusive splice shifts in place with copyForwards/copyBackwards while aliased/self-aliased allocate" {
    const allocator = std.testing.allocator;

    const in_place = try compileZx(allocator,
        \\export type Input = { xs: u64[], rep: u64[] }
        \\export type Output = u64[]
        \\export default function (in: Input): Output {
        \\    return in.xs.push(1)[0].splice(0, 1, in.rep)[0]
        \\}
    );

    defer allocator.free(in_place);

    try std.testing.expect(std.mem.indexOf(u8, in_place, "copyForwards") != null);
    try std.testing.expect(std.mem.indexOf(u8, in_place, ".dupe(") != null);

    const aliased = try compileZx(allocator,
        \\export type Input = { xs: u64[], rep: u64[] }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    const ys = in.xs.push(1)[0]
        \\    const out = ys.splice(0, 1, in.rep)[0]
        \\    return out.length + ys.length
        \\}
    );

    defer allocator.free(aliased);

    try std.testing.expect(std.mem.indexOf(u8, aliased, "copyForwards") == null);

    const self_aliased = try compileZx(allocator,
        \\export type Input = { xs: u64[] }
        \\export type Output = u64[]
        \\export default function (in: Input): Output {
        \\    const ys = in.xs.push(1)[0]
        \\    return ys.splice(0, 1, ys)[0]
        \\}
    );

    defer allocator.free(self_aliased);

    try std.testing.expect(std.mem.indexOf(u8, self_aliased, "copyForwards") == null);
}
