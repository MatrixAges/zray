const std = @import("std");
const zx = @import("zx");
const zsimd = @import("zsimd");
const lexer = zsimd.lexer;
const generated = zx.facade.Operation(@import("generated"), "Lexer", "lexer");

fn expectedDiagnosticCode(kind: lexer.DiagnosticKind) []const u8 {
    return switch (kind) {
        .none => "",
        .template_nesting_limit => "syntax",
        else => "lexical",
    };
}

fn assertDiagnosticMatches(ref_diag: lexer.Diagnostic, zx_diag: anytype) !void {
    const expected_code = expectedDiagnosticCode(ref_diag.kind);

    try std.testing.expectEqualStrings(expected_code, zx_diag.code);
    try std.testing.expectEqual(@as(u64, ref_diag.start), zx_diag.start);
    try std.testing.expectEqual(@as(u64, ref_diag.end), zx_diag.end);

    switch (ref_diag.kind) {
        .none => try std.testing.expectEqualStrings("", zx_diag.message),
        .invalid_utf8 => try std.testing.expectEqualStrings("source must be valid UTF-8", zx_diag.message),
        .unexpected_character => try std.testing.expectEqualStrings("unexpected character", zx_diag.message),
        .unsupported_string_escape => {
            const ok = std.mem.eql(u8, zx_diag.message, "unsupported string escape") or
                std.mem.eql(u8, zx_diag.message, "unsupported template escape");

            try std.testing.expect(ok);
        },
        .unescaped_control => try std.testing.expectEqualStrings("control characters must be escaped in strings", zx_diag.message),
        .unterminated_string => try std.testing.expectEqualStrings("unterminated string", zx_diag.message),
        .unterminated_char => try std.testing.expectEqualStrings("unterminated character literal", zx_diag.message),
        .unterminated_block_comment => {
            const ok = std.mem.eql(u8, zx_diag.message, "unterminated block comment") or
                std.mem.eql(u8, zx_diag.message, "unterminated comment in template");

            try std.testing.expect(ok);
        },
        .unterminated_template => try std.testing.expectEqualStrings("unterminated template string", zx_diag.message),
        .unterminated_interpolation => try std.testing.expectEqualStrings("unterminated template interpolation", zx_diag.message),
        .invalid_hex_literal => try std.testing.expectEqualStrings("a hexadecimal literal requires at least one digit", zx_diag.message),
        .invalid_binary_literal => try std.testing.expectEqualStrings("a binary literal requires at least one digit", zx_diag.message),
        .invalid_octal_literal => try std.testing.expectEqualStrings("an octal literal requires at least one digit", zx_diag.message),
        .invalid_number_separators => {
            const ok = std.mem.eql(u8, zx_diag.message, "digit separators must occur between digits") or
                std.mem.eql(u8, zx_diag.message, "an exponent requires at least one digit");

            try std.testing.expect(ok);
        },
        .template_nesting_limit => try std.testing.expectEqualStrings("template nesting exceeds 256 levels", zx_diag.message),
    }
}

fn assertFullParity(ref: lexer.Result, zx_res: generated.Output) !void {
    try assertDiagnosticMatches(ref.diagnostic, zx_res.diagnostic);
    try std.testing.expectEqual(ref.comments.len, zx_res.comments.len);

    for (ref.comments, zx_res.comments) |rc, zc| {
        try std.testing.expectEqual(@as(u64, rc.start), zc.start);
        try std.testing.expectEqual(@as(u64, rc.end), zc.end);
    }

    try std.testing.expectEqual(ref.tokens.len, zx_res.tokens.len);

    for (ref.tokens, zx_res.tokens) |rt, zt| {
        try std.testing.expectEqualStrings(@tagName(rt.kind), @tagName(zt.kind));
        try std.testing.expectEqualStrings(@tagName(rt.word), @tagName(zt.word));
        try std.testing.expectEqualStrings(@tagName(rt.symbol), @tagName(zt.symbol));
        try std.testing.expectEqual(@as(u64, rt.span.start), zt.span.start);
        try std.testing.expectEqual(@as(u64, rt.span.end), zt.span.end);
        try std.testing.expectEqual(rt.line_break, zt.line_break);
        try std.testing.expectEqual(rt.dollar, zt.dollar);
    }
}

fn expectParity(allocator: std.mem.Allocator, source: []const u8) !void {
    var ref = try lexer.lexScalar(allocator, source);

    defer ref.deinit(allocator);

    var ref_simd = try lexer.lexSimd(allocator, source);

    defer ref_simd.deinit(allocator);

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const zx_res = try generated.executeCanonical(arena.allocator(), source);

    try assertFullParity(ref, zx_res);
    try assertFullParity(ref_simd, zx_res);
}

