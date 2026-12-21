const std = @import("std");
const compiler = @import("compiler");

fn compileZx(allocator: std.mem.Allocator, source: []const u8) ![:0]u8 {
    const result = try compiler.compile(allocator, source, "s2c2_bce_test.zx");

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

test "S2-C2a: while-guarded loop induction strips IndexOutOfBounds and emits ptr subscript" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { xs: u64[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const out = loop({ i: 0, sum: 0 }, {
        \\        while: s => s.i < in.xs.length,
        \\        next: s => {
        \\            s.sum += in.xs[s.i]
        \\            s.i += 1
        \\        }
        \\    })
        \\
        \\    return out.sum
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") == null);
    try std.testing.expect(std.mem.indexOf(u8, code, ".ptr)[@intCast(") != null);
}

test "S2-C2a: conjunct loop guard s.ok && s.i < len strips IndexOutOfBounds" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { xs: u64[], limit: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const out = loop({ i: 0, sum: 0, ok: true }, {
        \\        while: s => s.ok && s.i < in.xs.length,
        \\        next: s => {
        \\            s.sum += in.xs[s.i]
        \\            if (s.i > in.limit) {
        \\                s.ok = false
        \\            }
        \\            s.i += 1
        \\        }
        \\    })
        \\
        \\    return out.sum
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") == null);
    try std.testing.expect(std.mem.indexOf(u8, code, ".ptr)[@intCast(") != null);
}

test "S2-C2a: early-exit guard i >= len strips IndexOutOfBounds on post-branch read" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { xs: u64[], i: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    if (in.i >= in.xs.length) {
        \\        return 0
        \\    }
        \\
        \\    return in.xs[in.i]
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") == null);
    try std.testing.expect(std.mem.indexOf(u8, code, ".ptr)[@intCast(") != null);
}

test "S2-C2a: non-empty check len > 0 strips IndexOutOfBounds for 0 and len - 1" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { xs: u64[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    if (in.xs.is_not_empty) {
        \\        return in.xs[0] + in.xs[in.xs.length - 1]
        \\    }
        \\
        \\    return 0
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") == null);
    try std.testing.expect(std.mem.indexOf(u8, code, ".ptr)[@intCast(") != null);
}

test "S2-C2a: static list literal constant index strips IndexOutOfBounds" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const xs = [10, 20, 30]
        \\
        \\    return xs[1] + in
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") == null);
}

test "S2-C2a: nested field projection in.items[s.i].value strips IndexOutOfBounds" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Item = { value: u64 }
        \\
        \\export type Input = { items: Item[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const out = loop({ i: 0, sum: 0 }, {
        \\        while: s => s.i < in.items.length,
        \\        next: s => {
        \\            s.sum += in.items[s.i].value
        \\            s.i += 1
        \\        }
        \\    })
        \\
        \\    return out.sum
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") == null);
    try std.testing.expect(std.mem.indexOf(u8, code, ".ptr)[@intCast(") != null);
}

test "S2-C2a: unchecked index keeps IndexOutOfBounds and emits cold branch hint + ptr subscript" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { xs: u64[], i: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.xs[in.i]
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "@branchHint(.cold);") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, ".ptr)[@intCast(") != null);
}

test "S2-C2a: post-increment before index keeps IndexOutOfBounds" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { xs: u64[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const out = loop({ i: 0, sum: 0 }, {
        \\        while: s => s.i < in.xs.length,
        \\        next: s => {
        \\            s.i += 1
        \\            s.sum += in.xs[s.i]
        \\        }
        \\    })
        \\
        \\    return out.sum
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "@branchHint(.cold);") != null);
}

test "S2-C2a: off-by-one <= length keeps IndexOutOfBounds" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { xs: u64[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const out = loop({ i: 0, sum: 0 }, {
        \\        while: s => s.i <= in.xs.length,
        \\        next: s => {
        \\            s.sum += in.xs[s.i]
        \\            s.i += 1
        \\        }
        \\    })
        \\
        \\    return out.sum
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") != null);
    try std.testing.expect(std.mem.indexOf(u8, code, "@branchHint(.cold);") != null);
}

test "S2-C2a: SIMD integer map with splat scalar and reduce add/mul emit valid Zig" {
    const allocator = std.testing.allocator;

    const add_map = try compileZx(allocator,
        \\export type Input = { xs: u32[] }
        \\
        \\export type Output = u32[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.xs.map(x => x + 3).value
        \\}
    );

    defer allocator.free(add_map);

    try std.testing.expect(std.mem.indexOf(u8, add_map, "@Vector(") != null);
    try std.testing.expect(std.mem.indexOf(u8, add_map, "@splat(") != null);
    try std.testing.expect(std.mem.indexOf(u8, executeInBody(add_map), "IndexOutOfBounds") == null);

    const mul_map = try compileZx(allocator,
        \\export type Input = { xs: u32[] }
        \\
        \\export type Output = u32[]
        \\
        \\export default function (in: Input): Output {
        \\    return in.xs.map(x => x * 2 + 1).value
        \\}
    );

    defer allocator.free(mul_map);

    try std.testing.expect(std.mem.indexOf(u8, mul_map, "@Vector(") != null);
    try std.testing.expect(std.mem.indexOf(u8, mul_map, "@splat(") != null);
    try std.testing.expect(std.mem.indexOf(u8, executeInBody(mul_map), "IndexOutOfBounds") == null);

    const add_code = try compileZx(allocator,
        \\export type Input = { xs: u32[], scale: u32 }
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    const zero: u32 = 0
        \\
        \\    return in.xs.map(x => x + in.scale).value.reduce((acc, x) => acc + x, zero).part
        \\}
    );

    defer allocator.free(add_code);

    try std.testing.expect(std.mem.indexOf(u8, add_code, "while (") != null);
    try std.testing.expect(std.mem.indexOf(u8, executeInBody(add_code), "IndexOutOfBounds") == null);

    const mul_code = try compileZx(allocator,
        \\export type Input = { xs: u32[], bias: u32 }
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    const one: u32 = 1
        \\
        \\    return in.xs.map(x => x + in.bias).value.reduce((acc, x) => acc * x, one).part
        \\}
    );

    defer allocator.free(mul_code);

    try std.testing.expect(std.mem.indexOf(u8, mul_code, "while (") != null);
    try std.testing.expect(std.mem.indexOf(u8, executeInBody(mul_code), "IndexOutOfBounds") == null);
}

