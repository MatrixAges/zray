const std = @import("std");
const compiler = @import("compiler");

fn stripWhitespace(allocator: std.mem.Allocator, text: []const u8) ![]u8 {
    var result: std.ArrayList(u8) = .empty;

    for (text) |byte| if (!std.ascii.isWhitespace(byte)) {
        try result.append(allocator, byte);
    };

    return result.toOwnedSlice(allocator);
}

test "style: formatting is idempotent and preserves comments and tokens" {
    const input = "export type Input = u64\nexport type Output = u64\nexport default function (in: Input): Output {\n\n const first = in // keep this comment\n\n const second = first + 1\n return second\n\n}\n";
    const first = try compiler.format(std.testing.allocator, input, "format.zx");

    defer first.deinit(std.testing.allocator);

    try std.testing.expect(first == .source);

    const second = try compiler.format(std.testing.allocator, first.source, "format.zx");

    defer second.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings(first.source, second.source);

    const original = try stripWhitespace(std.testing.allocator, input);

    defer std.testing.allocator.free(original);

    const formatted = try stripWhitespace(std.testing.allocator, first.source);

    defer std.testing.allocator.free(formatted);

    try std.testing.expectEqualStrings(original, formatted);
    try std.testing.expect(std.mem.indexOf(u8, first.source, "// keep this comment") != null);
}

test "style: a pure type file does not need an extra blank line at EOF" {
    const source = "export type Value = u64\n";
    const result = try compiler.format(std.testing.allocator, source, "types.zx");

    defer result.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings(source, result.source);
}

test "style: naming checks reach callback and destructuring bindings" {
    for ([_][]const u8{
        "return loop(in, {while: BadName => false, next: current => current})\n",
        "const values = in.clone()\n const [BadName, _] = values.pop()\n return BadName\n",
    }) |body| {
        const source = try std.fmt.allocPrint(std.testing.allocator, "export type Input = u64[]\n export type Output = u64[]\n export default function (in: Input): Output {{ {s} }}", .{body});

        defer std.testing.allocator.free(source);

        const result = try compiler.compile(std.testing.allocator, source, "naming.zx");

        defer result.deinit(std.testing.allocator);

        try std.testing.expect(result == .diagnostic);
        try std.testing.expectEqualStrings("naming", @tagName(result.diagnostic.code));
    }
}

fn compileAllocationFailures(allocator: std.mem.Allocator) !void {
    const result = try compiler.compile(allocator, "export type Input = u64[]\n\nexport type Output = u64[]\n\nexport default function (in: Input): Output {\n    const values: u64[] = []\n\n    return loop({\n        source: in,\n        index: 0,\n        values\n    }, {\n        while: current => current.index < current.source.length,\n        next: current => {\n            current.values = current.values.push(current.source[current.index] + 1)[0]\n            current.index += 1\n        },\n        return: current => current.values\n    })\n}\n", "memory.zx");

    defer result.deinit(allocator);

    try std.testing.expect(result == .source);
}

test "integration: compilation frees all allocations at every failure point" {
    var vtable = std.testing.allocator.vtable.*;
    vtable.resize = std.mem.Allocator.noResize;
    vtable.remap = std.mem.Allocator.noRemap;
    const allocator: std.mem.Allocator = .{ .ptr = std.testing.allocator.ptr, .vtable = &vtable };

    try std.testing.checkAllAllocationFailures(allocator, compileAllocationFailures, .{});
}

test "style: checkAndFormatSource validates and formats in a single pass" {
    const unformatted = "import b from \"./b\"\nimport a from \"./a\"\nexport type Input = u64\nexport type Output = u64\nexport default function (in: Input): Output {\nconst first = in + 1 // keep\nconst second = first + 2\nreturn second\n}\n";
    const combined = try compiler.checkAndFormatSource(std.testing.allocator, unformatted, "sample.zx");

    defer combined.deinit(std.testing.allocator);

    const direct = try compiler.format(std.testing.allocator, unformatted, "sample.zx");

    defer direct.deinit(std.testing.allocator);

    try std.testing.expect(combined == .source);
    try std.testing.expect(direct == .source);
    try std.testing.expectEqualStrings(direct.source, combined.source);

    const idempotent = try compiler.checkAndFormatSource(std.testing.allocator, combined.source, "sample.zx");

    defer idempotent.deinit(std.testing.allocator);

    try std.testing.expect(idempotent == .source);
    try std.testing.expectEqualStrings(combined.source, idempotent.source);

    const bad_naming = "export type Input = u64\n\nexport type Output = u64\n\nexport default function (in: Input): Output {\n    const BadName = in + 1\n\n    return BadName\n}\n";
    const rejected = try compiler.checkAndFormatSource(std.testing.allocator, bad_naming, "bad.zx");

    defer rejected.deinit(std.testing.allocator);

    try std.testing.expect(rejected == .diagnostic);
    try std.testing.expectEqualStrings("naming", @tagName(rejected.diagnostic.code));
}

