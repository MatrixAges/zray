const std = @import("std");
const compiler = @import("compiler");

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
