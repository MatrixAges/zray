const std = @import("std");
const zsimd = @import("zsimd");
const bench_config = @import("bench_config");
const lexer = zsimd.lexer;

fn assertResultParity(scalar: lexer.Result, simd: lexer.Result) !void {
    try std.testing.expectEqual(scalar.diagnostic.kind, simd.diagnostic.kind);
    try std.testing.expectEqual(scalar.diagnostic.start, simd.diagnostic.start);
    try std.testing.expectEqual(scalar.diagnostic.end, simd.diagnostic.end);
    try std.testing.expectEqual(scalar.comments.len, simd.comments.len);

    for (scalar.comments, simd.comments) |sc, sm| {
        try std.testing.expectEqual(sc.start, sm.start);
        try std.testing.expectEqual(sc.end, sm.end);
    }

    try std.testing.expectEqual(scalar.tokens.len, simd.tokens.len);

    for (scalar.tokens, simd.tokens) |st, mt| {
        try std.testing.expectEqual(st.kind, mt.kind);
        try std.testing.expectEqual(st.word, mt.word);
        try std.testing.expectEqual(st.symbol, mt.symbol);
        try std.testing.expectEqual(st.span.start, mt.span.start);
        try std.testing.expectEqual(st.span.end, mt.span.end);
        try std.testing.expectEqual(st.line_break, mt.line_break);
        try std.testing.expectEqual(st.dollar, mt.dollar);
    }
}

fn expectParity(allocator: std.mem.Allocator, source: []const u8) !void {
    var scalar = try lexer.lexScalar(allocator, source);

    defer scalar.deinit(allocator);

    var simd = try lexer.lexSimd(allocator, source);

    defer simd.deinit(allocator);

    try assertResultParity(scalar, simd);
}

fn lexChecked(allocator: std.mem.Allocator, source: []const u8) !lexer.Result {
    var scalar = try lexer.lexScalar(allocator, source);

    defer scalar.deinit(allocator);

    var simd = try lexer.lexSimd(allocator, source);

    errdefer simd.deinit(allocator);

    try assertResultParity(scalar, simd);

    return simd;
}

test "empty and whitespace-only inputs and line_break tracking" {
    const allocator = std.testing.allocator;

    {
        var res = try lexChecked(allocator, "");

        defer res.deinit(allocator);

        try std.testing.expectEqual(lexer.DiagnosticKind.none, res.diagnostic.kind);
        try std.testing.expectEqual(@as(usize, 0), res.comments.len);
        try std.testing.expectEqual(@as(usize, 1), res.tokens.len);
        try std.testing.expectEqual(lexer.Kind.Eof, res.tokens[0].kind);
        try std.testing.expectEqual(@as(usize, 0), res.tokens[0].span.start);
        try std.testing.expectEqual(@as(usize, 0), res.tokens[0].span.end);
        try std.testing.expect(!res.tokens[0].line_break);
        try std.testing.expect(!res.tokens[0].dollar);
    }

    {
        const ws = "   \t \n\r\n  ";
        var res = try lexChecked(allocator, ws);

        defer res.deinit(allocator);

        try std.testing.expectEqual(lexer.DiagnosticKind.none, res.diagnostic.kind);
        try std.testing.expectEqual(@as(usize, 0), res.comments.len);
        try std.testing.expectEqual(@as(usize, 1), res.tokens.len);
        try std.testing.expectEqual(lexer.Kind.Eof, res.tokens[0].kind);
        try std.testing.expectEqual(ws.len, res.tokens[0].span.start);
        try std.testing.expectEqual(ws.len, res.tokens[0].span.end);
        try std.testing.expect(!res.tokens[0].line_break);
    }

    {
        const src = "alpha\n  beta\r\ngamma \t ";
        var res = try lexChecked(allocator, src);

        defer res.deinit(allocator);

        try std.testing.expectEqual(lexer.DiagnosticKind.none, res.diagnostic.kind);
        try std.testing.expectEqual(@as(usize, 4), res.tokens.len);
        try std.testing.expect(!res.tokens[0].line_break);
        try std.testing.expect(res.tokens[1].line_break);
        try std.testing.expect(res.tokens[2].line_break);
        try std.testing.expect(!res.tokens[3].line_break);
        try std.testing.expectEqual(lexer.Kind.Eof, res.tokens[3].kind);
    }
}