fn expectFormatted(source: []const u8, path: []const u8, expected: []const u8) !void {
    const first = try compiler.format(std.testing.allocator, source, path);

    defer first.deinit(std.testing.allocator);

    if (first == .diagnostic) {
        std.debug.print("format diagnostic ({s}): {s}\n", .{ path, first.diagnostic.message });
    }

    try std.testing.expect(first == .source);
    try std.testing.expectEqualStrings(expected, first.source);

    const second = try compiler.format(std.testing.allocator, first.source, path);

    defer second.deinit(std.testing.allocator);

    if (second == .diagnostic) {
        std.debug.print("reformat diagnostic ({s}): {s}\n", .{ path, second.diagnostic.message });
    }

    try std.testing.expect(second == .source);
    try std.testing.expectEqualStrings(first.source, second.source);
}

test "style: E5 keeps short objects, types, arrays, and calls single-line up to 3 items" {
    const source =
        "export type Input = { a: u64, b: string, c: bool }\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const empty = {}\n" ++
        "    const single = { value: in.a }\n" ++
        "    const short_obj = { first: in.a, second: in.c, value: 0 }\n" ++
        "    const short_arr = [in.a, 2, 3]\n" ++
        "    const called = in.helper(in.a, 2, 3)\n\n" ++
        "    return called + single.value + short_arr[0] + (empty == {} ? 0 : 1)\n" ++
        "}\n";

    try expectFormatted(source, "short.zx", source);
}

test "style: E5 wraps 4+ items, overlong 2-3 items, nested multiline, comments, and preserves enums" {
    const four_plus =
        "export enum Mode { Fast, Safe }\n\n" ++
        "export type Input = { first: u64, second: u64, third: u64, fourth: u64 }\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const obj = { a: 1, b: 2, c: 3, d: 4 }\n" ++
        "    const arr = [1, 2, 3, 4]\n" ++
        "    const biz = [in.first, in.second, in.third, in.fourth]\n" ++
        "    const picked = in.pick(\"first\", \"second\", \"third\", \"fourth\")\n" ++
        "    const nested = { a: 1, b: [1, 2, 3, 4] }\n" ++
        "    const nested_arr = [1, { a: 1, b: 2, c: 3, d: 4 }]\n\n" ++
        "    return obj.a + arr[0] + biz[0] + picked.first + nested.a + nested_arr[0]\n" ++
        "}\n";

    const expected_four_plus =
        "export enum Mode {\n    Fast,\n    Safe\n}\n\n" ++
        "export type Input = {\n    first: u64,\n    second: u64,\n    third: u64,\n    fourth: u64\n}\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const obj = {\n        a: 1,\n        b: 2,\n        c: 3,\n        d: 4\n    }\n\n" ++
        "    const arr = [\n        1, 2, 3, 4\n    ]\n\n" ++
        "    const biz = [\n        in.first,\n        in.second,\n        in.third,\n        in.fourth\n    ]\n\n" ++
        "    const picked = in.pick(\n        \"first\",\n        \"second\",\n        \"third\",\n        \"fourth\"\n    )\n\n" ++
        "    const nested = {\n        a: 1,\n        b: [\n            1, 2, 3, 4\n        ]\n    }\n\n" ++
        "    const nested_arr = [\n        1,\n        {\n            a: 1,\n            b: 2,\n            c: 3,\n            d: 4\n        }\n    ]\n\n" ++
        "    return obj.a + arr[0] + biz[0] + picked.first + nested.a + nested_arr[0]\n" ++
        "}\n";

    try expectFormatted(four_plus, "four_plus.zx", expected_four_plus);

    const wide_three =
        "export type Input = u64\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const obj = { long_field_alpha: in + 1000000, long_field_beta: in + 2000000, third: 3 }\n\n" ++
        "    return obj.long_field_alpha + obj.long_field_beta + obj.third\n" ++
        "}\n";

    const expected_wide_three =
        "export type Input = u64\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const obj = {\n" ++
        "        long_field_alpha: in + 1000000,\n" ++
        "        long_field_beta: in + 2000000,\n" ++
        "        third: 3\n" ++
        "    }\n\n" ++
        "    return obj.long_field_alpha + obj.long_field_beta + obj.third\n" ++
        "}\n";

    try expectFormatted(wide_three, "wide_three.zx", expected_wide_three);

    const commented =
        "export type Input = u64\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const kept = { /* keep */ }\n" ++
        "    const pair = {\n        a: in, // note\n        b: 2\n    }\n\n" ++
        "    return pair.a + pair.b + (kept == {} ? 0 : 1)\n" ++
        "}\n";

    const expected_commented =
        "export type Input = u64\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const kept = {\n        /* keep */\n    }\n\n" ++
        "    const pair = {\n        a: in, // note\n        b: 2\n    }\n\n" ++
        "    return pair.a + pair.b + (kept == {} ? 0 : 1)\n" ++
        "}\n";

    try expectFormatted(commented, "commented.zx", expected_commented);
}

