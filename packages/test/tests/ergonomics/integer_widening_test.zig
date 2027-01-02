const std = @import("std");
const compiler = @import("compiler");

fn compileBundle(
    allocator: std.mem.Allocator,
    sources: []const compiler.project.Source,
) !compiler.zig.Bundle {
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

    return compiler.zig.emitBundle(allocator, result.value.ir);
}

fn compileProjectAndValidate(
    allocator: std.mem.Allocator,
    sources: []const compiler.project.Source,
) ![:0]u8 {
    const bundle = try compileBundle(allocator, sources);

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

    try std.testing.expect(std.mem.indexOf(u8, zig, "@as(u16,") != null or
        std.mem.indexOf(u8, zig, ": u16 = in.b") != null);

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
        "export type Input = {\n    u: u32,\n    opt?: u32\n}\n\nexport type Output = bool\n\nexport default function (in: Input): Output {\n    return in.u < in.opt\n}\n",
        "export type Input = {\n    u: u32,\n    opt?: u32\n}\n\nexport type Output = u32\n\nexport default function (in: Input): Output {\n    return in.u + in.opt\n}\n",
    };

    for (non_integer_cases) |src| {
        try expectTypeMismatch(allocator, src);
    }
}

fn runGeneratedRunner(bundle: compiler.zig.Bundle, checks: []const u8) !void {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "gen.zig", .data = bundle.source });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "types.zig", .data = bundle.types });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "runner.zig", .data = checks });

    const path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(path);

    const run = try std.process.run(allocator, std.testing.io, .{
        .cwd = .{ .path = path },
        .argv = &.{
            "zig",   "test",    "--dep",         "gen",                 "-Mroot=runner.zig",
            "--dep", "zxc_abi", "-Mgen=gen.zig", "-Mzxc_abi=types.zig",
        },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
    });

    defer {
        allocator.free(run.stdout);
        allocator.free(run.stderr);
    }

    if (run.term != .exited or run.term.exited != 0) {
        std.debug.print("generated runner failed:\n{s}\n{s}\n", .{ run.stdout, run.stderr });

        return error.ChildProcessFailed;
    }
}

test "widening: lowers signed and unsigned peer arithmetic and length comparisons with sign and zero extension" {
    const allocator = std.testing.allocator;

    const source =
        "export type Input = {\n" ++
        "    s: i32,\n" ++
        "    byte: u8,\n" ++
        "    short: u16,\n" ++
        "    wide_u: u64,\n" ++
        "    wide_i: i64,\n" ++
        "    u: u32,\n" ++
        "    xs: u64[]\n" ++
        "}\n\n" ++
        "export type Output = {\n" ++
        "    signed_sum: i64,\n" ++
        "    unsigned_sum: u64,\n" ++
        "    zero_ext_sum: i64,\n" ++
        "    in_bounds: bool\n" ++
        "}\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    return {\n" ++
        "        signed_sum: in.s + in.wide_i,\n" ++
        "        unsigned_sum: in.wide_u + in.u + in.short + in.byte,\n" ++
        "        zero_ext_sum: in.u + in.wide_i,\n" ++
        "        in_bounds: in.u < in.xs.length\n" ++
        "    }\n" ++
        "}\n";

    const bundle = try compileBundle(allocator, &.{.{ .path = "main.zx", .source = source }});

    defer bundle.deinit(allocator);

    try runGeneratedRunner(bundle,
        \\const std = @import("std");
        \\const gen = @import("gen");
        \\
        \\test "widening" {
        \\    const out = try gen.executeIn(std.testing.failing_allocator, .{
        \\        .s = -2147483648, .wide_i = 7,
        \\        .byte = 255, .short = 65535, .u = 4294967295, .wide_u = 7, .xs = &.{1},
        \\    });
        \\
        \\    try std.testing.expectEqual(@as(i64, -2147483641), out.signed_sum);
        \\    try std.testing.expectEqual(@as(u64, 4295033092), out.unsigned_sum);
        \\    try std.testing.expectEqual(@as(i64, 4294967302), out.zero_ext_sum);
        \\    try std.testing.expect(!out.in_bounds);
        \\}
    );
}

