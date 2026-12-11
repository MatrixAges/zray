const std = @import("std");
const compiler = @import("compiler");
const lint = @import("lint");

fn compileProjectAndValidate(
    allocator: std.mem.Allocator,
    sources: []const compiler.project.Source,
) ![:0]u8 {
    var result = try compiler.analyzeProject(allocator, sources, .{ .entry = "main.zx" });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print(
            "unexpected diagnostic ({s}): {s}\n",
            .{ @tagName(result.value.diagnostic.code), result.value.diagnostic.message },
        );

        return error.TestUnexpectedCompileFailure;
    }

    if (try compiler.validateIr(allocator, result.value.ir)) |issue| {
        defer issue.deinit();
        std.debug.print("unexpected IR validation diagnostic ({s}): {s}\n", .{ @tagName(issue.code), issue.message });

        return error.TestInvalidIr;
    }

    const bundle = try compiler.zig.emitBundle(allocator, result.value.ir);

    defer bundle.deinit(allocator);

    const zcode = try allocator.allocSentinel(u8, bundle.source.len, 0);

    @memcpy(zcode, bundle.source);

    var ast = try std.zig.Ast.parse(allocator, zcode, .{ .mode = .zig });

    defer ast.deinit(allocator);

    if (ast.errors.len != 0) {
        std.debug.print("emitted invalid zig:\n{s}\n", .{zcode});

        return error.TestInvalidEmittedZig;
    }

    return zcode;
}

fn compileSingleAndValidate(allocator: std.mem.Allocator, source: []const u8) ![:0]u8 {
    return compileProjectAndValidate(allocator, &.{.{ .path = "main.zx", .source = source }});
}

fn expectTypeMismatch(allocator: std.mem.Allocator, source: []const u8) !void {
    var result = try compiler.analyzeProject(
        allocator,
        &.{.{ .path = "main.zx", .source = source }},
        .{ .entry = "main.zx" },
    );

    defer result.deinit();

    switch (result.value) {
        .ir => {
            std.debug.print("expected type_mismatch diagnostic, but compiled cleanly:\n{s}\n", .{source});

            return error.TestExpectedTypeMismatch;
        },
        .diagnostic => |issue| {
            try std.testing.expectEqual(.type_mismatch, issue.code);
        },
    }
}

fn expectTypeMismatchMessage(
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

    switch (result.value) {
        .ir => {
            std.debug.print("expected type_mismatch containing '{s}', but compiled cleanly:\n{s}\n", .{ expected_substr, source });

            return error.TestExpectedTypeMismatch;
        },
        .diagnostic => |issue| {
            try std.testing.expectEqual(.type_mismatch, issue.code);

            if (std.mem.indexOf(u8, issue.message, expected_substr) == null) {
                std.debug.print(
                    "diagnostic mismatch: expected '{s}', got '{s}'\n",
                    .{ expected_substr, issue.message },
                );

                return error.TestUnexpectedDiagnostic;
            }
        },
    }
}

test "widening: full lossless integer widening lattice in bindings and returns" {
    const allocator = std.testing.allocator;

    const source =
        "export type Input = {\n" ++
        "    b: u8,\n" ++
        "    s: u16,\n" ++
        "    u: u32,\n" ++
        "    i: i32\n" ++
        "}\n\n" ++
        "export type Output = {\n" ++
        "    u8_u16: u16,\n" ++
        "    u8_u32: u32,\n" ++
        "    u8_u64: u64,\n" ++
        "    u8_i32: i32,\n" ++
        "    u8_i64: i64,\n" ++
        "    u16_u32: u32,\n" ++
        "    u16_u64: u64,\n" ++
        "    u16_i32: i32,\n" ++
        "    u16_i64: i64,\n" ++
        "    u32_u64: u64,\n" ++
        "    u32_i64: i64,\n" ++
        "    i32_i64: i64\n" ++
        "}\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const c_u16: u16 = in.b\n" ++
        "    const c_i32: i32 = in.s\n\n" ++
        "    return {\n" ++
        "        u8_u16: c_u16,\n" ++
        "        u8_u32: in.b,\n" ++
        "        u8_u64: in.b,\n" ++
        "        u8_i32: in.b,\n" ++
        "        u8_i64: in.b,\n" ++
        "        u16_u32: in.s,\n" ++
        "        u16_u64: in.s,\n" ++
        "        u16_i32: c_i32,\n" ++
        "        u16_i64: in.s,\n" ++
        "        u32_u64: in.u,\n" ++
        "        u32_i64: in.u,\n" ++
        "        i32_i64: in.i\n" ++
        "    }\n" ++
        "}\n";

    const zig = try compileSingleAndValidate(allocator, source);

    defer allocator.free(zig);

    try std.testing.expect(std.mem.indexOf(u8, zig, "@as(u16,") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig, "@as(u32,") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig, "@as(u64,") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig, "@as(i32,") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig, "@as(i64,") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig, "integer.widen") == null);
}