fn lexParityChecked(allocator: std.mem.Allocator, source: []const u8) !lexer.Result {
    var ref = try lexer.lexScalar(allocator, source);

    errdefer ref.deinit(allocator);

    var ref_simd = try lexer.lexSimd(allocator, source);

    defer ref_simd.deinit(allocator);

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const zx_res = try generated.executeCanonical(arena.allocator(), source);

    try assertFullParity(ref, zx_res);
    try assertFullParity(ref_simd, zx_res);

    return ref;
}

fn openCorpusDir(io: std.Io, primary: []const u8, fallback: []const u8) !std.Io.Dir {
    return std.Io.Dir.cwd().openDir(io, primary, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return std.Io.Dir.cwd().openDir(io, fallback, .{ .iterate = true }),
        else => return err,
    };
}

fn verifyDirectoryZxParity(allocator: std.mem.Allocator, io: std.Io, primary: []const u8, fallback: []const u8) !usize {
    var dir = try openCorpusDir(io, primary, fallback);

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

    return file_count;
}

test "empty, whitespace, CRLF, and line_break tracking" {
    const allocator = std.testing.allocator;

    {
        var res = try lexParityChecked(allocator, "");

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
        var res = try lexParityChecked(allocator, ws);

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
        var res = try lexParityChecked(allocator, src);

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

test "all 28 reserved keywords, 24 contextual words, $in, and near-misses" {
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
        var res = try lexParityChecked(allocator, entry.text);

        defer res.deinit(allocator);

        try std.testing.expectEqual(@as(usize, 2), res.tokens.len);
        try std.testing.expectEqual(entry.kind, res.tokens[0].kind);
        try std.testing.expectEqual(entry.word, res.tokens[0].word);
        try std.testing.expect(!res.tokens[0].dollar);
        if (combined.items.len > 0) try combined.append(allocator, ' ');
        try combined.appendSlice(allocator, entry.text);
    }

    try expectParity(allocator, combined.items);

    {
        const extras = "$in $ctx u64 exports importx transactions truet _0";
        var res = try lexParityChecked(allocator, extras);

        defer res.deinit(allocator);

        try std.testing.expectEqual(@as(usize, 9), res.tokens.len);
        try std.testing.expectEqual(lexer.Kind.Identifier, res.tokens[0].kind);
        try std.testing.expect(res.tokens[0].dollar);
        try std.testing.expect(res.tokens[0].word != .In);
        try std.testing.expectEqualStrings("$in", extras[res.tokens[0].span.start..res.tokens[0].span.end]);
    }
}

test "all 42 punctuation and operator symbols" {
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
        var res = try lexParityChecked(allocator, op.text);

        defer res.deinit(allocator);

        try std.testing.expectEqual(@as(usize, 2), res.tokens.len);
        try std.testing.expectEqual(lexer.Kind.Punctuation, res.tokens[0].kind);
        try std.testing.expectEqual(op.symbol, res.tokens[0].symbol);
        if (combined.items.len > 0) try combined.append(allocator, ' ');
        try combined.appendSlice(allocator, op.text);
    }

    try expectParity(allocator, combined.items);
}

test "numbers, hex, float, exponents, ranges, and dot method access" {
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
        "0b0",
        "0b1010_0101",
        "0B1111_0000",
        "0o0",
        "0o755",
        "0O12_34_56_70",
    };

    for (valid_nums) |num| {
        var res = try lexParityChecked(allocator, num);

        defer res.deinit(allocator);

        try std.testing.expectEqual(lexer.Kind.Number, res.tokens[0].kind);
    }

    try expectParity(allocator, "0xff.is_zero");
    try expectParity(allocator, "0b1010.is_zero");
    try expectParity(allocator, "0o755.is_zero");
    try expectParity(allocator, "1..5");
}

test "strings, character literals, UTF-8, and comments" {
    const allocator = std.testing.allocator;

    try expectParity(allocator, "\"hello\\n\\t\\\"\\\\中文🌱\"");
    try expectParity(allocator, "\"\\0\"");
    try expectParity(allocator, "\"\\x00\"");
    try expectParity(allocator, "\"\\x41\\0\\x7f\\xc3\\xa9\"");
    try expectParity(allocator, "\"prefix\\0suffix\\x41tail\"");

    const chars = [_][]const u8{
        "'a'",
        "'\\0'",
        "'\\n'",
        "'\\r'",
        "'\\t'",
        "'\\x7f'",
        "'\\''",
        "'\\\"'",
        "'\\\\'",
    };

    for (chars) |ch| {
        try expectParity(allocator, ch);
    }

    try expectParity(allocator, "// a\r\nconst x = /* inline */ 1 /* multi\nline */ + 2\n// eof");
}