test "all reserved keywords, contextual words, dollar identifiers, and near-misses" {
    const allocator = std.testing.allocator;

    const WordCase = struct {
        text: []const u8,
        kind: lexer.Kind,
        word: lexer.Keyword,
    };
    const reserved = [_]WordCase{
        .{ .text = "export", .kind = .Keyword, .word = .Export },
        .{ .text = "import", .kind = .Keyword, .word = .Import },
        .{ .text = "type", .kind = .Keyword, .word = .Type },
        .{ .text = "enum", .kind = .Keyword, .word = .Enum },
        .{ .text = "const", .kind = .Keyword, .word = .Const },
        .{ .text = "function", .kind = .Keyword, .word = .Function },
        .{ .text = "default", .kind = .Keyword, .word = .Default },
        .{ .text = "return", .kind = .Keyword, .word = .Return },
        .{ .text = "if", .kind = .Keyword, .word = .If },
        .{ .text = "else", .kind = .Keyword, .word = .Else },
        .{ .text = "match", .kind = .Keyword, .word = .Match },
        .{ .text = "switch", .kind = .Keyword, .word = .Switch },
        .{ .text = "case", .kind = .Keyword, .word = .Case },
        .{ .text = "true", .kind = .Keyword, .word = .True },
        .{ .text = "false", .kind = .Keyword, .word = .False },
        .{ .text = "null", .kind = .Keyword, .word = .Null },
        .{ .text = "let", .kind = .Keyword, .word = .Let },
        .{ .text = "var", .kind = .Keyword, .word = .Var },
        .{ .text = "for", .kind = .Keyword, .word = .For },
        .{ .text = "while", .kind = .Keyword, .word = .While },
        .{ .text = "new", .kind = .Keyword, .word = .New },
        .{ .text = "throw", .kind = .Keyword, .word = .Throw },
        .{ .text = "async", .kind = .Keyword, .word = .Async },
        .{ .text = "await", .kind = .Keyword, .word = .Await },
        .{ .text = "break", .kind = .Keyword, .word = .Break },
        .{ .text = "try", .kind = .Keyword, .word = .Try },
        .{ .text = "cancel", .kind = .Keyword, .word = .Cancel },
        .{ .text = "yield", .kind = .Keyword, .word = .Yield },
    };
    const contextual = [_]WordCase{
        .{ .text = "in", .kind = .Identifier, .word = .In },
        .{ .text = "Input", .kind = .Identifier, .word = .UpperInput },
        .{ .text = "Output", .kind = .Identifier, .word = .UpperOutput },
        .{ .text = "from", .kind = .Identifier, .word = .From },
        .{ .text = "store", .kind = .Identifier, .word = .Store },
        .{ .text = "requires", .kind = .Identifier, .word = .Requires },
        .{ .text = "ensures", .kind = .Identifier, .word = .Ensures },
        .{ .text = "_", .kind = .Identifier, .word = .Underscore },
        .{ .text = "queryOne", .kind = .Identifier, .word = .QueryOne },
        .{ .text = "queryMany", .kind = .Identifier, .word = .QueryMany },
        .{ .text = "insert", .kind = .Identifier, .word = .Insert },
        .{ .text = "update", .kind = .Identifier, .word = .Update },
        .{ .text = "delete", .kind = .Identifier, .word = .Delete },
        .{ .text = "transaction", .kind = .Identifier, .word = .Transaction },
        .{ .text = "do", .kind = .Identifier, .word = .Do },
        .{ .text = "loop", .kind = .Identifier, .word = .Loop },
        .{ .text = "next", .kind = .Identifier, .word = .Next },
        .{ .text = "declare", .kind = .Identifier, .word = .Declare },
        .{ .text = "throws", .kind = .Identifier, .word = .Throws },
        .{ .text = "concurrent", .kind = .Identifier, .word = .Concurrent },
        .{ .text = "allocator", .kind = .Identifier, .word = .Allocator },
        .{ .text = "io", .kind = .Identifier, .word = .Io },
        .{ .text = "process", .kind = .Identifier, .word = .Process },
        .{ .text = "as", .kind = .Identifier, .word = .As },
    };

    var combined: std.ArrayList(u8) = .empty;

    defer combined.deinit(allocator);

    for (reserved ++ contextual) |entry| {
        var res = try lexChecked(allocator, entry.text);

        defer res.deinit(allocator);

        try std.testing.expectEqual(lexer.DiagnosticKind.none, res.diagnostic.kind);
        try std.testing.expectEqual(@as(usize, 2), res.tokens.len);
        try std.testing.expectEqual(entry.kind, res.tokens[0].kind);
        try std.testing.expectEqual(entry.word, res.tokens[0].word);
        try std.testing.expectEqual(@as(usize, 0), res.tokens[0].span.start);
        try std.testing.expectEqual(entry.text.len, res.tokens[0].span.end);
        try std.testing.expect(!res.tokens[0].dollar);
        try std.testing.expectEqual(lexer.Kind.Eof, res.tokens[1].kind);
        if (combined.items.len > 0) try combined.append(allocator, ' ');
        try combined.appendSlice(allocator, entry.text);
    }

    try expectParity(allocator, combined.items);

    {
        const extras = "$in $ctx u64 exports importx transactions truet _0";
        var res = try lexChecked(allocator, extras);

        defer res.deinit(allocator);

        try std.testing.expectEqual(lexer.DiagnosticKind.none, res.diagnostic.kind);
        try std.testing.expectEqual(@as(usize, 9), res.tokens.len);
        // $in
        try std.testing.expectEqual(lexer.Kind.Identifier, res.tokens[0].kind);
        try std.testing.expect(res.tokens[0].dollar);
        try std.testing.expect(res.tokens[0].word != .In);
        try std.testing.expectEqualStrings("$in", extras[res.tokens[0].span.start..res.tokens[0].span.end]);
        // $ctx
        try std.testing.expectEqual(lexer.Kind.Identifier, res.tokens[1].kind);
        try std.testing.expect(res.tokens[1].dollar);
        try std.testing.expectEqualStrings("$ctx", extras[res.tokens[1].span.start..res.tokens[1].span.end]);

        // u64 and near-misses
        for (res.tokens[2..8]) |tok| {
            try std.testing.expectEqual(lexer.Kind.Identifier, tok.kind);
            try std.testing.expect(!tok.dollar);
            try std.testing.expect(tok.word == .Dead or tok.word == .Root);
        }
    }
}

