const std = @import("std");
const h = @import("../helpers.zig");

test "lexical positive: comments and CRLF" {
    try h.analyzeCase("// header\r\nexport/*middle*/type Input = u64\r\nexport type Output = u64\r\nexport default function (in: Input): Output { return in }// eof", null);
}

test "lexical positive: keyword prefixes" {
    try h.analyzeCase("export type Input = u64\n export type Output = u64\n export default function (in: Input): Output { const constellation = in\n const return_value = constellation\n return return_value }", null);
}

test "lexical positive: decimal exponent and separator" {
    try h.analyzeCase("export type Input = void\n export type Output = [f32, f64, u64]\n export default function (in: Input): Output { return [1.25e+2, 2.5E-1, 1_000] }", null);
}

test "lexical positive: UTF8 strings" {
    try h.analyzeCase("export type Input = void\n export type Output = string\n export default function (in: Input): Output { return \"中文🌱\" }", null);
}

test "lexical negative: invalid UTF8" {
    try h.parseInvalid("\xff", .lexical);
}

test "lexical negative: unsupported escape" {
    try h.parseInvalid("export type Input = void\n export type Output = string\n export default function (in: Input): Output { return \"\\q\" }", .lexical);
}

test "lexical negative: unescaped newline" {
    try h.parseInvalid("export type Input = void\n export type Output = string\n export default function (in: Input): Output { return \"a\nb\" }", .lexical);
}

test "lexical positive: hexadecimal literals and properties" {
    try h.analyzeCase(
        \\export type Input = void
        \\export type Output = { a: u64, b: u8, c: u8, d: u64, e: u64, f: u64, g: u64, h: i32, i: i64, j: f32, k: f64, z: bool }
        \\export default function (in: Input): Output {
        \\    return {
        \\        a: 0x0,
        \\        b: 0xFF,
        \\        c: 0Xff,
        \\        d: 0xdead_beef,
        \\        e: 0xFFFF_FFFF_FFFF_FFFF,
        \\        f: 0x1e + 1,
        \\        g: 0x0000_0000_0000_0000_0001,
        \\        h: -0x8000_0000,
        \\        i: -0x8000_0000_0000_0000,
        \\        j: 0x10,
        \\        k: 0x100_0000,
        \\        z: 0xff.isZero
        \\    }
        \\}
    , null);
}

test "lexical negative: hexadecimal literals and overflow" {
    for ([_][]const u8{ "0x", "0X", "0xG", "0x.5", "0x_1", "0x_", "0x0__0", "0x0_", "0_x1" }) |tok| {
        const src = try std.fmt.allocPrint(std.testing.allocator, "export type Input = void\nexport type Output = u64\nexport default function (in: Input): Output {{ return {s} }}\n", .{tok});

        defer std.testing.allocator.free(src);

        try h.parseInvalid(src, .lexical);
    }

    for ([_][]const u8{ "0x1G", "0x1.5", "00x1", "10x1" }) |tok| {
        const src = try std.fmt.allocPrint(std.testing.allocator, "export type Input = void\nexport type Output = u64\nexport default function (in: Input): Output {{ return {s} }}\n", .{tok});

        defer std.testing.allocator.free(src);

        try h.parseInvalid(src, .syntax);
    }

    try h.analyzeCase("export type Input = void\nexport type Output = u64\nexport default function (in: Input): Output { return 0x1_0000_0000_0000_0000 }", .type_mismatch);
    try h.analyzeCase("export type Input = void\nexport type Output = u8\nexport default function (in: Input): Output { return 0x100 }", .type_mismatch);
    try h.analyzeCase("export type Input = void\nexport type Output = f64\nexport default function (in: Input): Output { return 0x1_0000_0000_0000_0001 }", .type_mismatch);
}