test "style: E5 hugs single multiline arg and collapses existing multiline short objects" {
    const hugged =
        "export type Input = { a: u64, b: u64, c: u64, d: u64 }\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const manual = {\n        value: in.a,\n        flag: true\n    }\n" ++
        "    const items = [in.a, 2]\n" ++
        "    const mapped = items.map(x => {\n        const widened_intermediate_sum = x + 1000000\n\n        return widened_intermediate_sum + 1\n    })[0]\n" ++
        "    const total = in.consume({ a: in.a, b: 2, c: 3, d: 4 })\n\n" ++
        "    return total + manual.value + mapped.length\n" ++
        "}\n";

    const expected_hugged =
        "export type Input = {\n    a: u64,\n    b: u64,\n    c: u64,\n    d: u64\n}\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const manual = { value: in.a, flag: true }\n" ++
        "    const items = [in.a, 2]\n\n" ++
        "    const mapped = items.map(x => {\n        const widened_intermediate_sum = x + 1000000\n\n        return widened_intermediate_sum + 1\n    })[0]\n\n" ++
        "    const total = in.consume({\n        a: in.a,\n        b: 2,\n        c: 3,\n        d: 4\n    })\n\n" ++
        "    return total + manual.value + mapped.length\n" ++
        "}\n";

    try expectFormatted(hugged, "hugged.zx", expected_hugged);
}

test "style: E5 handles RX attributes and preserves multiline XML opening tags" {
    const rx_source =
        "<Module>\n" ++
        "    <Call fn=\"single\" in={{ user: $ctx.load, items: $in.items }} />\n" ++
        "    <Call fn=\"short_list\" in={[$in.a, $in.b, $in.c]} />\n" ++
        "    <Call fn=\"wrap_obj\" in={{ a: 1, b: 2, c: 3, d: 4 }} />\n" ++
        "    <Call fn=\"wrap_list\" in={[$in.a, $in.b, $in.c, $in.d]} />\n" ++
        "    <Call fn=\"wrap_pick\" in={$in.pick(\"a\", \"b\", \"c\", \"d\")} />\n" ++
        "    <Call\n" ++
        "       fn=\"a\"\n" ++
        "       in=\"$in\" />\n" ++
        "</Module>\n";

    const expected_rx =
        "<Module>\n" ++
        "    <Call fn=\"single\" in={{ user: $ctx.load, items: $in.items }} />\n" ++
        "    <Call fn=\"short_list\" in={[$in.a, $in.b, $in.c]} />\n\n" ++
        "    <Call\n" ++
        "        fn=\"wrap_obj\"\n" ++
        "        in={{\n            a: 1,\n            b: 2,\n            c: 3,\n            d: 4\n        }}\n" ++
        "    />\n\n" ++
        "    <Call\n" ++
        "        fn=\"wrap_list\"\n" ++
        "        in={[\n            $in.a,\n            $in.b,\n            $in.c,\n            $in.d\n        ]}\n" ++
        "    />\n\n" ++
        "    <Call\n" ++
        "        fn=\"wrap_pick\"\n" ++
        "        in={$in.pick(\n            \"a\",\n            \"b\",\n            \"c\",\n            \"d\"\n        )}\n" ++
        "    />\n\n" ++
        "    <Call\n" ++
        "        fn=\"a\"\n" ++
        "        in=\"$in\"\n" ++
        "    />\n" ++
        "</Module>\n";

    try expectFormatted(rx_source, "module.rx", expected_rx);
}