test "nested template literals and interpolations" {
    const allocator = std.testing.allocator;

    const samples = [_][]const u8{
        "`head ${ `nested ${ x + \"}\\\"\" /* comment */ }` } tail`",
        "`a ${ { k: 1, v: `b ${ c }` } } d`",
        "`esc \\` \\$ \\\" \\\\ \\n \\r \\t`",
        "`line ${ // }\n x + /* }\n*/ '`' } end`",
    };

    for (samples) |sample| {
        var res = try lexParityChecked(allocator, sample);

        defer res.deinit(allocator);

        try std.testing.expectEqual(lexer.Kind.Template, res.tokens[0].kind);
    }

    var depth17: std.ArrayList(u8) = .empty;

    defer depth17.deinit(allocator);

    for (0..17) |_| try depth17.appendSlice(allocator, "`${");
    try depth17.appendSlice(allocator, "x");
    for (0..17) |_| try depth17.appendSlice(allocator, "}`");
    try expectParity(allocator, depth17.items);
}

test "negative diagnostics parity including invalid_utf8 priority" {
    const allocator = std.testing.allocator;

    const DiagnosticCase = struct {
        input: []const u8,
        code: []const u8,
        message: []const u8,
    };
    const cases = [_]DiagnosticCase{
        .{ .input = "\xff", .code = "lexical", .message = "source must be valid UTF-8" },
        .{ .input = "const a = \xff", .code = "lexical", .message = "source must be valid UTF-8" },
        .{ .input = "@ \xff", .code = "lexical", .message = "source must be valid UTF-8" },
        .{ .input = "@", .code = "lexical", .message = "unexpected character" },
        .{ .input = "a @ b", .code = "lexical", .message = "unexpected character" },
        .{ .input = "\"\\q\"", .code = "lexical", .message = "unsupported string escape" },
        .{ .input = "\"a\nb\"", .code = "lexical", .message = "control characters must be escaped in strings" },
        .{ .input = "'a\nb'", .code = "lexical", .message = "control characters must be escaped in strings" },
        .{ .input = "\"unterminated", .code = "lexical", .message = "unterminated string" },
        .{ .input = "\"unterminated\\", .code = "lexical", .message = "unterminated string" },
        .{ .input = "'a", .code = "lexical", .message = "unterminated character literal" },
        .{ .input = "'\\x7", .code = "lexical", .message = "unterminated character literal" },
        .{ .input = "'\\", .code = "lexical", .message = "unterminated character literal" },
        .{ .input = "'\\x7g'", .code = "lexical", .message = "unsupported string escape" },
        .{ .input = "/* unterminated", .code = "lexical", .message = "unterminated block comment" },
        .{ .input = "`unterminated", .code = "lexical", .message = "unterminated template string" },
        .{ .input = "`unterminated\\", .code = "lexical", .message = "unterminated template string" },
        .{ .input = "`\\q`", .code = "lexical", .message = "unsupported template escape" },
        .{ .input = "`${ x", .code = "lexical", .message = "unterminated template interpolation" },
        .{ .input = "`${ /* unterminated", .code = "lexical", .message = "unterminated comment in template" },
        .{ .input = "0x", .code = "lexical", .message = "a hexadecimal literal requires at least one digit" },
        .{ .input = "0x_1", .code = "lexical", .message = "digit separators must occur between digits" },
        .{ .input = "0x0__0", .code = "lexical", .message = "digit separators must occur between digits" },
        .{ .input = "0x1_", .code = "lexical", .message = "digit separators must occur between digits" },
        .{ .input = "1__0", .code = "lexical", .message = "digit separators must occur between digits" },
        .{ .input = "1_.", .code = "lexical", .message = "digit separators must occur between digits" },
        .{ .input = "1e", .code = "lexical", .message = "an exponent requires at least one digit" },
        .{ .input = "1e+", .code = "lexical", .message = "an exponent requires at least one digit" },
        .{ .input = "0b", .code = "lexical", .message = "a binary literal requires at least one digit" },
        .{ .input = "0B", .code = "lexical", .message = "a binary literal requires at least one digit" },
        .{ .input = "0b2", .code = "lexical", .message = "a binary literal requires at least one digit" },
        .{ .input = "0b_1", .code = "lexical", .message = "digit separators must occur between digits" },
        .{ .input = "0b0__0", .code = "lexical", .message = "digit separators must occur between digits" },
        .{ .input = "0b1_", .code = "lexical", .message = "digit separators must occur between digits" },
        .{ .input = "0o", .code = "lexical", .message = "an octal literal requires at least one digit" },
        .{ .input = "0O", .code = "lexical", .message = "an octal literal requires at least one digit" },
        .{ .input = "0o8", .code = "lexical", .message = "an octal literal requires at least one digit" },
        .{ .input = "0o_1", .code = "lexical", .message = "digit separators must occur between digits" },
        .{ .input = "0o0__0", .code = "lexical", .message = "digit separators must occur between digits" },
        .{ .input = "0o7_", .code = "lexical", .message = "digit separators must occur between digits" },
        .{ .input = "\"\\08\"", .code = "lexical", .message = "unsupported string escape" },
        .{ .input = "\"\\052\"", .code = "lexical", .message = "unsupported string escape" },
        .{ .input = "\"\\00\"", .code = "lexical", .message = "unsupported string escape" },
        .{ .input = "\"\\x\"", .code = "lexical", .message = "unsupported string escape" },
        .{ .input = "\"\\x4\"", .code = "lexical", .message = "unsupported string escape" },
        .{ .input = "\"\\xG0\"", .code = "lexical", .message = "unsupported string escape" },
        .{ .input = "\"\\x4G\"", .code = "lexical", .message = "unsupported string escape" },
        .{ .input = "\"\\X41\"", .code = "lexical", .message = "unsupported string escape" },
        .{ .input = "\"abc\\x", .code = "lexical", .message = "unterminated string" },
        .{ .input = "\"abc\\x4", .code = "lexical", .message = "unterminated string" },
        .{ .input = "\"abc\\0", .code = "lexical", .message = "unterminated string" },
        .{ .input = "\"abc\\xG", .code = "lexical", .message = "unsupported string escape" },
    };

    for (cases) |c| {
        var ref = try lexer.lexScalar(allocator, c.input);

        defer ref.deinit(allocator);

        var ref_simd = try lexer.lexSimd(allocator, c.input);

        defer ref_simd.deinit(allocator);

        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        const zx_res = try generated.executeCanonical(arena.allocator(), c.input);

        try assertFullParity(ref, zx_res);
        try assertFullParity(ref_simd, zx_res);
        try std.testing.expect(ref.diagnostic.kind != .none);
        try std.testing.expectEqualStrings(c.code, zx_res.diagnostic.code);
        try std.testing.expectEqualStrings(c.message, zx_res.diagnostic.message);
    }

    var depth257: std.ArrayList(u8) = .empty;

    defer depth257.deinit(allocator);

    for (0..257) |_| try depth257.appendSlice(allocator, "`${");
    try depth257.appendSlice(allocator, "x");
    for (0..257) |_| try depth257.appendSlice(allocator, "}`");

    var res = try lexParityChecked(allocator, depth257.items);

    defer res.deinit(allocator);

    try std.testing.expectEqual(lexer.DiagnosticKind.template_nesting_limit, res.diagnostic.kind);
}

test "64-byte alignment boundary stress across offsets 0..66" {
    const allocator = std.testing.allocator;

    const payload =
        \\import { Input, Output } from "./mod"
        \\export default function ($in: Input): Output {
        \\    const n = 0xdead_beef + 0b1010_0101 + 0B11 + 0o755 + 0O12_34 + 1_000 + 1.25e+2
        \\    const s = "hello\n\t\"\\\0\x41\x7f\xc3\xa9中文🌱"
        \\    const c = '\x7f'
        \\    const nul = '\0'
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

test "compiler lexer and std float/json ZX corpus parity" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;

    const lexer_count = try verifyDirectoryZxParity(
        allocator,
        io,
        "../compiler/src/zx/frontend/lexer",
        "packages/compiler/src/zx/frontend/lexer",
    );

    try std.testing.expect(lexer_count > 0);

    const float_count = try verifyDirectoryZxParity(
        allocator,
        io,
        "../std/src/float",
        "packages/std/src/float",
    );

    try std.testing.expect(float_count > 0);

    const json_count = try verifyDirectoryZxParity(
        allocator,
        io,
        "../std/src/json",
        "packages/std/src/json",
    );

    try std.testing.expect(json_count > 0);
}