test "widening: supports indexing, lists, spread overrides, loop updates, optional, and throws" {
    const allocator = std.testing.allocator;

    const main_src =
        "export type Input = {\n" ++
        "    idx32: u32,\n" ++
        "    byte8: u8,\n" ++
        "    xs: u64[],\n" ++
        "    text: string\n" ++
        "}\n\n" ++
        "export type Output = {\n" ++
        "    elem: u64,\n" ++
        "    ch: u8,\n" ++
        "    total: u64,\n" ++
        "    opt?: u64,\n" ++
        "    spread_sum: u64,\n" ++
        "    arr: u64[]\n" ++
        "}\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const elem = in.xs[in.idx32]\n" ++
        "    const ch = in.text[in.byte8]\n" ++
        "    const items: u64[] = [in.byte8, in.idx32, 9]\n" ++
        "    const pushed = items.push(in.idx32)[0]\n" ++
        "    const spliced = pushed.splice(in.byte8, in.idx32, [in.byte8])[0]\n" ++
        "    const sliced = spliced.slice(in.byte8, in.idx32)\n" ++
        "    const updated = sliced.with(in.byte8, in.idx32)\n" ++
        "    const base = { a: 1, b: 2 }\n" ++
        "    const merged: { a: u64, b: u64 } = { ...base, b: in.idx32 }\n" ++
        "    const opt: u64? = in.idx32\n\n" ++
        "    const looped = loop({\n" ++
        "        i: 0,\n" ++
        "        total: 0\n" ++
        "    }, {\n" ++
        "        while: cur => cur.i < 2,\n" ++
        "        next: cur => {\n" ++
        "            cur.i = in.byte8 + 2\n" ++
        "            cur.total += in.idx32\n" ++
        "        },\n" ++
        "        return: cur => cur.total\n" ++
        "    })\n\n" ++
        "    return {\n" ++
        "        elem,\n" ++
        "        ch,\n" ++
        "        total: looped,\n" ++
        "        opt,\n" ++
        "        spread_sum: merged.a + merged.b,\n" ++
        "        arr: updated\n" ++
        "    }\n" ++
        "}\n";

    const zig = try compileSingleAndValidate(allocator, main_src);

    defer allocator.free(zig);

    try std.testing.expect(std.mem.indexOf(u8, zig, "@as(u64,") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig, "integer.widen") == null);

    const direct_return_src =
        "import integers from \"std:integer\"\n\n" ++
        "export type Input = u64\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const narrowed = try! integers.narrow(in)\n\n" ++
        "    return narrowed\n" ++
        "}\n";

    const direct_zig = try compileSingleAndValidate(allocator, direct_return_src);

    defer allocator.free(direct_zig);

    try std.testing.expect(std.mem.indexOf(u8, direct_zig, "@as(u64,") != null);
}

test "widening: widens inlined helper calls, std calls, binary RHS when LHS wider, and constant folding" {
    const allocator = std.testing.allocator;

    const const_src =
        "export const small_u32: u32 = 7\n\n" ++
        "export const small_i32: i32 = -5\n";

    const helper_src =
        "export type Input = u64\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    return in + 1\n" ++
        "}\n";

    const main_src =
        "import bytes from \"std:bytes\"\n\n" ++
        "import { small_u32, small_i32 } from \"./constants\"\n" ++
        "import helper from \"./helper\"\n\n" ++
        "export type Input = {\n" ++
        "    u: u32,\n" ++
        "    s: i32,\n" ++
        "    wide_u: u64,\n" ++
        "    wide_i: i64\n" ++
        "}\n\n" ++
        "export type Output = {\n" ++
        "    helped: u64,\n" ++
        "    repeated: u64,\n" ++
        "    from_rhs: u64,\n" ++
        "    from_signed_rhs: i64,\n" ++
        "    folded_u: u64,\n" ++
        "    folded_i: i64,\n" ++
        "    cmp: bool\n" ++
        "}\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const buf = bytes.repeat(in.u, 65)\n" ++
        "    const helped = helper(in.u)\n" ++
        "    const from_rhs = in.wide_u + in.u\n" ++
        "    const from_signed_rhs = in.wide_i + in.s\n" ++
        "    const cmp = in.wide_u > in.u\n" ++
        "    const folded_u: u64 = small_u32\n" ++
        "    const folded_i: i64 = small_i32\n\n" ++
        "    return {\n" ++
        "        helped,\n" ++
        "        repeated: buf.length,\n" ++
        "        from_rhs,\n" ++
        "        from_signed_rhs,\n" ++
        "        folded_u,\n" ++
        "        folded_i,\n" ++
        "        cmp\n" ++
        "    }\n" ++
        "}\n";

    const zig = try compileProjectAndValidate(allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "helper.zx", .source = helper_src },
        .{ .path = "constants.zx", .source = const_src },
    });

    defer allocator.free(zig);

    try std.testing.expect(std.mem.indexOf(u8, zig, "@as(u64,") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig, "@as(i64,") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig, "integer.widen") == null);
}