test "style: formatter preserves hexadecimal prefixes, digit casing, and separators" {
    const source =
        "export const mask: u32 = 0xdead_BEEF\n\n" ++
        "export const byte_val: u8 = 0Xff\n\n" ++
        "export const table: u8[] = [0x00, 0x7F, 0Xab]\n\n" ++
        "export type Input = u64\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    return in + mask + byte_val + table[0] + 0x1e + 0x0\n" ++
        "}\n";

    try expectFormatted(source, "hex.zx", source);
}

test "style: formatter preserves binary/octal literals and string/char null and hex escapes" {
    const source =
        "export const bits: u8 = 0b1010_0101\n\n" ++
        "export const upper_bits: u8 = 0B1111_0000\n\n" ++
        "export const mode: u16 = 0o755\n\n" ++
        "export const upper_mode: u16 = 0O06_44\n\n" ++
        "export const nul: u8 = '\\0'\n\n" ++
        "export const msg: string = \"\\0\\x00\\x41\\xc3\\xa9\"\n\n" ++
        "export type Input = u64\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    return in + bits + upper_bits + mode + upper_mode + nul + msg.bytes.length\n" ++
        "}\n";

    try expectFormatted(source, "radix_escapes.zx", source);
}

test "style: CT-2 formats pure numeric arrays into compact aligned multi-column rows within 90 cols" {
    const simd_vertical =
        "export type Input = u64\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const simd = [\n" ++
        "        32,\n        0,\n        0,\n        0,\n" ++
        "        0,\n        0,\n        0,\n        0,\n" ++
        "        0,\n        1,\n        1,\n        0,\n" ++
        "        0,\n        1,\n        0,\n        0\n" ++
        "    ]\n\n" ++
        "    return in + simd[0]\n" ++
        "}\n";

    const expected_simd =
        "export type Input = u64\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const simd = [\n" ++
        "        32, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 0, 0, 1, 0, 0\n" ++
        "    ]\n\n" ++
        "    return in + simd[0]\n" ++
        "}\n";

    try expectFormatted(simd_vertical, "simd.zx", expected_simd);

    const grid_vertical =
        "export type Input = u64\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const table = [\n" ++
        "        0,\n        10,\n        255,\n        1,\n" ++
        "        42,\n        99,\n        7,\n        128,\n" ++
        "        3,\n        16,\n        200,\n        5,\n" ++
        "        64,\n        9,\n        111,\n        254,\n" ++
        "        8,\n        17,\n        199,\n        2,\n" ++
        "        33,\n        88,\n        4,\n        150\n" ++
        "    ]\n\n" ++
        "    return in + table[0]\n" ++
        "}\n";

    const grid_single_line =
        "export type Input = u64\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const table = [0, 10, 255, 1, 42, 99, 7, 128, 3, 16, 200, 5, 64, 9, 111, 254, 8, 17, 199, 2, 33, 88, 4, 150]\n\n" ++
        "    return in + table[0]\n" ++
        "}\n";

    const expected_grid =
        "export type Input = u64\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const table = [\n" ++
        "          0,  10, 255,   1,  42,  99,   7, 128,   3,  16, 200,   5,  64,   9, 111, 254,\n" ++
        "          8,  17, 199,   2,  33,  88,   4, 150\n" ++
        "    ]\n\n" ++
        "    return in + table[0]\n" ++
        "}\n";

    try expectFormatted(grid_vertical, "grid_vertical.zx", expected_grid);
    try expectFormatted(grid_single_line, "grid_single.zx", expected_grid);

    const grid_crlf =
        "export type Input = u64\r\n\r\n" ++
        "export type Output = u64\r\n\r\n" ++
        "export default function (in: Input): Output {\r\n" ++
        "    const table = [0, 10, 255, 1, 42, 99, 7, 128, 3, 16, 200, 5, 64, 9, 111, 254, 8, 17, 199, 2, 33, 88, 4, 150]\r\n\r\n" ++
        "    return in + table[0]\r\n" ++
        "}\r\n";

    const expected_grid_crlf =
        "export type Input = u64\r\n\r\n" ++
        "export type Output = u64\r\n\r\n" ++
        "export default function (in: Input): Output {\r\n" ++
        "    const table = [\r\n" ++
        "          0,  10, 255,   1,  42,  99,   7, 128,   3,  16, 200,   5,  64,   9, 111, 254,\r\n" ++
        "          8,  17, 199,   2,  33,  88,   4, 150\r\n" ++
        "    ]\r\n\r\n" ++
        "    return in + table[0]\r\n" ++
        "}\r\n";

    try expectFormatted(grid_crlf, "grid_crlf.zx", expected_grid_crlf);

    const hex64_input =
        "export const table: u64[] = [0x0000000000000001, 0x0000000000000002, 0x0000000000000003, 0x0000000000000004, 0x0000000000000005, 0x0000000000000006, 0x0000000000000007, 0x0000000000000008, 0x0000000000000009, 0x000000000000000a]\n\n" ++
        "export type Input = u64\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    return in + table[0]\n" ++
        "}\n";

    const expected_hex64 =
        "export const table: u64[] = [\n" ++
        "    0x0000000000000001, 0x0000000000000002, 0x0000000000000003, 0x0000000000000004,\n" ++
        "    0x0000000000000005, 0x0000000000000006, 0x0000000000000007, 0x0000000000000008,\n" ++
        "    0x0000000000000009, 0x000000000000000a\n" ++
        "]\n\n" ++
        "export type Input = u64\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    return in + table[0]\n" ++
        "}\n";

    try expectFormatted(hex64_input, "hex64.zx", expected_hex64);

    const signed_float_input =
        "export const signed_floats: f64[] = [-100.0, 0.0, 12.5, -1.25, 3.25, 1000.5, -42.75, 7.0, -0.125, 99.5, -8.0, 15.25, -300.25, 1.5, -19.75, 64.0]\n\n" ++
        "export type Input = i64\n\n" ++
        "export type Output = i64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const signed_ints = [\n" ++
        "        -100,\n        0,\n        -1,\n        1000,\n        -42,\n        7\n" ++
        "    ]\n\n" ++
        "    return in + signed_ints[0] + (signed_floats[0] < 0.0 ? 1 : 0)\n" ++
        "}\n";

    const expected_signed_float =
        "export const signed_floats: f64[] = [\n" ++
        "     -100.0,     0.0,    12.5,   -1.25,    3.25,  1000.5,  -42.75,     7.0,\n" ++
        "     -0.125,    99.5,    -8.0,   15.25, -300.25,     1.5,  -19.75,    64.0\n" ++
        "]\n\n" ++
        "export type Input = i64\n\n" ++
        "export type Output = i64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const signed_ints = [\n" ++
        "        -100, 0, -1, 1000, -42, 7\n" ++
        "    ]\n\n" ++
        "    return in + signed_ints[0] + (signed_floats[0].is_negative ? 1 : 0)\n" ++
        "}\n";

    try expectFormatted(signed_float_input, "signed_float.zx", expected_signed_float);

    for ([_][]const u8{ expected_simd, expected_grid, expected_hex64, expected_signed_float }) |formatted| {
        var lines = std.mem.splitScalar(u8, formatted, '\n');

        while (lines.next()) |line| {
            try std.testing.expect(line.len <= 90);
        }
    }

    const preserve_edge_cases =
        "export type Input = u64\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const empty: u64[] = []\n" ++
        "    const single = [1]\n" ++
        "    const triple = [0x00, 0x7f, 0xab]\n" ++
        "    const commented = [\n" ++
        "        1, // keep\n" ++
        "        2,\n" ++
        "        3,\n" ++
        "        4\n" ++
        "    ]\n" ++
        "    const labels = [\"a\", \"b\", \"c\", \"d\"]\n" ++
        "    const flags = [true, false, true, false]\n" ++
        "    const mixed = [in, 2, 3, 4]\n\n" ++
        "    return in + empty.length + single[0] + triple[0] + commented[0] + labels.length + (flags[0] ? 1 : 0) + mixed[0]\n" ++
        "}\n";

    const expected_edge_cases =
        "export type Input = u64\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const empty: u64[] = []\n" ++
        "    const single = [1]\n" ++
        "    const triple = [0x00, 0x7f, 0xab]\n\n" ++
        "    const commented = [\n" ++
        "        1, // keep\n" ++
        "        2,\n" ++
        "        3,\n" ++
        "        4\n" ++
        "    ]\n\n" ++
        "    const labels = [\n" ++
        "        \"a\",\n" ++
        "        \"b\",\n" ++
        "        \"c\",\n" ++
        "        \"d\"\n" ++
        "    ]\n\n" ++
        "    const flags = [\n" ++
        "        true,\n" ++
        "        false,\n" ++
        "        true,\n" ++
        "        false\n" ++
        "    ]\n\n" ++
        "    const mixed = [\n" ++
        "        in,\n" ++
        "        2,\n" ++
        "        3,\n" ++
        "        4\n" ++
        "    ]\n\n" ++
        "    return in + empty.length + single[0] + triple[0] + commented[0] + labels.length +\n" ++
        "        (flags[0] ? 1 : 0) + mixed[0]\n" ++
        "}\n";

    try expectFormatted(preserve_edge_cases, "edge_cases.zx", expected_edge_cases);
}