test "all operators and punctuation symbols" {
    const allocator = std.testing.allocator;

    const OpCase = struct {
        text: []const u8,
        symbol: lexer.Symbol,
    };
    const ops = [_]OpCase{
        .{ .text = "{", .symbol = .OpenBrace },
        .{ .text = "}", .symbol = .CloseBrace },
        .{ .text = "(", .symbol = .OpenParen },
        .{ .text = ")", .symbol = .CloseParen },
        .{ .text = "[", .symbol = .OpenBracket },
        .{ .text = "]", .symbol = .CloseBracket },
        .{ .text = ":", .symbol = .Colon },
        .{ .text = ";", .symbol = .Semicolon },
        .{ .text = ",", .symbol = .Comma },
        .{ .text = ".", .symbol = .Dot },
        .{ .text = "?", .symbol = .Question },
        .{ .text = "+", .symbol = .Plus },
        .{ .text = "-", .symbol = .Minus },
        .{ .text = "*", .symbol = .Star },
        .{ .text = "/", .symbol = .Slash },
        .{ .text = "%", .symbol = .Percent },
        .{ .text = "<", .symbol = .Less },
        .{ .text = ">", .symbol = .Greater },
        .{ .text = "=", .symbol = .Assign },
        .{ .text = "!", .symbol = .Not },
        .{ .text = "&", .symbol = .Ampersand },
        .{ .text = "|", .symbol = .Pipe },
        .{ .text = "=>", .symbol = .Arrow },
        .{ .text = "->", .symbol = .Pipeline },
        .{ .text = "==", .symbol = .Equal },
        .{ .text = "!=", .symbol = .NotEqual },
        .{ .text = "<=", .symbol = .LessEqual },
        .{ .text = ">=", .symbol = .GreaterEqual },
        .{ .text = "??", .symbol = .Coalesce },
        .{ .text = "&&", .symbol = .And },
        .{ .text = "||", .symbol = .Or },
        .{ .text = "...", .symbol = .Spread },
        .{ .text = "..", .symbol = .Range },
        .{ .text = "#", .symbol = .Hash },
        .{ .text = "^", .symbol = .Caret },
        .{ .text = "~", .symbol = .Tilde },
        .{ .text = "<<", .symbol = .ShiftLeft },
        .{ .text = ">>", .symbol = .ShiftRight },
        .{ .text = "+%", .symbol = .WrapAdd },
        .{ .text = "-%", .symbol = .WrapSub },
        .{ .text = "*%", .symbol = .WrapMul },
        .{ .text = "-|", .symbol = .SatSub },
    };

    var combined: std.ArrayList(u8) = .empty;

    defer combined.deinit(allocator);

    for (ops) |op| {
        var res = try lexChecked(allocator, op.text);

        defer res.deinit(allocator);

        try std.testing.expectEqual(lexer.DiagnosticKind.none, res.diagnostic.kind);
        try std.testing.expectEqual(@as(usize, 2), res.tokens.len);
        try std.testing.expectEqual(lexer.Kind.Punctuation, res.tokens[0].kind);
        try std.testing.expectEqual(op.symbol, res.tokens[0].symbol);
        try std.testing.expectEqual(@as(usize, 0), res.tokens[0].span.start);
        try std.testing.expectEqual(op.text.len, res.tokens[0].span.end);
        if (combined.items.len > 0) try combined.append(allocator, ' ');
        try combined.appendSlice(allocator, op.text);
    }

    var all_res = try lexChecked(allocator, combined.items);

    defer all_res.deinit(allocator);

    try std.testing.expectEqual(ops.len + 1, all_res.tokens.len);

    for (ops, 0..) |op, idx| {
        try std.testing.expectEqual(lexer.Kind.Punctuation, all_res.tokens[idx].kind);
        try std.testing.expectEqual(op.symbol, all_res.tokens[idx].symbol);
        try std.testing.expectEqualStrings(op.text, combined.items[all_res.tokens[idx].span.start..all_res.tokens[idx].span.end]);
    }
}