test "widening: rejects narrowing, lossy conversions, floats, compound arrays, and optional payloads" {
    const allocator = std.testing.allocator;

    const rejected_cases = [_][]const u8{
        // Narrowing
        "export type Input = u64\n\nexport type Output = u32\n\nexport default function (in: Input): Output {\n    return in\n}\n",
        "export type Input = u32\n\nexport type Output = u16\n\nexport default function (in: Input): Output {\n    return in\n}\n",
        "export type Input = u16\n\nexport type Output = u8\n\nexport default function (in: Input): Output {\n    return in\n}\n",
        "export type Input = i64\n\nexport type Output = i32\n\nexport default function (in: Input): Output {\n    return in\n}\n",
        // Lossy signed/unsigned
        "export type Input = u32\n\nexport type Output = i32\n\nexport default function (in: Input): Output {\n    return in\n}\n",
        "export type Input = i32\n\nexport type Output = u64\n\nexport default function (in: Input): Output {\n    return in\n}\n",
        "export type Input = i32\n\nexport type Output = u32\n\nexport default function (in: Input): Output {\n    return in\n}\n",
        "export type Input = u64\n\nexport type Output = i64\n\nexport default function (in: Input): Output {\n    return in\n}\n",
        "export type Input = i64\n\nexport type Output = u64\n\nexport default function (in: Input): Output {\n    return in\n}\n",
        // Float non-goals
        "export type Input = u32\n\nexport type Output = f64\n\nexport default function (in: Input): Output {\n    return in\n}\n",
        "export type Input = f32\n\nexport type Output = f64\n\nexport default function (in: Input): Output {\n    return in\n}\n",
        // Compound element conversion
        "export type Input = u32[]\n\nexport type Output = u64[]\n\nexport default function (in: Input): Output {\n    return in\n}\n",
        // Optional payload conversion u32? -> u64?
        "export type Input = u32?\n\nexport type Output = u64?\n\nexport default function (in: Input): Output {\n    return in\n}\n",
    };

    for (rejected_cases) |src| {
        try expectTypeMismatch(allocator, src);
    }
}