test "style: expression list bullets align without separating unary minus from its operand" {
    const source =
        \\export type Input = i64
        \\export type Output = i64
        \\export default function (in: Input): Output {
        \\ const x = in
        \\ const value = (
        \\ - -x
        \\      - add 3
        \\  - sub 2
        \\ )
        \\ return value
        \\}
        \\
    ;

    try expectFormatted(source, "arithmetic.zx",
        \\export type Input = i64
        \\
        \\export type Output = i64
        \\
        \\export default function (in: Input): Output {
        \\    const x = in
        \\
        \\    const value = (
        \\        - -x
        \\        - add 3
        \\        - sub 2
        \\    )
        \\
        \\    return value
        \\}
        \\
    );
}

test "style: bit_or and coalesce bullets allow member paths beyond the condition width" {
    const header =
        \\export type Settings = {
        \\    optional_mask: u64?,
        \\    default_permissions_mask_for_unrecognized_workspace_members: u64,
        \\    required_mask: u64
        \\}
        \\
        \\export type Input = { settings: Settings }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\
    ;

    const source = header ++
        \\ const mask = (
        \\ - in.settings.optional_mask
        \\   - coalesce in.settings.default_permissions_mask_for_unrecognized_workspace_members
        \\ )
        \\ const combined = (
        \\  - mask
        \\ - bit_or in.settings.required_mask
        \\ )
        \\ return combined
        \\}
        \\
    ;

    const expected = header ++
        \\    const mask = (
        \\        - in.settings.optional_mask
        \\        - coalesce in.settings.default_permissions_mask_for_unrecognized_workspace_members
        \\    )
        \\
        \\    const combined = (
        \\        - mask
        \\        - bit_or in.settings.required_mask
        \\    )
        \\
        \\    return combined
        \\}
        \\
    ;

    try expectFormatted(source, "masks.zx", expected);
}

