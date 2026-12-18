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
        "    const picked = in.pick(\"first\", \"second\", \"third\", \"fourth\")\n" ++
        "    const nested = { a: 1, b: [1, 2, 3, 4] }\n" ++
        "    const nested_arr = [1, { a: 1, b: 2, c: 3, d: 4 }]\n\n" ++
        "    return obj.a + arr[0] + picked.first + nested.a + nested_arr[0]\n" ++
        "}\n";

    const expected_four_plus =
        "export enum Mode {\n    Fast,\n    Safe\n}\n\n" ++
        "export type Input = {\n    first: u64,\n    second: u64,\n    third: u64,\n    fourth: u64\n}\n\n" ++
        "export type Output = u64\n\n" ++
        "export default function (in: Input): Output {\n" ++
        "    const obj = {\n        a: 1,\n        b: 2,\n        c: 3,\n        d: 4\n    }\n\n" ++
        "    const arr = [\n        1,\n        2,\n        3,\n        4\n    ]\n\n" ++
        "    const picked = in.pick(\n        \"first\",\n        \"second\",\n        \"third\",\n        \"fourth\"\n    )\n\n" ++
        "    const nested = {\n        a: 1,\n        b: [\n            1,\n            2,\n            3,\n            4\n        ]\n    }\n\n" ++
        "    const nested_arr = [\n        1,\n        {\n            a: 1,\n            b: 2,\n            c: 3,\n            d: 4\n        }\n    ]\n\n" ++
        "    return obj.a + arr[0] + picked.first + nested.a + nested_arr[0]\n" ++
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

test "style: E5 hugs single multiline arg and preserves existing multiline short objects" {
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
        "    const manual = {\n        value: in.a,\n        flag: true\n    }\n\n" ++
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