test "widening: symmetric binary arithmetic and comparisons in both operand orders" {
    const allocator = std.testing.allocator;

    const const_src =
        "export const k32: u32 = 12\n\n" ++
        "export const k64: u64 = 30\n\n" ++
        "export const ks32: i32 = -5\n\n" ++
        "export const ks64: i64 = 10\n";

    const helper_src =
        "export type Input = u64\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    return in\n" ++
        "}\n";

    const main_src =
        "import { k32, k64, ks32, ks64 } from \"./constants\"\n" ++
        "import helperU64 from \"./helper\"\n\n" ++
        "export type Input = {\n" ++
        "    b: u8,\n" ++
        "    s: u16,\n" ++
        "    u: u32,\n" ++
        "    i: i32,\n" ++
        "    wu: u64,\n" ++
        "    wi: i64,\n" ++
        "    xs: u64[],\n" ++
        "    flag: bool\n" ++
        "}\n\n" ++
        "export type Output = {\n" ++
        "    u8_u16: u16,\n" ++
        "    u16_u8: u16,\n" ++
        "    u8_u32: u32,\n" ++
        "    u32_u8: u32,\n" ++
        "    u8_u64: u64,\n" ++
        "    u64_u8: u64,\n" ++
        "    u8_i32: i32,\n" ++
        "    i32_u8: i32,\n" ++
        "    u8_i64: i64,\n" ++
        "    i64_u8: i64,\n" ++
        "    u16_u32: u32,\n" ++
        "    u32_u16: u32,\n" ++
        "    u16_u64: u64,\n" ++
        "    u64_u16: u64,\n" ++
        "    u16_i32: i32,\n" ++
        "    i32_u16: i32,\n" ++
        "    u16_i64: i64,\n" ++
        "    i64_u16: i64,\n" ++
        "    u32_u64: u64,\n" ++
        "    u64_u32: u64,\n" ++
        "    u32_i64: i64,\n" ++
        "    i64_u32: i64,\n" ++
        "    i32_i64: i64,\n" ++
        "    i64_i32: i64,\n" ++
        "    chained: u64,\n" ++
        "    ternary_rhs: u64,\n" ++
        "    expr_rhs: u64,\n" ++
        "    match_rhs: u64,\n" ++
        "    call_rhs: u64,\n" ++
        "    lit_outer: u64,\n" ++
        "    folded_u: u64,\n" ++
        "    folded_i: i64,\n" ++
        "    post_widen: u64,\n" ++
        "    cmp_lt: bool,\n" ++
        "    cmp_len: bool,\n" ++
        "    cmp_eq: bool,\n" ++
        "    cmp_signed: bool\n" ++
        "}\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const u8_u16 = in.b + in.s\n" ++
        "    const u16_u8 = in.s + in.b\n" ++
        "    const u8_u32 = in.b - in.u\n" ++
        "    const u32_u8 = in.u - in.b\n" ++
        "    const u8_u64 = in.b * in.wu\n" ++
        "    const u64_u8 = in.wu * in.b\n" ++
        "    const u8_i32 = in.b + in.i\n" ++
        "    const i32_u8 = in.i + in.b\n" ++
        "    const u8_i64 = in.b + in.wi\n" ++
        "    const i64_u8 = in.wi + in.b\n" ++
        "    const u16_u32 = in.s + in.u\n" ++
        "    const u32_u16 = in.u + in.s\n" ++
        "    const u16_u64 = in.s / 1 + in.wu\n" ++
        "    const u64_u16 = in.wu + in.s\n" ++
        "    const u16_i32 = in.s + in.i\n" ++
        "    const i32_u16 = in.i + in.s\n" ++
        "    const u16_i64 = in.s + in.wi\n" ++
        "    const i64_u16 = in.wi + in.s\n" ++
        "    const u32_u64 = in.u + in.wu\n" ++
        "    const u64_u32 = in.wu + in.u\n" ++
        "    const u32_i64 = in.u + in.wi\n" ++
        "    const i64_u32 = in.wi + in.u\n" ++
        "    const i32_i64 = in.i + in.wi\n" ++
        "    const i64_i32 = in.wi + in.i\n" ++
        "    const chained = in.b + in.s + in.u + in.wu\n" ++
        "    const ternary_rhs = in.u + (in.flag ? in.wu : in.wu)\n" ++
        "    const expr_rhs = in.u + (1 + in.wu)\n\n" ++
        "    const match_rhs = in.u + (match {\n" ++
        "        in.flag => in.wu,\n" ++
        "        _ => in.wu\n" ++
        "    })\n\n" ++
        "    const call_rhs = in.u + helperU64(in.u)\n" ++
        "    const lit_outer = 1 + (in.u + in.wu)\n" ++
        "    const folded_u = k32 + k64\n" ++
        "    const folded_i = ks32 + ks64\n" ++
        "    const post_widen: u64 = in.u + 1\n" ++
        "    const cmp_lt = in.u < in.wu && in.wu > in.u\n" ++
        "    const cmp_len = in.u < in.xs.length && in.xs.length > in.u\n" ++
        "    const cmp_eq = in.b == in.s && in.u != in.wi\n" ++
        "    const cmp_signed = in.i <= in.wi && in.wi >= in.i\n\n" ++
        "    return {\n" ++
        "        u8_u16,\n" ++
        "        u16_u8,\n" ++
        "        u8_u32,\n" ++
        "        u32_u8,\n" ++
        "        u8_u64,\n" ++
        "        u64_u8,\n" ++
        "        u8_i32,\n" ++
        "        i32_u8,\n" ++
        "        u8_i64,\n" ++
        "        i64_u8,\n" ++
        "        u16_u32,\n" ++
        "        u32_u16,\n" ++
        "        u16_u64,\n" ++
        "        u64_u16,\n" ++
        "        u16_i32,\n" ++
        "        i32_u16,\n" ++
        "        u16_i64,\n" ++
        "        i64_u16,\n" ++
        "        u32_u64,\n" ++
        "        u64_u32,\n" ++
        "        u32_i64,\n" ++
        "        i64_u32,\n" ++
        "        i32_i64,\n" ++
        "        i64_i32,\n" ++
        "        chained,\n" ++
        "        ternary_rhs,\n" ++
        "        expr_rhs,\n" ++
        "        match_rhs,\n" ++
        "        call_rhs,\n" ++
        "        lit_outer,\n" ++
        "        folded_u,\n" ++
        "        folded_i,\n" ++
        "        post_widen,\n" ++
        "        cmp_lt,\n" ++
        "        cmp_len,\n" ++
        "        cmp_eq,\n" ++
        "        cmp_signed\n" ++
        "    }\n" ++
        "}\n";

    const zig = try compileProjectAndValidate(allocator, &.{
        .{ .path = "main.zx", .source = main_src },
        .{ .path = "helper.zx", .source = helper_src },
        .{ .path = "constants.zx", .source = const_src },
    });

    defer allocator.free(zig);

    try std.testing.expect(std.mem.indexOf(u8, zig, "@as(u16,") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig, "@as(u32,") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig, "@as(u64,") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig, "@as(i32,") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig, "@as(i64,") != null);
}

test "widening: preserves narrower type for untyped literal binary operands" {
    const allocator = std.testing.allocator;

    const source =
        "export type Input = {\n" ++
        "    b: u8,\n" ++
        "    s: u16,\n" ++
        "    u: u32,\n" ++
        "    i: i32,\n" ++
        "    flag: bool\n" ++
        "}\n\n" ++
        "export type Output = {\n" ++
        "    a: u8,\n" ++
        "    b: u16,\n" ++
        "    c: u32,\n" ++
        "    d: u32,\n" ++
        "    e: i32,\n" ++
        "    f: u32,\n" ++
        "    g: u32,\n" ++
        "    h: u32\n" ++
        "}\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const a: u8 = in.b + 1\n" ++
        "    const b: u16 = in.s + 1\n" ++
        "    const c: u32 = in.u + 1\n" ++
        "    const d: u32 = 1 + in.u\n" ++
        "    const e: i32 = in.i + (-1)\n" ++
        "    const f: u32 = in.u + (1 + 2)\n" ++
        "    const g: u32 = in.u + (in.flag ? 1 : 2)\n\n" ++
        "    const h: u32 = in.u + (match {\n" ++
        "        in.flag => 1,\n" ++
        "        _ => 2\n" ++
        "    })\n\n" ++
        "    return {\n" ++
        "        a,\n" ++
        "        b,\n" ++
        "        c,\n" ++
        "        d,\n" ++
        "        e,\n" ++
        "        f,\n" ++
        "        g,\n" ++
        "        h\n" ++
        "    }\n" ++
        "}\n";

    const zig = try compileSingleAndValidate(allocator, source);

    defer allocator.free(zig);

    try std.testing.expect(std.mem.indexOf(u8, zig, "@as(u64,") == null);
    try std.testing.expect(std.mem.indexOf(u8, zig, "@as(i64,") == null);
}