test "widening: retired std:integer widen* functions are rejected as removed" {
    const allocator = std.testing.allocator;

    const retired_cases = [_][]const u8{
        "import integers from \"std:integer\"\n\nexport type Input = u32\nexport type Output = u64\nexport default function (in: Input): Output { return integers.widen(in) }\n",
        "import integers from \"std:integer\"\n\nexport type Input = u16\nexport type Output = u64\nexport default function (in: Input): Output { return integers.widenShort(in) }\n",
        "import integers from \"std:integer\"\n\nexport type Input = u8\nexport type Output = u64\nexport default function (in: Input): Output { return integers.widenByte(in) }\n",
        "import integers from \"std:integer\"\n\nexport type Input = u32\nexport type Output = i64\nexport default function (in: Input): Output { return integers.widenSigned(in) }\n",
    };

    for (retired_cases) |source| {
        var result = try compiler.analyzeProject(
            allocator,
            &.{.{ .path = "main.zx", .source = source }},
            .{ .entry = "main.zx" },
        );

        defer result.deinit();

        switch (result.value) {
            .ir => return error.TestExpectedRetiredWidenFailure,
            .diagnostic => {},
        }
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

    const bundle = try compileBundle(allocator, &.{.{ .path = "main.zx", .source = source }});

    defer bundle.deinit(allocator);

    try runGeneratedRunner(bundle,
        \\const std = @import("std");
        \\const gen = @import("gen");
        \\
        \\test "widening" {
        \\    const out = try gen.executeIn(std.testing.failing_allocator, .{
        \\        .names = &.{ 1, 2 }, .ids = &.{ 5, 4294967295 }, .base = 1,
        \\        .first = 4294967296, .limit = 3,
        \\    });
        \\
        \\    try std.testing.expectEqual(@as(u64, 4294967296), out.offset);
        \\    try std.testing.expectEqual(@as(u64, 4294967298), out.row);
        \\    try std.testing.expectEqual(@as(u32, 2), out.lit_sum);
        \\}
    );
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

    const bundle = try compileBundle(allocator, &.{.{ .path = "main.zx", .source = source }});

    defer bundle.deinit(allocator);

    try runGeneratedRunner(bundle,
        \\const std = @import("std");
        \\const gen = @import("gen");
        \\
        \\test "widening" {
        \\    const equal = try gen.executeIn(std.testing.failing_allocator, .{ .items = &.{ 0, 2 } });
        \\    const less = try gen.executeIn(std.testing.failing_allocator, .{ .items = &.{4294967295} });
        \\    const greater = try gen.executeIn(std.testing.failing_allocator, .{ .items = &.{0} });
        \\
        \\    try std.testing.expect(equal.eq and !equal.gt);
        \\    try std.testing.expect(!less.eq and !less.gt);
        \\    try std.testing.expect(!greater.eq and greater.gt);
        \\}
    );
}

test "narrowing: proves ternary min/clamp, exact constant subtraction, u8 shift, and ones_count" {
    const allocator = std.testing.allocator;

    const source =
        "export type Input = {\n" ++
        "    x: u64,\n" ++
        "    y: u64,\n" ++
        "    bit: u64,\n" ++
        "    pos: u64,\n" ++
        "    cap: u16\n" ++
        "}\n\n" ++
        "export type Output = {\n" ++
        "    clamped: u8,\n" ++
        "    limit: u16,\n" ++
        "    limit_const: u16,\n" ++
        "    subbed: u8,\n" ++
        "    shifted: u8,\n" ++
        "    pop: u32\n" ++
        "}\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const clamped: u8 = in.x > 60 ? 60 : in.x\n" ++
        "    const w: u64 = in.bit >> 6\n" ++
        "    const limit: u16 = w < in.cap ? w : in.cap\n" ++
        "    const cap_u64: u64 = 65535\n" ++
        "    const limit_const: u16 = w < cap_u64 ? w : cap_u64\n" ++
        "    const subbed: u8 = (in.x & 300) - 50\n" ++
        "    const one_u8: u8 = 1\n" ++
        "    const shifted: u8 = one_u8 << (in.pos & 7)\n" ++
        "    const pop: u32 = in.x.ones_count\n\n" ++
        "    return {\n" ++
        "        clamped,\n" ++
        "        limit,\n" ++
        "        limit_const,\n" ++
        "        subbed,\n" ++
        "        shifted,\n" ++
        "        pop\n" ++
        "    }\n" ++
        "}\n";

    const zig = try compileSingleAndValidate(allocator, source);

    allocator.free(zig);

    const rejected_cases = [_][]const u8{
        "export type Input = { x: u64, y: u64 }\n\nexport type Output = u8\n\nexport default function (in: Input): Output {\n    return in.x > 60 ? in.x : 60\n}\n",
        "export type Input = { x: u64, y: u64 }\n\nexport type Output = u8\n\nexport default function (in: Input): Output {\n    return in.x > 60 ? 60 : in.y\n}\n",
        "export type Input = { x: u64 }\n\nexport type Output = u8\n\nexport default function (in: Input): Output {\n    return (in.x & 511) - 1\n}\n",
    };

    for (rejected_cases) |bad| {
        try expectTypeMismatch(allocator, bad);
    }
}

test "narrowing: proves branch inequality bounds and rejects stale/off-by-one guards" {
    const allocator = std.testing.allocator;

    const field_diff_src =
        "export type Input = {\n" ++
        "    bs32: u32,\n" ++
        "    ae16: u16,\n" ++
        "    w: { cur_start: u32 }\n" ++
        "}\n\n" ++
        "export type Output = {\n" ++
        "    start16: u16,\n" ++
        "    span16: u16\n" ++
        "}\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const ae32: u32 = in.ae16\n\n" ++
        "    if (in.bs32 <= ae32) {\n" ++
        "        if (in.bs32 > in.w.cur_start) {\n" ++
        "            const start16: u16 = in.w.cur_start\n" ++
        "            const span16: u16 = in.bs32 - in.w.cur_start - 1\n\n" ++
        "            return { start16, span16 }\n" ++
        "        }\n" ++
        "    }\n\n" ++
        "    return { start16: 0, span16: 0 }\n" ++
        "}\n";

    const le_widened_src =
        "export type Input = { x: u32, y: u16 }\n\n" ++
        "export type Output = u16\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    if (in.x <= in.y) {\n" ++
        "        return in.x\n" ++
        "    }\n\n" ++
        "    return 0\n" ++
        "}\n";

    const early_return_src =
        "export type Input = u64\n\n" ++
        "export type Output = u8\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    if (in >= 256) {\n" ++
        "        return 0\n" ++
        "    }\n\n" ++
        "    return in\n" ++
        "}\n";

    const else_branch_src =
        "export type Input = u64\n\n" ++
        "export type Output = u8\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    if (in > 255) {\n" ++
        "        return 255\n" ++
        "    } else {\n" ++
        "        return in\n" ++
        "    }\n" ++
        "}\n";

    const positive_cases = [_][]const u8{
        field_diff_src,
        le_widened_src,
        early_return_src,
        else_branch_src,
    };

    for (positive_cases) |src| {
        const zig = try compileSingleAndValidate(allocator, src);

        allocator.free(zig);
    }

    const stale_loop_state_src =
        "export type Input = { init: u64, next: u64 }\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    return loop({ x: in.init, out: 0, done: false }, {\n" ++
        "        while: s => !s.done,\n" ++
        "        next: s => {\n" ++
        "            if (s.x < 256) {\n" ++
        "                s.x = in.next\n" ++
        "                const y: u8 = s.x\n\n" ++
        "                s.out = y\n" ++
        "            }\n\n" ++
        "            s.done = true\n" ++
        "        },\n" ++
        "        return: s => s.out\n" ++
        "    })\n" ++
        "}\n";

    const stale_mut_proj_src =
        "export type Input = { init: u64, next: u64 }\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    return loop({ out: 0, done: false }, {\n" ++
        "        while: s => !s.done,\n" ++
        "        next: s => {\n" ++
        "            const box = { x: in.init }\n\n" ++
        "            mut cur = box\n\n" ++
        "            if (cur.x < 256) {\n" ++
        "                cur.x = in.next\n" ++
        "                const y: u8 = cur.x\n\n" ++
        "                s.out = y\n" ++
        "            }\n\n" ++
        "            s.done = true\n" ++
        "        },\n" ++
        "        return: s => s.out\n" ++
        "    })\n" ++
        "}\n";

    const off_by_one_src =
        "export type Input = u64\n\n" ++
        "export type Output = u8\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    if (in <= 256) {\n" ++
        "        const y: u8 = in\n\n" ++
        "        return y\n" ++
        "    }\n\n" ++
        "    return 0\n" ++
        "}\n";

    const stale_top_level_mut_src =
        "export type Input = { init: u64, next: u64 }\n\n" ++
        "export type Output = u8\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    mut x: u64 = in.init\n\n" ++
        "    if (x < 256) {\n" ++
        "        x = in.next\n\n" ++
        "        return x\n" ++
        "    }\n\n" ++
        "    return 0\n" ++
        "}\n";

    const stale_deep_rhs_limit_src =
        "export type Input = { a: u64, init: u64 }\n\n" ++
        "export type Output = u8\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    mut b: u64 = in.init\n\n" ++
        "    if (in.a < ((((b + b) + (b + b)) + ((b + b) + (b + b))) + (((b + b) + (b + b)) + ((b + b) + (b + b)))) + ((((b + b) + (b + b)) + ((b + b) + (b + b))) + (((b + b) + (b + b)) + ((b + b) + (b + b))))) {\n" ++

        "        b = 1\n\n" ++
        "        if (b < 7) {\n" ++
        "            const y: u8 = in.a\n\n" ++
        "            return y\n" ++
        "        }\n" ++
        "    }\n\n" ++
        "    return 0\n" ++
        "}\n";

    const negative_cases = [_][]const u8{
        stale_loop_state_src,
        stale_mut_proj_src,
        stale_top_level_mut_src,
        stale_deep_rhs_limit_src,
        off_by_one_src,
    };

    for (negative_cases) |bad| {
        try expectTypeMismatch(allocator, bad);
    }
}

test "narrowing: propagates outer guard on captured limit into loop body and rejects unguarded loop" {
    const allocator = std.testing.allocator;

    const guarded_src =
        "export type Input = u64\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const limit = in\n\n" ++
        "    if (limit >= 256) {\n" ++
        "        return 0\n" ++
        "    }\n\n" ++
        "    const zero_u64: u64 = 0\n\n" ++
        "    return loop({ c: 0, acc: zero_u64 }, {\n" ++
        "        while: s => s.c < limit,\n" ++
        "        next: s => {\n" ++
        "            const byte: u8 = s.c\n\n" ++
        "            s.acc += byte\n" ++
        "            s.c += 1\n" ++
        "        },\n" ++
        "        return: s => s.acc\n" ++
        "    })\n" ++
        "}\n";

    const bundle = try compileBundle(allocator, &.{.{ .path = "main.zx", .source = guarded_src }});

    defer bundle.deinit(allocator);

    try runGeneratedRunner(bundle,
        \\const std = @import("std");
        \\const gen = @import("gen");
        \\
        \\test "narrowing captured limit" {
        \\    try std.testing.expectEqual(@as(u64, 10), try gen.executeIn(std.testing.failing_allocator, 5));
        \\    try std.testing.expectEqual(@as(u64, 0), try gen.executeIn(std.testing.failing_allocator, 256));
        \\}
    );

    const unguarded_src =
        "export type Input = u64\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const limit = in\n" ++
        "    const zero_u64: u64 = 0\n\n" ++
        "    return loop({ c: 0, acc: zero_u64 }, {\n" ++
        "        while: s => s.c < limit,\n" ++
        "        next: s => {\n" ++
        "            const byte: u8 = s.c\n\n" ++
        "            s.acc += byte\n" ++
        "            s.c += 1\n" ++
        "        },\n" ++
        "        return: s => s.acc\n" ++
        "    })\n" ++
        "}\n";

    try expectTypeMismatch(allocator, unguarded_src);
}