test "numbers including underscores, exponents, hex, dot method access, and ranges" {
    const allocator = std.testing.allocator;

    const valid_nums = [_][]const u8{
        "0",
        "1_000",
        "1.25e+2",
        "2.5E-1",
        "0xdead_beef",
        "0Xff",
        "1_000.25_5e-1_0",
        "0xABCDEF_01",
    };

    for (valid_nums) |num| {
        var res = try lexChecked(allocator, num);

        defer res.deinit(allocator);

        try std.testing.expectEqual(lexer.DiagnosticKind.none, res.diagnostic.kind);
        try std.testing.expectEqual(@as(usize, 2), res.tokens.len);
        try std.testing.expectEqual(lexer.Kind.Number, res.tokens[0].kind);
        try std.testing.expectEqualStrings(num, num[res.tokens[0].span.start..res.tokens[0].span.end]);
    }

    {
        const dot_src = "0xff.is_zero";
        var res = try lexChecked(allocator, dot_src);

        defer res.deinit(allocator);

        try std.testing.expectEqual(lexer.DiagnosticKind.none, res.diagnostic.kind);
        try std.testing.expectEqual(@as(usize, 4), res.tokens.len);
        try std.testing.expectEqual(lexer.Kind.Number, res.tokens[0].kind);
        try std.testing.expectEqualStrings("0xff", dot_src[res.tokens[0].span.start..res.tokens[0].span.end]);
        try std.testing.expectEqual(lexer.Kind.Punctuation, res.tokens[1].kind);
        try std.testing.expectEqual(lexer.Symbol.Dot, res.tokens[1].symbol);
        try std.testing.expectEqual(lexer.Kind.Identifier, res.tokens[2].kind);
        try std.testing.expectEqualStrings("is_zero", dot_src[res.tokens[2].span.start..res.tokens[2].span.end]);
    }

    {
        const range_src = "1..5";
        var res = try lexChecked(allocator, range_src);

        defer res.deinit(allocator);

        try std.testing.expectEqual(lexer.DiagnosticKind.none, res.diagnostic.kind);
        try std.testing.expectEqual(@as(usize, 4), res.tokens.len);
        try std.testing.expectEqual(lexer.Kind.Number, res.tokens[0].kind);
        try std.testing.expectEqualStrings("1", range_src[res.tokens[0].span.start..res.tokens[0].span.end]);
        try std.testing.expectEqual(lexer.Kind.Punctuation, res.tokens[1].kind);
        try std.testing.expectEqual(lexer.Symbol.Range, res.tokens[1].symbol);
        try std.testing.expectEqual(lexer.Kind.Number, res.tokens[2].kind);
        try std.testing.expectEqualStrings("5", range_src[res.tokens[2].span.start..res.tokens[2].span.end]);
    }
}