test "widening: reports actionable integer narrowing diagnostics and rejects incompatible binary peers" {
    const allocator = std.testing.allocator;

    const message_cases = [_]struct {
        src: []const u8,
        substr: []const u8,
    }{
        .{
            .src = "export type Input = u64\n\nexport type Output = u32\n\nexport default function (in: Input): Output {\n    return in\n}\n",
            .substr = "u64 cannot be implicitly narrowed to u32; use integers.narrow(...)",
        },
        .{
            .src = "export type Input = u64\n\nexport type Output = u16\n\nexport default function (in: Input): Output {\n    return in\n}\n",
            .substr = "u64 cannot be implicitly narrowed to u16; use integers.narrowShort(...)",
        },
        .{
            .src = "export type Input = u64\n\nexport type Output = u8\n\nexport default function (in: Input): Output {\n    return in\n}\n",
            .substr = "u64 cannot be implicitly narrowed to u8; use integers.narrowByte(...)",
        },
        .{
            .src = "export type Input = i64\n\nexport type Output = u32\n\nexport default function (in: Input): Output {\n    return in\n}\n",
            .substr = "i64 cannot be implicitly narrowed to u32; use integers.narrowSigned(...)",
        },
        .{
            .src = "export type Input = i64\n\nexport type Output = i32\n\nexport default function (in: Input): Output {\n    return in\n}\n",
            .substr = "i64 cannot be implicitly narrowed to i32; use an explicit narrowing conversion",
        },
        .{
            .src = "export type Input = u64\n\nexport type Output = u32?\n\nexport default function (in: Input): Output {\n    return in\n}\n",
            .substr = "u64 cannot be implicitly narrowed to u32; use integers.narrow(...)",
        },
        .{
            .src = "export type Input = u32\n\nexport type Output = i32\n\nexport default function (in: Input): Output {\n    return in\n}\n",
            .substr = "u32 cannot be implicitly converted to i32; signed and unsigned integer types require an explicit conversion",
        },
        .{
            .src = "export type Input = i32\n\nexport type Output = u64\n\nexport default function (in: Input): Output {\n    return in\n}\n",
            .substr = "i32 cannot be implicitly converted to u64; signed and unsigned integer types require an explicit conversion",
        },
        .{
            .src = "export type Input = {\n    u: u32,\n    i: i32\n}\n\nexport type Output = i32\n\nexport default function (in: Input): Output {\n    return in.u + in.i\n}\n",
            .substr = "signed and unsigned integer types require an explicit conversion",
        },
        .{
            .src = "export type Input = {\n    i: i32,\n    w: u64\n}\n\nexport type Output = u64\n\nexport default function (in: Input): Output {\n    return in.i + in.w\n}\n",
            .substr = "signed and unsigned integer types require an explicit conversion",
        },
        .{
            .src = "export type Input = {\n    u: u64,\n    i: i64\n}\n\nexport type Output = i64\n\nexport default function (in: Input): Output {\n    return in.u + in.i\n}\n",
            .substr = "signed and unsigned integer types require an explicit conversion",
        },
        .{
            .src = "export type Input = {\n    u: u32,\n    i: i32\n}\n\nexport type Output = bool\n\nexport default function (in: Input): Output {\n    return in.u < in.i\n}\n",
            .substr = "signed and unsigned integer types require an explicit conversion",
        },
        .{
            .src = "export type Input = {\n    u: u64,\n    i: i64\n}\n\nexport type Output = bool\n\nexport default function (in: Input): Output {\n    return in.u == in.i\n}\n",
            .substr = "signed and unsigned integer types require an explicit conversion",
        },
    };

    for (message_cases) |case| {
        try expectTypeMismatchMessage(allocator, case.src, case.substr);
    }

    const non_integer_cases = [_][]const u8{
        "export type Input = u32\n\nexport type Output = u32\n\nexport default function (in: Input): Output {\n    return in + \"abc\"\n}\n",
        "export type Input = u32\n\nexport type Output = bool\n\nexport default function (in: Input): Output {\n    return in == true\n}\n",
        "export type Input = u32\n\nexport type Output = bool\n\nexport default function (in: Input): Output {\n    return in == null\n}\n",
        "export type Input = {\n    u: u32,\n    opt?: u32\n}\n\nexport type Output = bool\n\nexport default function (in: Input): Output {\n    return in.u == in.opt\n}\n",
    };

    for (non_integer_cases) |src| {
        try expectTypeMismatch(allocator, src);
    }
}