test "style: DX-91 strips redundant inner parentheses around if and else-if condition lists while preserving call args" {
    const source =
        \\export type Input = { a: bool, b: bool, c: bool }
        \\export type Output = u64
        \\export default function (in: Input): Output {
        \\    const r = check((
        \\        - in.a
        \\        - and in.b
        \\    ))
        \\
        \\    if ((
        \\        - in.a
        \\        - and in.b
        \\    )) {
        \\        return 1
        \\    } else if ((
        \\        - !in.a
        \\        - and in.c
        \\    )) {
        \\        return 2
        \\    }
        \\
        \\    return r
        \\}
        \\
        \\function check(flag: bool): u64 {
        \\    return flag ? 1 : 0
        \\}
        \\
    ;

    const expected =
        \\export type Input = { a: bool, b: bool, c: bool }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const r = check((
        \\        - in.a
        \\        - and in.b
        \\    ))
        \\
        \\    if (
        \\        - in.a
        \\        - and in.b
        \\    ) {
        \\        return 1
        \\    } else if (
        \\        - !in.a
        \\        - and in.c
        \\    ) {
        \\        return 2
        \\    }
        \\
        \\    return r
        \\}
        \\
        \\function check(flag: bool): u64 {
        \\    return flag ? 1 : 0
        \\}
        \\
    ;

    try expectFormatted(source, "if_condition_list.zx", expected);
}

