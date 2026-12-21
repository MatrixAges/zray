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
        \\        z: 0xff.is_zero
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

test "lexical positive: binary, octal, and string/char null and hex escapes" {
    try h.analyzeCase(
        \\export type Input = void
        \\export type Output = { a: u64, b: u8, c: u8, d: u64, e: u64, f: i32, g: i64, h: f32, i: f64, j: bool, k: bool, s1: string, s2: string, s3: string, ch: u8 }
        \\export default function (in: Input): Output {
        \\    return {
        \\        a: 0b0,
        \\        b: 0b1010_0101,
        \\        c: 0B1111_1111,
        \\        d: 0o755,
        \\        e: 0O177777_777777_777777_7777,
        \\        f: -0o20000000000,
        \\        g: -0o1000000000000000000000,
        \\        h: 0b1_0000_0000_0000_0000_0000_0000,
        \\        i: 0o400000000000000000,
        \\        j: 0b1010.is_zero,
        \\        k: 0o755.is_zero,
        \\        s1: "\0",
        \\        s2: "\x00\x41\0\x7f",
        \\        s3: "\xc3\xa9",
        \\        ch: '\0'
        \\    }
        \\}
    , null);
}

test "lexical negative: binary/octal literals, escapes, and invalid UTF-8 string escapes" {
    for ([_][]const u8{
        "0b",
        "0B",
        "0b2",
        "0b.5",
        "0b_1",
        "0b_",
        "0b0__0",
        "0b0_",
        "0_b1",
        "0o",
        "0O",
        "0o8",
        "0o.5",
        "0o_1",
        "0o_",
        "0o0__0",
        "0o0_",
        "0_o1",
    }) |tok| {
        const src = try std.fmt.allocPrint(std.testing.allocator, "export type Input = void\nexport type Output = u64\nexport default function (in: Input): Output {{ return {s} }}\n", .{tok});

        defer std.testing.allocator.free(src);

        try h.parseInvalid(src, .lexical);
    }

    for ([_][]const u8{ "0b12", "0b1.5", "00b1", "10b1", "0o78", "0o7.5", "00o1", "10o1" }) |tok| {
        const src = try std.fmt.allocPrint(std.testing.allocator, "export type Input = void\nexport type Output = u64\nexport default function (in: Input): Output {{ return {s} }}\n", .{tok});

        defer std.testing.allocator.free(src);

        try h.parseInvalid(src, .syntax);
    }

    try h.analyzeCase("export type Input = void\nexport type Output = u64\nexport default function (in: Input): Output { return 0b1_0000_0000_0000_0000_0000_0000_0000_0000_0000_0000_0000_0000_0000_0000_0000_0000 }", .type_mismatch);
    try h.analyzeCase("export type Input = void\nexport type Output = u64\nexport default function (in: Input): Output { return 0o2000000000000000000000 }", .type_mismatch);
    try h.analyzeCase("export type Input = void\nexport type Output = u8\nexport default function (in: Input): Output { return 0b1_0000_0000 }", .type_mismatch);
    try h.analyzeCase("export type Input = void\nexport type Output = u8\nexport default function (in: Input): Output { return 0o400 }", .type_mismatch);
    try h.analyzeCase("export type Input = void\nexport type Output = f32\nexport default function (in: Input): Output { return 0b1_0000_0000_0000_0000_0000_0001 }", .type_mismatch);
    try h.analyzeCase("export type Input = void\nexport type Output = f64\nexport default function (in: Input): Output { return 0o400000000000000001 }", .type_mismatch);

    for ([_][]const u8{ "\"\\08\"", "\"\\052\"", "\"\\x\"", "\"\\x4\"", "\"\\xG0\"", "\"\\x4G\"", "\"\\X41\"" }) |lit| {
        const src = try std.fmt.allocPrint(std.testing.allocator, "export type Input = void\nexport type Output = string\nexport default function (in: Input): Output {{ return {s} }}\n", .{lit});

        defer std.testing.allocator.free(src);

        try h.parseInvalid(src, .lexical);
    }

    for ([_][]const u8{ "\"\\x80\"", "\"\\xff\"", "\"\\xc0\\xaf\"", "\"\\xed\\xa0\\x80\"" }) |lit| {
        const src = try std.fmt.allocPrint(std.testing.allocator, "export type Input = void\nexport type Output = string\nexport default function (in: Input): Output {{ return {s} }}\n", .{lit});

        defer std.testing.allocator.free(src);

        try h.analyzeCase(src, .lexical);
    }
}