test "widening: lowers signed and unsigned peer arithmetic and length comparisons with correct @as casts" {
    const allocator = std.testing.allocator;

    const source =
        "export type Input = {\n" ++
        "    s: i32,\n" ++
        "    wide_i: i64,\n" ++
        "    u: u32,\n" ++
        "    xs: u64[]\n" ++
        "}\n\n" ++
        "export type Output = {\n" ++
        "    signed_sum: i64,\n" ++
        "    zero_ext_sum: i64,\n" ++
        "    in_bounds: bool\n" ++
        "}\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    return {\n" ++
        "        signed_sum: in.s + in.wide_i,\n" ++
        "        zero_ext_sum: in.u + in.wide_i,\n" ++
        "        in_bounds: in.u < in.xs.length\n" ++
        "    }\n" ++
        "}\n";

    const zig = try compileSingleAndValidate(allocator, source);

    defer allocator.free(zig);

    if (std.mem.indexOf(u8, zig, "@as(i64,") == null or std.mem.indexOf(u8, zig, "@as(u64,") == null) {
        std.debug.print("unexpected emitted zig for signed/unsigned lowering:\n{s}\n", .{zig});

        return error.TestExpectedEqual;
    }

    try std.testing.expect(std.mem.indexOf(u8, zig, "signed_sum") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig, "zero_ext_sum") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig, "in_bounds") != null);
}

fn collectRedundantWidenWarnings(allocator: std.mem.Allocator, source: []const u8) ![]lint.source.ShortcutWarning {
    var result = try compiler.analyzeProject(allocator, &.{.{ .path = "main.zx", .source = source }}, .{ .entry = "main.zx" });

    defer result.deinit();

    if (result.value == .diagnostic) {
        std.debug.print("unexpected analyzeProject diagnostic ({s}): {s}\n", .{ @tagName(result.value.diagnostic.code), result.value.diagnostic.message });

        return error.TestUnexpectedCompileFailure;
    }

    const program = result.value.ir;
    var out: std.ArrayList(lint.source.ShortcutWarning) = .empty;

    for (try lint.source.collectRedundantWidens(allocator, source, program.expressions, program.body.control.*, program.symbols, program.functions, program.native_modules)) |w| {
        try out.append(allocator, w);
    }

    for (program.functions.expressions, 0..) |exprs, idx| {
        const fname = program.functions.files[idx];
        const base = if (std.mem.indexOfScalar(u8, fname, '#')) |h| fname[0..h] else fname;

        if (!std.mem.eql(u8, base, "main.zx")) continue;

        for (try lint.source.collectRedundantWidens(allocator, source, exprs, program.functions.control[idx], program.functions.symbols[idx], program.functions, program.native_modules)) |w| {
            try out.append(allocator, w);
        }
    }

    return out.toOwnedSlice(allocator);
}