test "strings, character literals, and comments" {
    const allocator = std.testing.allocator;

    {
        const s = "\"hello\\n\\t\\\"\\\\中文🌱\"";
        var res = try lexChecked(allocator, s);

        defer res.deinit(allocator);

        try std.testing.expectEqual(lexer.DiagnosticKind.none, res.diagnostic.kind);
        try std.testing.expectEqual(@as(usize, 2), res.tokens.len);
        try std.testing.expectEqual(lexer.Kind.String, res.tokens[0].kind);
        try std.testing.expectEqualStrings(s, s[res.tokens[0].span.start..res.tokens[0].span.end]);
    }

    const chars = [_][]const u8{
        "'a'",
        "'\\n'",
        "'\\r'",
        "'\\t'",
        "'\\x7f'",
        "'\\''",
        "'\\\"'",
        "'\\\\'",
    };

    for (chars) |ch| {
        var res = try lexChecked(allocator, ch);

        defer res.deinit(allocator);

        try std.testing.expectEqual(lexer.DiagnosticKind.none, res.diagnostic.kind);
        try std.testing.expectEqual(@as(usize, 2), res.tokens.len);
        try std.testing.expectEqual(lexer.Kind.Char, res.tokens[0].kind);
        try std.testing.expectEqualStrings(ch, ch[res.tokens[0].span.start..res.tokens[0].span.end]);
    }

    {
        const src = "// a\r\nconst x = /* inline */ 1 /* multi\nline */ + 2\n// eof";
        var res = try lexChecked(allocator, src);

        defer res.deinit(allocator);

        try std.testing.expectEqual(lexer.DiagnosticKind.none, res.diagnostic.kind);
        try std.testing.expectEqual(@as(usize, 4), res.comments.len);
        try std.testing.expectEqualStrings("// a", src[res.comments[0].start..res.comments[0].end]);
        try std.testing.expectEqualStrings("/* inline */", src[res.comments[1].start..res.comments[1].end]);
        try std.testing.expectEqualStrings("/* multi\nline */", src[res.comments[2].start..res.comments[2].end]);
        try std.testing.expectEqualStrings("// eof", src[res.comments[3].start..res.comments[3].end]);
        // `const` follows `// a\r\n`, `1` follows `/* inline */`, `+` follows `/* multi\nline */`
        try std.testing.expectEqual(lexer.Kind.Keyword, res.tokens[0].kind);
        try std.testing.expect(!res.tokens[0].line_break);
        try std.testing.expectEqual(lexer.Kind.Number, res.tokens[3].kind);
        try std.testing.expect(!res.tokens[3].line_break);
        try std.testing.expectEqual(lexer.Symbol.Plus, res.tokens[4].symbol);
        try std.testing.expect(res.tokens[4].line_break);
    }
}

test "nested template literals and interpolation edge cases" {
    const allocator = std.testing.allocator;

    const samples = [_][]const u8{
        "`head ${ `nested ${ x + \"}\\\"\" /* comment */ }` } tail`",
        "`a ${ { k: 1, v: `b ${ c }` } } d`",
        "`esc \\` \\$ \\\" \\\\ \\n \\r \\t`",
        "`line ${ // }\n x + /* }\n*/ '`' } end`",
    };

    for (samples) |sample| {
        var res = try lexChecked(allocator, sample);

        defer res.deinit(allocator);

        try std.testing.expectEqual(lexer.DiagnosticKind.none, res.diagnostic.kind);
        try std.testing.expectEqual(@as(usize, 2), res.tokens.len);
        try std.testing.expectEqual(lexer.Kind.Template, res.tokens[0].kind);
        try std.testing.expectEqual(@as(usize, 0), res.tokens[0].span.start);
        try std.testing.expectEqual(sample.len, res.tokens[0].span.end);
        try std.testing.expectEqual(lexer.Kind.Eof, res.tokens[1].kind);
    }
}