test "style: DX-93 strips redundant double parentheses around loop while, binding, and return condition lists while preserving call args" {
    const source =
        \\export type Input = { a: bool, b: bool, c: bool }
        \\export type Output = bool
        \\export default function (in: Input): Output {
        \\    const r = check((
        \\        - in.a
        \\        - and in.b
        \\    ))
        \\
        \\    const ok = ((
        \\        - in.a
        \\        - and in.b
        \\    ))
        \\
        \\    const total = loop({ i: 0 }, {
        \\        while: s => ((
        \\            - s.i < 2
        \\            - and ok
        \\        )),
        \\        next: s => {
        \\            s.i += 1
        \\        },
        \\        return: s => s.i
        \\    })
        \\
        \\    return ((
        \\        - r.is_positive
        \\        - or total.is_positive
        \\    ))
        \\}
        \\
        \\function check(flag: bool): u64 {
        \\    return flag ? 1 : 0
        \\}
        \\
    ;

    const expected =
        \\export type Input = { a: bool, b: bool, c: bool }
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const r = check((
        \\        - in.a
        \\        - and in.b
        \\    ))
        \\
        \\    const ok = (
        \\        - in.a
        \\        - and in.b
        \\    )
        \\
        \\    const total = loop({ i: 0 }, {
        \\        while: s => (
        \\            - s.i < 2
        \\            - and ok
        \\        ),
        \\        next: s => {
        \\            s.i += 1
        \\        },
        \\        return: s => s.i
        \\    })
        \\
        \\    return (
        \\        - r.is_positive
        \\        - or total.is_positive
        \\    )
        \\}
        \\
        \\function check(flag: bool): u64 {
        \\    return flag ? 1 : 0
        \\}
        \\
    ;

    try expectFormatted(source, "condition_list_double_parens.zx", expected);
}

test "style: AR-28 rewrites unconditionally equivalent shortcuts and is idempotent" {
    const source =
        \\import math from "std:math"
        \\
        \\export type Input = {
        \\    x: i64,
        \\    f: f64,
        \\    s: string,
        \\    opt?: i64,
        \\    fopt?: f64,
        \\    sopt?: string,
        \\    lopt?: u64[],
        \\    bopt?: bool,
        \\    a: i64,
        \\    b: i64
        \\}
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const n1 = in.x == null
        \\    const n2 = null == in.x
        \\    const n3 = in.x != null
        \\    const n4 = null != in.x
        \\    const z1 = in.x == 0
        \\    const z2 = 0 == in.x
        \\    const z3 = in.f == 0.0
        \\    const z4 = 0.0 == in.f
        \\    const nz1 = in.x != 0
        \\    const nz2 = 0 != in.x
        \\    const p1 = in.x > 0
        \\    const p2 = 0 < in.x
        \\    const ng1 = in.x < 0
        \\    const ng2 = 0 > in.x
        \\    const e1 = in.s == ""
        \\    const e2 = "" == in.s
        \\    const ne1 = in.s != ""
        \\    const ne2 = "" != in.s
        \\    const ev1 = in.x % 2 == 0
        \\    const ev2 = 0 == in.x % 2
        \\    const od1 = in.x % 2 != 0
        \\    const od2 = 0 != in.x % 2
        \\    const od3 = in.x % 2 == 1
        \\    const od4 = 1 == in.x % 2
        \\    const c1 = in.opt ?? 0
        \\    const c2 = in.fopt ?? 0.0
        \\    const c3 = in.sopt ?? ""
        \\    const c4 = in.lopt ?? []
        \\    const c5 = in.bopt ?? true
        \\    const c6 = in.bopt ?? false
        \\    const m1 = math.abs(in.x)
        \\    const m2 = math.abs(in.a + in.b)
        \\    const b1 = in.a + in.b == 0
        \\    const b2 = (in.a + in.b) == 0
        \\    const b3 = 0 == (in.a + in.b)
        \\    const b4 = (in.a + in.b) % 2 == 0
        \\    const g1 = n1 && n2 && n3 && n4 && z1 && z2 && z3 && z4
        \\    const g2 = nz1 && nz2 && p1 && p2 && ng1 && ng2 && e1 && e2
        \\    const g3 = ne1 && ne2 && ev1 && ev2 && od1 && od2 && od3 && od4
        \\    const g4 = b1 && b2 && b3 && b4 && helper(c1) && c5 && c6
        \\    const g5 = c2 > 1.0 && c3 != "x" && c4.length > 0 && m1 == m2
        \\
        \\    return g1 && g2 && g3 && g4 && g5
        \\}
        \\
        \\function helper(v: i64): bool {
        \\    return v == 0
        \\}
        \\
    ;

    const expected =
        \\import math from "std:math"
        \\
        \\export type Input = {
        \\    x: i64,
        \\    f: f64,
        \\    s: string,
        \\    opt?: i64,
        \\    fopt?: f64,
        \\    sopt?: string,
        \\    lopt?: u64[],
        \\    bopt?: bool,
        \\    a: i64,
        \\    b: i64
        \\}
        \\
        \\export type Output = bool
        \\
        \\export default function (in: Input): Output {
        \\    const n1 = in.x.is_null
        \\    const n2 = in.x.is_null
        \\    const n3 = in.x.is_not_null
        \\    const n4 = in.x.is_not_null
        \\    const z1 = in.x.is_zero
        \\    const z2 = in.x.is_zero
        \\    const z3 = in.f.is_zero
        \\    const z4 = in.f.is_zero
        \\    const nz1 = in.x.is_not_zero
        \\    const nz2 = in.x.is_not_zero
        \\    const p1 = in.x.is_positive
        \\    const p2 = in.x.is_positive
        \\    const ng1 = in.x.is_negative
        \\    const ng2 = in.x.is_negative
        \\    const e1 = in.s.is_empty
        \\    const e2 = in.s.is_empty
        \\    const ne1 = in.s.is_not_empty
        \\    const ne2 = in.s.is_not_empty
        \\    const ev1 = in.x.is_even
        \\    const ev2 = in.x.is_even
        \\    const od1 = in.x.is_odd
        \\    const od2 = in.x.is_odd
        \\    const od3 = in.x.is_odd
        \\    const od4 = in.x.is_odd
        \\    const c1 = in.opt.or_zero
        \\    const c2 = in.fopt.or_zero
        \\    const c3 = in.sopt.or_empty
        \\    const c4 = in.lopt.or_empty
        \\    const c5 = in.bopt.or_true
        \\    const c6 = in.bopt.or_false
        \\    const m1 = in.x.abs
        \\    const m2 = (in.a + in.b).abs
        \\    const b1 = (in.a + in.b).is_zero
        \\    const b2 = (in.a + in.b).is_zero
        \\    const b3 = (in.a + in.b).is_zero
        \\    const b4 = (in.a + in.b).is_even
        \\    const g1 = n1 && n2 && n3 && n4 && z1 && z2 && z3 && z4
        \\    const g2 = nz1 && nz2 && p1 && p2 && ng1 && ng2 && e1 && e2
        \\    const g3 = ne1 && ne2 && ev1 && ev2 && od1 && od2 && od3 && od4
        \\    const g4 = b1 && b2 && b3 && b4 && helper(c1) && c5 && c6
        \\    const g5 = c2 > 1.0 && c3 != "x" && c4.length > 0 && m1 == m2
        \\
        \\    return g1 && g2 && g3 && g4 && g5
        \\}
        \\
        \\function helper(v: i64): bool {
        \\    return v.is_zero
        \\}
        \\
    ;

    try expectFormatted(source, "shortcuts_rewrite.zx", expected);
}