test "redundant-widen: detects redundant std:integer widen* calls across coercion and peer sites" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    const positive_cases = [_]struct { src: []const u8, count: usize, needle: []const u8 }{
        // 1. Array/string indexing
        .{
            .src =
            \\import integers from "std:integer"
            \\
            \\export type Input = {
            \\    xs: u64[],
            \\    i: u32,
            \\    b: u8,
            \\    s: u16,
            \\    txt: string
            \\}
            \\
            \\export type Output = {
            \\    a: u64,
            \\    c: u64,
            \\    d: u8
            \\}
            \\
            \\export default function (in: Input): Output {
            \\    return {
            \\        a: in.xs[integers.widen(in.i)],
            \\        c: in.xs[integers.widenShort(in.s)],
            \\        d: in.txt[integers.widenByte(in.b)]
            \\    }
            \\}
            \\
            ,
            .count = 3,
            .needle = "redundant std:integer.widen",
        },
        // 2. Explicit return coercion & optional return & widenSigned
        .{
            .src =
            \\import integers from "std:integer"
            \\
            \\export type Input = u32
            \\
            \\export type Output = u64?
            \\
            \\export default function (in: Input): Output {
            \\    return integers.widen(in)
            \\}
            \\
            ,
            .count = 1,
            .needle = "redundant std:integer.widen call",
        },
        .{
            .src =
            \\import integers from "std:integer"
            \\
            \\export type Input = u32
            \\
            \\export type Output = i64
            \\
            \\export default function (in: Input): Output {
            \\    return integers.widenSigned(in)
            \\}
            \\
            ,
            .count = 1,
            .needle = "redundant std:integer.widenSigned call",
        },
        // 3. Explicitly type-annotated const (top-level and inside loop next block)
        .{
            .src =
            \\import integers from "std:integer"
            \\
            \\export type Input = u32
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const top: u64 = integers.widen(in)
            \\
            \\    return loop({
            \\        total: top,
            \\        left: 1
            \\    }, {
            \\        while: s => s.left > 0,
            \\        next: s => {
            \\            const step: u64 = integers.widen(in)
            \\            s.total = s.total + step
            \\            s.left = 0
            \\        },
            \\        return: s => s.total
            \\    })
            \\}
            \\
            ,
            .count = 2,
            .needle = "redundant std:integer.widen call",
        },
        // 4. Function call argument & object/tuple literal argument
        .{
            .src =
            \\import integers from "std:integer"
            \\
            \\export type Input = {
            \\    x: u32,
            \\    mask: u64
            \\}
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return takesPair({
            \\        a: integers.widen(in.x),
            \\        pair: [integers.widen(in.x), in.mask]
            \\    })
            \\}
            \\
            \\function takesPair(row: {
            \\    a: u64,
            \\    pair: [u64, u64]
            \\}): u64 {
            \\    return integers.andBits(row.a, row.pair.first)
            \\}
            \\
            ,
            .count = 2,
            .needle = "redundant std:integer.widen call",
        },
        // 5. ListOperation / ListUpdate (.push, .with, .slice)
        .{
            .src =
            \\import integers from "std:integer"
            \\
            \\export type Input = {
            \\    xs: u64[],
            \\    i: u32,
            \\    v: u32
            \\}
            \\
            \\export type Output = u64[]
            \\
            \\export default function (in: Input): Output {
            \\    const a = in.xs.push(integers.widen(in.v))[0]
            \\    const b = a.with(integers.widen(in.i), integers.widen(in.v))
            \\
            \\    return b.slice(integers.widen(in.i), b.length)
            \\}
            \\
            ,
            .count = 4,
            .needle = "redundant std:integer.widen call",
        },
        // 6. Binary peer wide partners & coalesce
        .{
            .src =
            \\import integers from "std:integer"
            \\
            \\export type Input = {
            \\    xs: u64[],
            \\    i: u32,
            \\    w: u64,
            \\    opt?: u64
            \\}
            \\
            \\export type Output = {
            \\    lt: bool,
            \\    gt: bool,
            \\    add_l: u64,
            \\    add_r: u64,
            \\    coal: u64
            \\}
            \\
            \\export default function (in: Input): Output {
            \\    return {
            \\        lt: integers.widen(in.i) < in.xs.length,
            \\        gt: in.xs.length > integers.widen(in.i),
            \\        add_l: in.w + integers.widen(in.i),
            \\        add_r: integers.widen(in.i) + in.w,
            \\        coal: in.opt ?? integers.widen(in.i)
            \\    }
            \\}
            \\
            ,
            .count = 5,
            .needle = "redundant std:integer.widen call",
        },
        // 7. Conditional & Match inside expected return & private function
        .{
            .src =
            \\import integers from "std:integer"
            \\
            \\export enum Tag {
            \\    A,
            \\    B
            \\}
            \\
            \\export type Input = {
            \\    tag: Tag,
            \\    a: u32,
            \\    b: u32,
            \\    flag: bool,
            \\    wide: u64
            \\}
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    const v = pickVal(in.flag, in.a, in.wide)
            \\
            \\    return match in.tag {
            \\        Tag.A => integers.widen(in.b),
            \\        _ => v
            \\    }
            \\}
            \\
            \\function pickVal(flag: bool, x: u32, wide: u64): u64 {
            \\    return flag ? integers.widen(x) : wide
            \\}
            \\
            ,
            .count = 2,
            .needle = "redundant std:integer.widen call",
        },
        // 8. Iteration body field assignment & +=
        .{
            .src =
            \\import integers from "std:integer"
            \\
            \\export type Input = {
            \\    x: u32
            \\}
            \\
            \\export type Output = u64
            \\
            \\export default function (in: Input): Output {
            \\    return loop({
            \\        total: 0 + 0,
            \\        step: 0 + 0,
            \\        rem: 1
            \\    }, {
            \\        while: s => s.rem > 0,
            \\        next: s => {
            \\            s.step = integers.widen(in.x)
            \\            s.total += integers.widen(in.x)
            \\            s.rem = 0
            \\        },
            \\        return: s => s.total + s.step
            \\    })
            \\}
            \\
            ,
            .count = 2,
            .needle = "redundant std:integer.widen call",
        },
    };

    for (positive_cases) |case| {
        const warnings = try collectRedundantWidenWarnings(alloc, case.src);

        try std.testing.expectEqual(case.count, warnings.len);

        for (warnings) |w| {
            try std.testing.expect(std.mem.indexOf(u8, w.message, case.needle) != null);
        }
    }
}