test "negative error diagnostics match between scalar and SIMD" {
    const allocator = std.testing.allocator;

    const bad_inputs = [_][]const u8{
        "\xff",
        "const a = \xff",
        "@",
        "a @ b",
        "\"\\q\"",
        "\"a\nb\"",
        "'a\nb'",
        "\"unterminated",
        "\"unterminated\\",
        "'a",
        "'\\x7",
        "'\\",
        "/* unterminated",
        "`unterminated",
        "`unterminated\\",
        "`\\q`",
        "`${ x",
        "`${ /* unterminated",
        "0x",
        "0x_1",
        "0x0__0",
        "0x1_",
        "1__0",
        "1_.",
        "1e",
        "1e+",
    };

    for (bad_inputs) |bad| {
        var res = try lexChecked(allocator, bad);

        defer res.deinit(allocator);

        try std.testing.expect(res.diagnostic.kind != .none);
    }

    // Nested template depth > 16 parity check, and > 256 guaranteed diagnostic check
    {
        var depth17: std.ArrayList(u8) = .empty;

        defer depth17.deinit(allocator);

        for (0..17) |_| try depth17.appendSlice(allocator, "`${");
        try depth17.appendSlice(allocator, "x");
        for (0..17) |_| try depth17.appendSlice(allocator, "}`");
        try expectParity(allocator, depth17.items);

        var depth257: std.ArrayList(u8) = .empty;

        defer depth257.deinit(allocator);

        for (0..257) |_| try depth257.appendSlice(allocator, "`${");
        try depth257.appendSlice(allocator, "x");
        for (0..257) |_| try depth257.appendSlice(allocator, "}`");

        var res = try lexChecked(allocator, depth257.items);

        defer res.deinit(allocator);

        try std.testing.expect(res.diagnostic.kind != .none);
    }
}

test "64-byte alignment boundary stress test across offsets 0..66" {
    const allocator = std.testing.allocator;

    const payload =
        \\import { Input, Output } from "./mod"
        \\export default function ($in: Input): Output {
        \\    const n = 0xdead_beef + 1_000 + 1.25e+2
        \\    const s = "hello\n\t\"\\中文🌱"
        \\    const c = '\x7f'
        \\    // line comment
        \\    /* block
        \\       comment */
        \\    const t = `head ${ `nested ${ n + "}\"" /* c */ }` } tail`
        \\    return n == 0 ? [1..5, ...arr] : (a << 1) +% (b -| c)
        \\}
    ;

    var buf: std.ArrayList(u8) = .empty;

    defer buf.deinit(allocator);

    for (0..67) |pad| {
        buf.clearRetainingCapacity();

        try buf.appendNTimes(allocator, ' ', pad);
        try buf.appendSlice(allocator, payload);
        try expectParity(allocator, buf.items);
    }

    for (0..67) |pad| {
        buf.clearRetainingCapacity();

        try buf.appendSlice(allocator, "//");
        try buf.appendNTimes(allocator, 'a', pad);
        try buf.append(allocator, '\n');
        try buf.appendSlice(allocator, payload);
        try expectParity(allocator, buf.items);
    }
}

test "built-in and repository ZX corpus differential parity" {
    const allocator = std.testing.allocator;

    for ([_][]const u8{
        "export default function add(a: u32, b: u32): u32 { return a +% b }",
        "import json from \"std:json\"\n// Unicode\nconst text = json.stringify(\"字🚀\")",
        "const message = `value: ${ 0x10 + 1_000 }`\n",
    }) |source| {
        var result = try lexChecked(allocator, source);

        defer result.deinit(allocator);

        try std.testing.expectEqual(lexer.DiagnosticKind.none, result.diagnostic.kind);
        try std.testing.expect(result.tokens.len > 1);
        try std.testing.expectEqual(lexer.Kind.Eof, result.tokens[result.tokens.len - 1].kind);
    }

    if (bench_config.zx_corpus_dir.len == 0) return;

    const io = std.testing.io;
    var dir = try std.Io.Dir.cwd().openDir(io, bench_config.zx_corpus_dir, .{ .iterate = true });

    defer dir.close(io);

    var walker = try dir.walk(allocator);

    defer walker.deinit();

    var file_count: usize = 0;

    while (try walker.next(io)) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.basename, ".zx")) continue;

        const source = try entry.dir.readFileAlloc(io, entry.basename, allocator, .limited(16 * 1024 * 1024));

        defer allocator.free(source);

        try expectParity(allocator, source);

        file_count += 1;
    }

    try std.testing.expect(file_count > 0);
}