test "style: AR-28 preserves comments, mut coalesce initializers, length/size checks, and non-std math" {
    const source =
        \\export type Input = {
        \\    x: i64,
        \\    opt?: i64,
        \\    lopt?: u64[],
        \\    items: u64[],
        \\    map: Map<string, u64>
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const kept_left = in.x /* keep */ == 0
        \\    const kept_right = in.x == /* keep */ 0
        \\    const kept_len = in.items.length == 0
        \\    const kept_len_rev = 0 == in.items.length
        \\    const kept_size = in.map.size == 0
        \\    const kept_len_gt = in.items.length > 0
        \\    const kept_num = 5 == 0
        \\    const kept_math = math.abs(in.x)
        \\    const ok1 = kept_left && kept_right && kept_len && kept_len_rev
        \\    const ok2 = kept_size && kept_len_gt && kept_num && kept_math > 1
        \\
        \\    mut xs = in.lopt ?? []
        \\    mut n = in.opt ?? 0
        \\
        \\    return xs.length + n + (ok1 && ok2 ? 1 : 0)
        \\}
        \\
    ;

    try expectFormatted(source, "shortcuts_preserve.zx", source);
}

test "style: DX-142 preserves export function before export default function while moving private function after default" {
    const source =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export function beforeDefault(x: u64): u64 {
        \\    return helper(x) + 1
        \\}
        \\
        \\function helper(x: u64): u64 {
        \\    return x * 2
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return beforeDefault(in)
        \\}
        \\
    ;

    const expected =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export function beforeDefault(x: u64): u64 {
        \\    return helper(x) + 1
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    return beforeDefault(in)
        \\}
        \\
        \\function helper(x: u64): u64 {
        \\    return x * 2
        \\}
        \\
    ;

    try expectFormatted(source, "named_export_order.zx", expected);
}