test "S2-C2a: unsigned subtraction loop guard len - i >= N strips IndexOutOfBounds within N and keeps it at N" {
    const allocator = std.testing.allocator;

    const safe_code = try compileZx(allocator,
        \\export type Input = { xs: u64[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const out = loop({ i: 0, sum: 0 }, {
        \\        while: s => in.xs.length - s.i >= 4,
        \\        next: s => {
        \\            s.sum += in.xs[s.i] + in.xs[s.i + 3]
        \\            s.i += 4
        \\        }
        \\    })
        \\
        \\    return out.sum
        \\}
    );

    defer allocator.free(safe_code);

    try std.testing.expect(std.mem.indexOf(u8, safe_code, "IndexOutOfBounds") == null);

    const unsafe_code = try compileZx(allocator,
        \\export type Input = { xs: u64[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const out = loop({ i: 0, sum: 0 }, {
        \\        while: s => in.xs.length - s.i >= 4,
        \\        next: s => {
        \\            s.sum += in.xs[s.i + 4]
        \\            s.i += 4
        \\        }
        \\    })
        \\
        \\    return out.sum
        \\}
    );

    defer allocator.free(unsafe_code);

    try std.testing.expect(std.mem.indexOf(u8, unsafe_code, "IndexOutOfBounds") != null);
    try std.testing.expect(std.mem.indexOf(u8, unsafe_code, "@branchHint(.cold);") != null);
}

test "S2-C2a: nested subtraction loop guard with bounded limit strips IndexOutOfBounds" {
    const allocator = std.testing.allocator;

    const safe_code = try compileZx(allocator,
        \\export type Input = { xs: u64[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const out = loop({ pos: 0, sum: 0 }, {
        \\        while: s => in.xs.length - s.pos >= 64,
        \\        next: s => {
        \\            const limit = s.pos + 64
        \\
        \\            const batch = loop({ pos: s.pos, sum: 0 }, {
        \\                while: b => limit - b.pos >= 16,
        \\                next: b => {
        \\                    b.sum += in.xs[b.pos + 15]
        \\                    b.pos += 16
        \\                }
        \\            })
        \\
        \\            s.sum += batch.sum
        \\            s.pos = limit
        \\        }
        \\    })
        \\
        \\    return out.sum
        \\}
    );

    defer allocator.free(safe_code);

    try std.testing.expect(std.mem.indexOf(u8, safe_code, "IndexOutOfBounds") == null);

    const unsafe_code = try compileZx(allocator,
        \\export type Input = { xs: u64[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const out = loop({ pos: 0, sum: 0 }, {
        \\        while: s => in.xs.length - s.pos >= 64,
        \\        next: s => {
        \\            const limit = s.pos + 64
        \\
        \\            const batch = loop({ pos: s.pos, sum: 0 }, {
        \\                while: b => limit - b.pos >= 16,
        \\                next: b => {
        \\                    b.sum += in.xs[b.pos + 16]
        \\                    b.pos += 16
        \\                }
        \\            })
        \\
        \\            s.sum += batch.sum
        \\            s.pos = limit
        \\        }
        \\    })
        \\
        \\    return out.sum
        \\}
    );

    defer allocator.free(unsafe_code);

    try std.testing.expect(std.mem.indexOf(u8, unsafe_code, "IndexOutOfBounds") != null);
    try std.testing.expect(std.mem.indexOf(u8, unsafe_code, "@branchHint(.cold);") != null);
}

test "S2-C2a: non-empty check strips IndexOutOfBounds for len / 2 and len >> 1" {
    const allocator = std.testing.allocator;

    const safe_code = try compileZx(allocator,
        \\export type Input = { xs: u64[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    if (in.xs.is_not_empty) {
        \\        return in.xs[in.xs.length / 2] + in.xs[in.xs.length >> 1]
        \\    }
        \\
        \\    return 0
        \\}
    );

    defer allocator.free(safe_code);

    try std.testing.expect(std.mem.indexOf(u8, safe_code, "IndexOutOfBounds") == null);

    const unsafe_code = try compileZx(allocator,
        \\export type Input = { xs: u64[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in.xs[in.xs.length / 2] + in.xs[in.xs.length >> 1]
        \\}
    );

    defer allocator.free(unsafe_code);

    try std.testing.expect(std.mem.indexOf(u8, unsafe_code, "IndexOutOfBounds") != null);
    try std.testing.expect(std.mem.indexOf(u8, unsafe_code, "@branchHint(.cold);") != null);
}