test "redundant-widen: zero false positives on width-changing, unannotated, and dual-widen sites" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const alloc = arena.allocator();

    const negative_src =
        \\import integers from "std:integer"
        \\
        \\export type Input = {
        \\    a: u32,
        \\    b: u32,
        \\    byte_val: u8,
        \\    arm: u64,
        \\    flag: bool
        \\}
        \\
        \\export type Output = {
        \\    sum_lit: u64,
        \\    mul_both: u64,
        \\    add_chain: u64,
        \\    cmp_lit: bool,
        \\    bits: u8,
        \\    flt: f64,
        \\    loop_res: u64,
        \\    obj_v: u64,
        \\    ternary_v: u64,
        \\    mixed: u64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const unannotated = integers.widen(in.a)
        \\    const lit_arith = integers.widen(in.a) + 1
        \\    const lit_mul = integers.widen(in.a) * 1000
        \\    const lit_nested = integers.widen(in.a) + (1 + 2)
        \\    const lit_chain = integers.widen(in.a) + 2 + in.arm
        \\    const dual_add = integers.widen(in.a) + integers.widen(in.b)
        \\    const dual_mul = integers.widen(in.a) * integers.widen(in.b)
        \\    const mixed_peer = integers.widen(in.a) + in.b
        \\    const cmp_lit = integers.widenByte(in.byte_val) < 128
        \\
        \\    const obj = {
        \\        v: integers.widen(in.a)
        \\    }
        \\
        \\    const ternary = in.flag ? integers.widen(in.a) : integers.widen(in.b)
        \\    const clz_bits = integers.widen(in.a).leadingZeros
        \\    const as_f64 = integers.widen(in.a).toF64
        \\
        \\    const loop_res = loop({
        \\        index: integers.widen(in.a),
        \\        left: 1
        \\    }, {
        \\        while: s => s.left > 0,
        \\        next: s => {
        \\            s.index += 1
        \\            s.left = 0
        \\        },
        \\        return: s => s.index
        \\    })
        \\
        \\    return {
        \\        sum_lit: unannotated + lit_arith + lit_mul + lit_nested,
        \\        mul_both: dual_add + dual_mul,
        \\        add_chain: lit_chain,
        \\        cmp_lit,
        \\        bits: clz_bits,
        \\        flt: as_f64,
        \\        loop_res,
        \\        obj_v: obj.v,
        \\        ternary_v: ternary,
        \\        mixed: mixed_peer
        \\    }
        \\}
        \\
    ;

    const warnings = try collectRedundantWidenWarnings(alloc, negative_src);

    if (warnings.len != 0) {
        std.debug.print("unexpected redundant-widen warnings ({d}):\n", .{warnings.len});

        for (warnings) |w| {
            std.debug.print("  {d}..{d}: {s}\n", .{ w.span.start, w.span.end, w.message });
        }

        return error.TestUnexpectedRedundantWidenWarning;
    }
}

test "widening: preserves u64 captured in loop when added to parenthesized u32 arithmetic" {
    const allocator = std.testing.allocator;

    const source =
        "export type Input = {\n" ++
        "    names: u64[],\n" ++
        "    ids: u32[],\n" ++
        "    base: u32,\n" ++
        "    first: u64,\n" ++
        "    limit: u32\n" ++
        "}\n\n" ++
        "export type Output = {\n" ++
        "    offset: u64,\n" ++
        "    row: u64,\n" ++
        "    lit_sum: u32\n" ++
        "}\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const names = in.names.length\n" ++
        "    const first = in.first\n\n" ++
        "    const res = loop({\n" ++
        "        idx: 0,\n" ++
        "        offset: 0,\n" ++
        "        row: 0\n" ++
        "    }, {\n" ++
        "        while: s => s.idx < in.ids.length,\n" ++
        "        next: s => {\n" ++
        "            const id = in.ids[s.idx]\n" ++
        "            s.offset = names + (id - in.base)\n" ++
        "            s.row = first + (in.limit - 1)\n" ++
        "            s.idx += 1\n" ++
        "        },\n" ++
        "        return: s => ({ offset: s.offset, row: s.row })\n" ++
        "    })\n\n" ++
        "    const lit_sum: u32 = 1 + in.base\n\n" ++
        "    return {\n" ++
        "        offset: res.offset,\n" ++
        "        row: res.row,\n" ++
        "        lit_sum\n" ++
        "    }\n" ++
        "}\n";

    const zig = try compileSingleAndValidate(allocator, source);

    defer allocator.free(zig);

    try std.testing.expect(std.mem.indexOf(u8, zig, "@as(u64,") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig, "offset") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig, "lit_sum") != null);
}

test "widening: preserves u64 captured in loop when compared against u32 local" {
    const allocator = std.testing.allocator;

    const source =
        "export type Input = {\n" ++
        "    items: u32[]\n" ++
        "}\n\n" ++
        "export type Output = {\n" ++
        "    eq: bool,\n" ++
        "    gt: bool\n" ++
        "}\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const captured = in.items.length\n\n" ++
        "    return loop({\n" ++
        "        idx: 0,\n" ++
        "        eq: false,\n" ++
        "        gt: false\n" ++
        "    }, {\n" ++
        "        while: s => s.idx < in.items.length,\n" ++
        "        next: s => {\n" ++
        "            const local_u32 = in.items[s.idx]\n" ++
        "            s.eq = captured == local_u32\n" ++
        "            s.gt = captured > local_u32\n" ++
        "            s.idx += 1\n" ++
        "        },\n" ++
        "        return: s => ({ eq: s.eq, gt: s.gt })\n" ++
        "    })\n" ++
        "}\n";

    const zig = try compileSingleAndValidate(allocator, source);

    defer allocator.free(zig);

    try std.testing.expect(std.mem.indexOf(u8, zig, "@as(u64,") != null);
    try std.testing.expect(std.mem.indexOf(u8, zig, "gt") != null);
}
