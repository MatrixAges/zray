const std = @import("std");
const builtin = @import("builtin");
const simd = @import("simd_ops.zig");
const utf = @import("utf.zig");
const Vec16 = simd.Vec16;
const Block64 = simd.Block64;
const UtfScalar = utf.Utf(true);
const UtfSimd = utf.Utf(false);

pub const Kind = enum {
    Identifier,
    Keyword,
    Number,
    String,
    Char,
    Template,
    Punctuation,
    Eof,
};

pub const Symbol = enum {
    None,
    OpenBrace,
    CloseBrace,
    OpenParen,
    CloseParen,
    OpenBracket,
    CloseBracket,
    Colon,
    Semicolon,
    Comma,
    Dot,
    Question,
    Plus,
    Minus,
    Star,
    Slash,
    Percent,
    Less,
    Greater,
    Assign,
    Not,
    Ampersand,
    Pipe,
    Arrow,
    Pipeline,
    Equal,
    NotEqual,
    LessEqual,
    GreaterEqual,
    Coalesce,
    And,
    Or,
    Spread,
    Range,
    Hash,
    Caret,
    Tilde,
    ShiftLeft,
    ShiftRight,
    WrapAdd,
    WrapSub,
    WrapMul,
    SatSub,
};

pub const Keyword = enum {
    Root,
    Dead,
    UpperInput,
    UpperOutput,
    Underscore,
    Allocator,
    As,
    Async,
    Await,
    Break,
    Cancel,
    Case,
    Concurrent,
    Const,
    Declare,
    Default,
    Delete,
    Do,
    Else,
    Ensures,
    Enum,
    Export,
    False,
    For,
    From,
    Function,
    If,
    Import,
    In,
    Insert,
    Io,
    Let,
    Loop,
    Match,
    New,
    Next,
    Null,
    Process,
    QueryMany,
    QueryOne,
    Requires,
    Return,
    Store,
    Switch,
    Throw,
    Throws,
    Transaction,
    True,
    Try,
    Type,
    Update,
    Var,
    While,
    Yield,
};

pub const Span = struct {
    start: usize,
    end: usize,
};

pub const Token = struct {
    kind: Kind,
    word: Keyword,
    symbol: Symbol,
    span: Span,
    line_break: bool,
    dollar: bool,
};

pub const DiagnosticKind = enum {
    none,
    invalid_utf8,
    unexpected_character,
    unsupported_string_escape,
    unescaped_control,
    unterminated_string,
    unterminated_char,
    unterminated_block_comment,
    unterminated_template,
    unterminated_interpolation,
    invalid_hex_literal,
    invalid_binary_literal,
    invalid_octal_literal,
    invalid_number_separators,
    template_nesting_limit,
};

pub const Diagnostic = struct {
    kind: DiagnosticKind,
    start: usize,
    end: usize,
};

pub const Result = struct {
    tokens: []Token,
    comments: []Span,
    diagnostic: Diagnostic,
    pub fn deinit(self: Result, allocator: std.mem.Allocator) void {
        allocator.free(self.tokens);
        allocator.free(self.comments);
    }
};

fn pack8(comptime s: []const u8) u64 {
    @setEvalBranchQuota(4000);

    var out: [8]u8 = @splat(0);

    for (s, 0..) |c, i| out[i] = c;

    return std.mem.readInt(u64, &out, .little);
}

fn packTail(comptime s: []const u8) u32 {
    var out: [4]u8 = @splat(0);

    for (s[8..], 0..) |c, i| out[i] = c;

    return std.mem.readInt(u32, &out, .little);
}

const PackedZxKw = struct {
    const underscore = pack8("_");
    const kw_if = pack8("if");
    const kw_in = pack8("in");
    const kw_do = pack8("do");
    const kw_io = pack8("io");
    const kw_as = pack8("as");
    const kw_var = pack8("var");
    const kw_for = pack8("for");
    const kw_let = pack8("let");
    const kw_new = pack8("new");
    const kw_try = pack8("try");
    const kw_type = pack8("type");
    const kw_case = pack8("case");
    const kw_else = pack8("else");
    const kw_true = pack8("true");
    const kw_null = pack8("null");
    const kw_from = pack8("from");
    const kw_enum = pack8("enum");
    const kw_loop = pack8("loop");
    const kw_next = pack8("next");
    const kw_async = pack8("async");
    const kw_yield = pack8("yield");
    const kw_while = pack8("while");
    const kw_store = pack8("store");
    const kw_false = pack8("false");
    const kw_match = pack8("match");
    const kw_break = pack8("break");
    const kw_await = pack8("await");
    const kw_const = pack8("const");
    const kw_upper_input = pack8("Input");
    const kw_throw = pack8("throw");
    const kw_update = pack8("update");
    const kw_delete = pack8("delete");
    const kw_switch = pack8("switch");
    const kw_cancel = pack8("cancel");
    const kw_return = pack8("return");
    const kw_throws = pack8("throws");
    const kw_insert = pack8("insert");
    const kw_import = pack8("import");
    const kw_export = pack8("export");
    const kw_upper_output = pack8("Output");
    const kw_declare = pack8("declare");
    const kw_ensures = pack8("ensures");
    const kw_process = pack8("process");
    const kw_default = pack8("default");
    const kw_query_one = pack8("queryOne");
    const kw_function = pack8("function");
    const kw_requires = pack8("requires");
    const query_many_lo = pack8("queryMany"[0..8]);
    const query_many_tail = packTail("queryMany");
    const allocator_lo = pack8("allocator"[0..8]);
    const allocator_tail = packTail("allocator");
    const concurrent_lo = pack8("concurrent"[0..8]);
    const concurrent_tail = packTail("concurrent");
    const transaction_lo = pack8("transaction"[0..8]);
    const transaction_tail = packTail("transaction");
};

/// Exact SWAR `u64` match against all 54 ZX `Keyword`s (lengths 1..11).
pub fn matchZxKeyword(source: []const u8, start: usize, end: usize) Keyword {
    if (end <= start) return .Dead;

    const len = end - start;

    if (len > 11) return .Dead;

    if (len <= 8) {
        const word: u64 = if (start + 8 <= source.len) blk: {
            const raw = std.mem.readInt(u64, source[start..][0..8], .little);
            const shift: u6 = @intCast((8 - len) << 3);

            break :blk raw & (@as(u64, std.math.maxInt(u64)) >> shift);
        } else blk: {
            var buf: [8]u8 = @splat(0);

            @memcpy(buf[0..len], source[start..end]);

            break :blk std.mem.readInt(u64, &buf, .little);
        };

        return switch (word) {
            PackedZxKw.underscore => if (len == 1) .Underscore else .Dead,
            PackedZxKw.kw_if => if (len == 2) .If else .Dead,
            PackedZxKw.kw_in => if (len == 2) .In else .Dead,
            PackedZxKw.kw_do => if (len == 2) .Do else .Dead,
            PackedZxKw.kw_io => if (len == 2) .Io else .Dead,
            PackedZxKw.kw_as => if (len == 2) .As else .Dead,
            PackedZxKw.kw_var => if (len == 3) .Var else .Dead,
            PackedZxKw.kw_for => if (len == 3) .For else .Dead,
            PackedZxKw.kw_let => if (len == 3) .Let else .Dead,
            PackedZxKw.kw_new => if (len == 3) .New else .Dead,
            PackedZxKw.kw_try => if (len == 3) .Try else .Dead,
            PackedZxKw.kw_type => if (len == 4) .Type else .Dead,
            PackedZxKw.kw_case => if (len == 4) .Case else .Dead,
            PackedZxKw.kw_else => if (len == 4) .Else else .Dead,
            PackedZxKw.kw_true => if (len == 4) .True else .Dead,
            PackedZxKw.kw_null => if (len == 4) .Null else .Dead,
            PackedZxKw.kw_from => if (len == 4) .From else .Dead,
            PackedZxKw.kw_enum => if (len == 4) .Enum else .Dead,
            PackedZxKw.kw_loop => if (len == 4) .Loop else .Dead,
            PackedZxKw.kw_next => if (len == 4) .Next else .Dead,
            PackedZxKw.kw_async => if (len == 5) .Async else .Dead,
            PackedZxKw.kw_yield => if (len == 5) .Yield else .Dead,
            PackedZxKw.kw_while => if (len == 5) .While else .Dead,
            PackedZxKw.kw_store => if (len == 5) .Store else .Dead,
            PackedZxKw.kw_false => if (len == 5) .False else .Dead,
            PackedZxKw.kw_match => if (len == 5) .Match else .Dead,
            PackedZxKw.kw_break => if (len == 5) .Break else .Dead,
            PackedZxKw.kw_await => if (len == 5) .Await else .Dead,
            PackedZxKw.kw_const => if (len == 5) .Const else .Dead,
            PackedZxKw.kw_upper_input => if (len == 5) .UpperInput else .Dead,
            PackedZxKw.kw_throw => if (len == 5) .Throw else .Dead,
            PackedZxKw.kw_update => if (len == 6) .Update else .Dead,
            PackedZxKw.kw_delete => if (len == 6) .Delete else .Dead,
            PackedZxKw.kw_switch => if (len == 6) .Switch else .Dead,
            PackedZxKw.kw_cancel => if (len == 6) .Cancel else .Dead,
            PackedZxKw.kw_return => if (len == 6) .Return else .Dead,
            PackedZxKw.kw_throws => if (len == 6) .Throws else .Dead,
            PackedZxKw.kw_insert => if (len == 6) .Insert else .Dead,
            PackedZxKw.kw_import => if (len == 6) .Import else .Dead,
            PackedZxKw.kw_export => if (len == 6) .Export else .Dead,
            PackedZxKw.kw_upper_output => if (len == 6) .UpperOutput else .Dead,
            PackedZxKw.kw_declare => if (len == 7) .Declare else .Dead,
            PackedZxKw.kw_ensures => if (len == 7) .Ensures else .Dead,
            PackedZxKw.kw_process => if (len == 7) .Process else .Dead,
            PackedZxKw.kw_default => if (len == 7) .Default else .Dead,
            PackedZxKw.kw_query_one => if (len == 8) .QueryOne else .Dead,
            PackedZxKw.kw_function => if (len == 8) .Function else .Dead,
            PackedZxKw.kw_requires => if (len == 8) .Requires else .Dead,
            else => .Dead,
        };
    }

    const lo = std.mem.readInt(u64, source[start..][0..8], .little);
    const b8: u32 = source[start + 8];
    const b9: u32 = if (len >= 10) source[start + 9] else 0;
    const b10: u32 = if (len == 11) source[start + 10] else 0;
    const tail: u32 = b8 | (b9 << 8) | (b10 << 16);

    if (len == 9) {
        if (lo == PackedZxKw.query_many_lo and tail == PackedZxKw.query_many_tail) return .QueryMany;
        if (lo == PackedZxKw.allocator_lo and tail == PackedZxKw.allocator_tail) return .Allocator;

        return .Dead;
    }

    if (len == 10) {
        if (lo == PackedZxKw.concurrent_lo and tail == PackedZxKw.concurrent_tail) return .Concurrent;

        return .Dead;
    }

    if (lo == PackedZxKw.transaction_lo and tail == PackedZxKw.transaction_tail) return .Transaction;

    return .Dead;
}

/// Returns `true` for reserved keywords (`Kind.Keyword`); contextual words remain `Kind.Identifier`.
pub fn isReservedKeyword(word: Keyword) bool {
    return switch (word) {
        .Export,
        .Type,
        .Default,
        .Function,
        .Const,
        .If,
        .Else,
        .Return,
        .True,
        .False,
        .Import,
        .Enum,
        .Switch,
        .Null,
        .Let,
        .Var,
        .For,
        .While,
        .New,
        .Throw,
        .Async,
        .Await,
        .Case,
        .Break,
        .Match,
        .Try,
        .Cancel,
        .Yield,
        => true,
        else => false,
    };
}

inline fn isLetter(b: u8) bool {
    return (b >= 'A' and b <= 'Z') or (b >= 'a' and b <= 'z');
}

inline fn isDigit(b: u8) bool {
    return b >= '0' and b <= '9';
}

inline fn isHexDigit(b: u8) bool {
    return isDigit(b) or (b >= 'A' and b <= 'F') or (b >= 'a' and b <= 'f');
}

inline fn isBinDigit(b: u8) bool {
    return b == '0' or b == '1';
}

inline fn isOctDigit(b: u8) bool {
    return b >= '0' and b <= '7';
}

inline fn isIdentStart(b: u8) bool {
    return isLetter(b) or b == '_' or b == '$';
}

inline fn isIdentContinue(b: u8) bool {
    return isLetter(b) or isDigit(b) or b == '_';
}

inline fn isWhitespace(b: u8) bool {
    return b == ' ' or (b >= 0x09 and b <= 0x0D);
}

inline fn isNewline(b: u8) bool {
    return b == '\n' or b == '\r';
}

inline fn isPunctuation(b: u8) bool {
    return switch (b) {
        '{',
        '}',
        '(',
        ')',
        ':',
        ';',
        ',',
        '.',
        '?',
        '[',
        ']',
        '+',
        '-',
        '*',
        '/',
        '%',
        '<',
        '>',
        '=',
        '!',
        '&',
        '|',
        '^',
        '~',
        '#',
        => true,
        else => false,
    };
}

inline fn operatorLength(byte: u8, next: u8, after: u8, has_next: bool, has_after: bool) usize {
    if (byte == '.' and has_after and next == '.' and after == '.') return 3;

    if (has_next) {
        const arrow = (byte == '=' or byte == '-') and next == '>';
        const comparison = next == '=' and (byte == '=' or byte == '!' or byte == '<' or byte == '>');
        const repeated = byte == next and (byte == '<' or byte == '>' or byte == '?' or byte == '&' or byte == '|' or byte == '.');
        const wrapping = next == '%' and (byte == '+' or byte == '-' or byte == '*');
        const saturating = byte == '-' and next == '|';

        if (arrow or comparison or repeated or wrapping or saturating) return 2;
    }

    return 1;
}

inline fn punctuationSymbol(byte: u8, next: u8, length: usize) Symbol {
    if (length == 3) return .Spread;

    if (length == 2) {
        return switch (byte) {
            '=' => if (next == '>') .Arrow else .Equal,
            '-' => switch (next) {
                '>' => .Pipeline,
                '%' => .WrapSub,
                else => .SatSub,
            },
            '+' => .WrapAdd,
            '*' => .WrapMul,
            '!' => .NotEqual,
            '<' => if (next == '<') .ShiftLeft else .LessEqual,
            '>' => if (next == '>') .ShiftRight else .GreaterEqual,
            '?' => .Coalesce,
            '&' => .And,
            '.' => .Range,
            else => .Or,
        };
    }

    return switch (byte) {
        '{' => .OpenBrace,
        '}' => .CloseBrace,
        '(' => .OpenParen,
        ')' => .CloseParen,
        '[' => .OpenBracket,
        ']' => .CloseBracket,
        ':' => .Colon,
        ';' => .Semicolon,
        ',' => .Comma,
        '.' => .Dot,
        '?' => .Question,
        '+' => .Plus,
        '-' => .Minus,
        '*' => .Star,
        '/' => .Slash,
        '%' => .Percent,
        '<' => .Less,
        '>' => .Greater,
        '=' => .Assign,
        '!' => .Not,
        '&' => .Ampersand,
        '^' => .Caret,
        '~' => .Tilde,
        '#' => .Hash,
        else => .Pipe,
    };
}

const NumberPhase = enum {
    Integer,
    HexPrefix,
    HexDigits,
    BinPrefix,
    BinDigits,
    OctPrefix,
    OctDigits,
    FractionStart,
    Fraction,
    ExponentStart,
    ExponentDigits,
    Done,
};

const NumberState = struct {
    end: usize,
    phase: NumberPhase,
    last_byte: u8,
    separators_valid: bool,
};

fn stepNumber(state: NumberState, byte: u8) NumberState {
    if (state.phase == .Done) return state;

    if (state.phase == .HexPrefix) {
        if (isHexDigit(byte)) {
            return .{
                .end = state.end + 1,
                .phase = .HexDigits,
                .last_byte = byte,
                .separators_valid = state.separators_valid,
            };
        }

        if (byte == '_') {
            return .{
                .end = state.end + 1,
                .phase = .HexDigits,
                .last_byte = byte,
                .separators_valid = false,
            };
        }

        return .{
            .end = state.end,
            .phase = .Done,
            .last_byte = state.last_byte,
            .separators_valid = state.separators_valid,
        };
    }

    if (state.phase == .HexDigits) {
        if (isHexDigit(byte)) {
            return .{
                .end = state.end + 1,
                .phase = .HexDigits,
                .last_byte = byte,
                .separators_valid = state.separators_valid,
            };
        }

        if (byte == '_') {
            return .{
                .end = state.end + 1,
                .phase = .HexDigits,
                .last_byte = byte,
                .separators_valid = state.separators_valid and state.last_byte != '_',
            };
        }

        return .{
            .end = state.end,
            .phase = .Done,
            .last_byte = state.last_byte,
            .separators_valid = state.separators_valid,
        };
    }

    if (state.phase == .BinPrefix) {
        if (isBinDigit(byte)) {
            return .{
                .end = state.end + 1,
                .phase = .BinDigits,
                .last_byte = byte,
                .separators_valid = state.separators_valid,
            };
        }

        if (byte == '_') {
            return .{
                .end = state.end + 1,
                .phase = .BinDigits,
                .last_byte = byte,
                .separators_valid = false,
            };
        }

        return .{
            .end = state.end,
            .phase = .Done,
            .last_byte = state.last_byte,
            .separators_valid = state.separators_valid,
        };
    }

    if (state.phase == .BinDigits) {
        if (isBinDigit(byte)) {
            return .{
                .end = state.end + 1,
                .phase = .BinDigits,
                .last_byte = byte,
                .separators_valid = state.separators_valid,
            };
        }

        if (byte == '_') {
            return .{
                .end = state.end + 1,
                .phase = .BinDigits,
                .last_byte = byte,
                .separators_valid = state.separators_valid and state.last_byte != '_',
            };
        }

        return .{
            .end = state.end,
            .phase = .Done,
            .last_byte = state.last_byte,
            .separators_valid = state.separators_valid,
        };
    }

    if (state.phase == .OctPrefix) {
        if (isOctDigit(byte)) {
            return .{
                .end = state.end + 1,
                .phase = .OctDigits,
                .last_byte = byte,
                .separators_valid = state.separators_valid,
            };
        }

        if (byte == '_') {
            return .{
                .end = state.end + 1,
                .phase = .OctDigits,
                .last_byte = byte,
                .separators_valid = false,
            };
        }

        return .{
            .end = state.end,
            .phase = .Done,
            .last_byte = state.last_byte,
            .separators_valid = state.separators_valid,
        };
    }

    if (state.phase == .OctDigits) {
        if (isOctDigit(byte)) {
            return .{
                .end = state.end + 1,
                .phase = .OctDigits,
                .last_byte = byte,
                .separators_valid = state.separators_valid,
            };
        }

        if (byte == '_') {
            return .{
                .end = state.end + 1,
                .phase = .OctDigits,
                .last_byte = byte,
                .separators_valid = state.separators_valid and state.last_byte != '_',
            };
        }

        return .{
            .end = state.end,
            .phase = .Done,
            .last_byte = state.last_byte,
            .separators_valid = state.separators_valid,
        };
    }

    if (state.phase == .FractionStart) {
        if (isDigit(byte)) {
            return .{
                .end = state.end + 2,
                .phase = .Fraction,
                .last_byte = byte,
                .separators_valid = state.separators_valid and state.last_byte != '_',
            };
        }

        return .{
            .end = state.end,
            .phase = .Done,
            .last_byte = state.last_byte,
            .separators_valid = state.separators_valid,
        };
    }

    if (state.phase == .Integer and state.end == 1 and state.last_byte == '0') {
        const marker = byte | 32;

        if (marker == 'x') {
            return .{
                .end = state.end + 1,
                .phase = .HexPrefix,
                .last_byte = byte,
                .separators_valid = state.separators_valid,
            };
        }

        if (marker == 'b') {
            return .{
                .end = state.end + 1,
                .phase = .BinPrefix,
                .last_byte = byte,
                .separators_valid = state.separators_valid,
            };
        }

        if (marker == 'o') {
            return .{
                .end = state.end + 1,
                .phase = .OctPrefix,
                .last_byte = byte,
                .separators_valid = state.separators_valid,
            };
        }
    }

    if (isDigit(byte)) {
        return .{
            .end = state.end + 1,
            .phase = if (state.phase == .ExponentStart) .ExponentDigits else state.phase,
            .last_byte = byte,
            .separators_valid = state.separators_valid,
        };
    }

    if (byte == '_') {
        return .{
            .end = state.end + 1,
            .phase = if (state.phase == .ExponentStart) .ExponentDigits else state.phase,
            .last_byte = byte,
            .separators_valid = state.separators_valid and isDigit(state.last_byte),
        };
    }

    if (state.phase == .Integer and byte == '.') {
        return .{
            .end = state.end,
            .phase = .FractionStart,
            .last_byte = state.last_byte,
            .separators_valid = state.separators_valid,
        };
    }

    if ((state.phase == .Integer or state.phase == .Fraction) and (byte == 'e' or byte == 'E')) {
        return .{
            .end = state.end + 1,
            .phase = .ExponentStart,
            .last_byte = byte,
            .separators_valid = state.separators_valid and state.last_byte != '_',
        };
    }

    if (state.phase == .ExponentStart and (byte == '+' or byte == '-')) {
        return .{
            .end = state.end + 1,
            .phase = .ExponentDigits,
            .last_byte = byte,
            .separators_valid = state.separators_valid,
        };
    }

    return .{
        .end = state.end,
        .phase = .Done,
        .last_byte = state.last_byte,
        .separators_valid = state.separators_valid,
    };
}

fn finishNumber(start: usize, state: NumberState) ?Diagnostic {
    if (state.phase == .HexPrefix) {
        return .{
            .kind = .invalid_hex_literal,
            .start = start,
            .end = start + state.end,
        };
    }

    if (state.phase == .BinPrefix) {
        return .{
            .kind = .invalid_binary_literal,
            .start = start,
            .end = start + state.end,
        };
    }

    if (state.phase == .OctPrefix) {
        return .{
            .kind = .invalid_octal_literal,
            .start = start,
            .end = start + state.end,
        };
    }

    if (!state.separators_valid or state.last_byte == '_') {
        return .{
            .kind = .invalid_number_separators,
            .start = start,
            .end = start + state.end,
        };
    }

    if (state.phase == .HexDigits or state.phase == .BinDigits or state.phase == .OctDigits) return null;

    if (!isDigit(state.last_byte)) {
        return .{
            .kind = .invalid_number_separators,
            .start = start,
            .end = start + state.end,
        };
    }

    return null;
}

const max_template_depth: usize = 256;

const TemplateMode = enum {
    Template,
    TemplateEscape,
    Interpolation,
    InterpolationString,
    InterpolationStringEscape,
    InterpolationChar,
    InterpolationCharEscape,
    InterpolationLineComment,
    InterpolationBlockComment,
};

const TemplateFrame = struct {
    mode: TemplateMode,
    start: usize,
    braces: usize,
    depth: usize,
};

const ScanError = union(enum) {
    ok: usize,
    diag: Diagnostic,
};

fn failInto(
    tokens: *std.ArrayList(Token),
    comments: *std.ArrayList(Span),
    diag: Diagnostic,
) Diagnostic {
    tokens.clearRetainingCapacity();
    comments.clearRetainingCapacity();

    return diag;
}

fn failWithUtf8Check(
    source: []const u8,
    tokens: *std.ArrayList(Token),
    comments: *std.ArrayList(Span),
    diag: Diagnostic,
) Diagnostic {
    @branchHint(.cold);

    if (!UtfSimd.validateUtf8(source)) {
        return failInto(tokens, comments, .{
            .kind = .invalid_utf8,
            .start = 0,
            .end = source.len,
        });
    }

    return failInto(tokens, comments, diag);
}

fn lexWith(
    allocator: std.mem.Allocator,
    source: []const u8,
    comptime lexFn: fn (
        std.mem.Allocator,
        []const u8,
        *std.ArrayList(Token),
        *std.ArrayList(Span),
    ) anyerror!Diagnostic,
) !Result {
    var tokens: std.ArrayList(Token) = .empty;

    errdefer tokens.deinit(allocator);

    var comments: std.ArrayList(Span) = .empty;

    errdefer comments.deinit(allocator);

    const diag = try lexFn(allocator, source, &tokens, &comments);

    if (diag.kind != .none) {
        tokens.deinit(allocator);
        comments.deinit(allocator);

        return .{
            .tokens = &.{},
            .comments = &.{},
            .diagnostic = diag,
        };
    }

    const owned_tokens = try tokens.toOwnedSlice(allocator);

    errdefer allocator.free(owned_tokens);

    const owned_comments = try comments.toOwnedSlice(allocator);

    return .{
        .tokens = owned_tokens,
        .comments = owned_comments,
        .diagnostic = diag,
    };
}

fn scanNumber(source: []const u8, start: usize) ScanError {
    var num = NumberState{
        .end = 1,
        .phase = .Integer,
        .last_byte = source[start],
        .separators_valid = true,
    };

    var p = start + 1;

    while (p < source.len) : (p += 1) {
        const b = source[p];
        const has_next = p + 1 < source.len;
        const next_b: u8 = if (has_next) source[p + 1] else 0;

        if (num.phase == .Integer and b == '.' and (!has_next or !isDigit(next_b))) {
            break;
        }

        const stepped = stepNumber(num, b);

        if (stepped.phase == .Done) break;

        num = stepped;
    }

    if (finishNumber(start, num)) |diag| {
        return .{ .diag = diag };
    }

    return .{ .ok = start + num.end };
}

fn scanChar(source: []const u8, start: usize, saw_non_ascii: ?*bool) ScanError {
    var p = start + 1;

    while (p < source.len) {
        const b = source[p];

        if (b == '\'') {
            return .{ .ok = p + 1 };
        }

        if (b < ' ') {
            return .{
                .diag = .{
                    .kind = .unescaped_control,
                    .start = start,
                    .end = p + 1,
                },
            };
        }

        if (b == '\\') {
            p += 1;

            if (p >= source.len) break;

            const esc = source[p];

            if (esc == 'x') {
                p += 1;

                if (p >= source.len) break;

                if (!isHexDigit(source[p])) {
                    return .{
                        .diag = .{
                            .kind = .unsupported_string_escape,
                            .start = start,
                            .end = p + 1,
                        },
                    };
                }

                p += 1;

                if (p >= source.len) break;

                if (!isHexDigit(source[p])) {
                    return .{
                        .diag = .{
                            .kind = .unsupported_string_escape,
                            .start = start,
                            .end = p + 1,
                        },
                    };
                }

                p += 1;
            } else if (esc == '\'' or esc == '"' or esc == '\\' or esc == 'n' or esc == 'r' or esc == 't' or esc == '0') {
                p += 1;
            } else {
                return .{
                    .diag = .{
                        .kind = .unsupported_string_escape,
                        .start = p - 1,
                        .end = p + 1,
                    },
                };
            }
        } else {
            if (saw_non_ascii) |flag| {
                if ((b & 0x80) != 0) flag.* = true;
            }

            p += 1;
        }
    }

    return .{
        .diag = .{
            .kind = .unterminated_char,
            .start = start,
            .end = source.len,
        },
    };
}

fn scanStringScalar(source: []const u8, start: usize) ScanError {
    var p = start + 1;

    while (p < source.len) {
        const b = source[p];

        if (b == '"') {
            return .{ .ok = p + 1 };
        }

        if (b < ' ') {
            return .{
                .diag = .{
                    .kind = .unescaped_control,
                    .start = start,
                    .end = p + 1,
                },
            };
        }

        if (b == '\\') {
            const bs = p;
            p += 1;

            if (p >= source.len) break;

            const esc = source[p];

            if (esc == 'x') {
                p += 1;

                if (p >= source.len) break;

                if (!isHexDigit(source[p])) {
                    return .{
                        .diag = .{
                            .kind = .unsupported_string_escape,
                            .start = bs,
                            .end = p + 1,
                        },
                    };
                }

                p += 1;

                if (p >= source.len) break;

                if (!isHexDigit(source[p])) {
                    return .{
                        .diag = .{
                            .kind = .unsupported_string_escape,
                            .start = bs,
                            .end = p + 1,
                        },
                    };
                }

                p += 1;
            } else if (esc == '0') {
                if (p + 1 < source.len and isDigit(source[p + 1])) {
                    return .{
                        .diag = .{
                            .kind = .unsupported_string_escape,
                            .start = bs,
                            .end = p + 1,
                        },
                    };
                }

                p += 1;
            } else if (esc == '"' or esc == '\\' or esc == 'n' or esc == 'r' or esc == 't') {
                p += 1;
            } else {
                return .{
                    .diag = .{
                        .kind = .unsupported_string_escape,
                        .start = bs,
                        .end = p + 1,
                    },
                };
            }
        } else {
            p += 1;
        }
    }

    return .{
        .diag = .{
            .kind = .unterminated_string,
            .start = start,
            .end = source.len,
        },
    };
}

fn scanTemplate(source: []const u8, start: usize, comptime use_simd: bool, saw_non_ascii: ?*bool) ScanError {
    var frames: [max_template_depth + 2]TemplateFrame = undefined;
    var frame_len: usize = 0;
    var mode: TemplateMode = .Template;
    var cur_start: usize = start;
    var braces: usize = 0;
    var depth: usize = 0;
    var p: usize = start + 1;

    while (p < source.len) {
        switch (mode) {
            .TemplateEscape => {
                const b = source[p];

                if (b != '"' and b != '\\' and b != 'n' and b != 'r' and b != 't' and b != '`' and b != '$') {
                    return .{
                        .diag = .{
                            .kind = .unsupported_string_escape,
                            .start = p - 1,
                            .end = p + 1,
                        },
                    };
                }

                mode = .Template;
                p += 1;
            },
            .Template => {
                if (comptime use_simd) {
                    const tick_v: Vec16 = @splat('`');
                    const slash_v: Vec16 = @splat('\\');
                    const dollar_v: Vec16 = @splat('$');

                    find_tbreak: {
                        while (p + 64 <= source.len) {
                            const blk = Block64.load(source.ptr + p);

                            if (saw_non_ascii) |flag| {
                                if (!blk.isAscii()) flag.* = true;
                            }

                            const mask = packMasks64(
                                (blk.c0 == tick_v) | (blk.c0 == slash_v) | (blk.c0 == dollar_v),
                                (blk.c1 == tick_v) | (blk.c1 == slash_v) | (blk.c1 == dollar_v),
                                (blk.c2 == tick_v) | (blk.c2 == slash_v) | (blk.c2 == dollar_v),
                                (blk.c3 == tick_v) | (blk.c3 == slash_v) | (blk.c3 == dollar_v),
                            );

                            if (mask != 0) {
                                p += @ctz(mask);

                                break :find_tbreak;
                            }

                            p += 64;
                        }

                        while (p + 16 <= source.len) {
                            const v: Vec16 = source[p..][0..16].*;

                            if (saw_non_ascii) |flag| {
                                if (@reduce(.Max, v) >= 0x80) flag.* = true;
                            }

                            const hits = (v == tick_v) | (v == slash_v) | (v == dollar_v);

                            if (@reduce(.Or, hits)) {
                                p += @ctz(simd.boolMask16(hits));

                                break :find_tbreak;
                            }

                            p += 16;
                        }
                    }

                    if (p >= source.len) break;
                }

                const b = source[p];

                if (b == '`') {
                    if (frame_len == 0) {
                        return .{ .ok = p + 1 };
                    }

                    frame_len -= 1;
                    const frame = frames[frame_len];

                    mode = frame.mode;
                    cur_start = frame.start;
                    braces = frame.braces;
                    depth = frame.depth;
                    p += 1;
                } else if (b == '\\') {
                    mode = .TemplateEscape;
                    p += 1;
                } else if (b == '$' and p + 1 < source.len and source[p + 1] == '{') {
                    frames[frame_len] = .{
                        .mode = .Template,
                        .start = cur_start,
                        .braces = braces,
                        .depth = depth,
                    };

                    frame_len += 1;
                    mode = .Interpolation;
                    cur_start = p + 2;
                    braces = 0;
                    depth += 1;
                    p += 2;
                } else {
                    if (saw_non_ascii) |flag| {
                        if ((b & 0x80) != 0) flag.* = true;
                    }

                    p += 1;
                }
            },
            .InterpolationStringEscape => {
                if (saw_non_ascii) |flag| {
                    if ((source[p] & 0x80) != 0) flag.* = true;
                }

                mode = .InterpolationString;
                p += 1;
            },
            .InterpolationString => {
                const b = source[p];

                if (b == '"') {
                    mode = .Interpolation;
                } else if (b == '\\') {
                    mode = .InterpolationStringEscape;
                } else if (saw_non_ascii) |flag| {
                    if ((b & 0x80) != 0) flag.* = true;
                }

                p += 1;
            },
            .InterpolationCharEscape => {
                if (saw_non_ascii) |flag| {
                    if ((source[p] & 0x80) != 0) flag.* = true;
                }

                mode = .InterpolationChar;
                p += 1;
            },
            .InterpolationChar => {
                const b = source[p];

                if (b == '\'') {
                    mode = .Interpolation;
                } else if (b == '\\') {
                    mode = .InterpolationCharEscape;
                } else if (saw_non_ascii) |flag| {
                    if ((b & 0x80) != 0) flag.* = true;
                }

                p += 1;
            },
            .InterpolationLineComment => {
                if (comptime use_simd) {
                    const lf_v: Vec16 = @splat('\n');
                    const cr_v: Vec16 = @splat('\r');

                    while (p + 16 <= source.len) {
                        const v: Vec16 = source[p..][0..16].*;

                        if (saw_non_ascii) |flag| {
                            if (@reduce(.Max, v) >= 0x80) flag.* = true;
                        }

                        const hits = (v == lf_v) | (v == cr_v);

                        if (@reduce(.Or, hits)) {
                            p += @ctz(simd.boolMask16(hits));

                            break;
                        }

                        p += 16;
                    }

                    if (p >= source.len) break;
                }

                const b = source[p];

                if (isNewline(b)) {
                    mode = .Interpolation;
                } else if (saw_non_ascii) |flag| {
                    if ((b & 0x80) != 0) flag.* = true;
                }

                p += 1;
            },
            .InterpolationBlockComment => {
                if (comptime use_simd) {
                    const star_v: Vec16 = @splat('*');

                    while (p + 16 <= source.len) {
                        const v: Vec16 = source[p..][0..16].*;

                        if (saw_non_ascii) |flag| {
                            if (@reduce(.Max, v) >= 0x80) flag.* = true;
                        }

                        const hits = v == star_v;

                        if (@reduce(.Or, hits)) {
                            p += @ctz(simd.boolMask16(hits));

                            break;
                        }

                        p += 16;
                    }

                    if (p >= source.len) break;
                }

                const b = source[p];

                if (b == '*' and p + 1 < source.len and source[p + 1] == '/') {
                    mode = .Interpolation;
                    p += 2;
                } else {
                    if (saw_non_ascii) |flag| {
                        if ((b & 0x80) != 0) flag.* = true;
                    }

                    p += 1;
                }
            },
            .Interpolation => {
                const b = source[p];

                if (b == '}' and braces == 0) {
                    if (frame_len == 0) {
                        return .{ .ok = p + 1 };
                    }

                    frame_len -= 1;
                    const frame = frames[frame_len];

                    mode = frame.mode;
                    cur_start = frame.start;
                    braces = frame.braces;
                    depth = frame.depth;
                    p += 1;
                } else if (b == '{') {
                    braces += 1;
                    p += 1;
                } else if (b == '}') {
                    braces -= 1;
                    p += 1;
                } else if (b == '`') {
                    if (depth + 1 > max_template_depth) {
                        return .{
                            .diag = .{
                                .kind = .template_nesting_limit,
                                .start = p,
                                .end = p + 1,
                            },
                        };
                    }

                    frames[frame_len] = .{
                        .mode = .Interpolation,
                        .start = cur_start,
                        .braces = braces,
                        .depth = depth,
                    };

                    frame_len += 1;
                    mode = .Template;
                    cur_start = p;
                    braces = 0;
                    depth += 1;
                    p += 1;
                } else if (b == '"') {
                    mode = .InterpolationString;
                    p += 1;
                } else if (b == '\'') {
                    mode = .InterpolationChar;
                    p += 1;
                } else if (b == '/' and p + 1 < source.len and (source[p + 1] == '/' or source[p + 1] == '*')) {
                    mode = if (source[p + 1] == '/') .InterpolationLineComment else .InterpolationBlockComment;
                    p += 2;
                } else {
                    if (saw_non_ascii) |flag| {
                        if ((b & 0x80) != 0) flag.* = true;
                    }

                    p += 1;
                }
            },
        }
    }

    const diag_kind: DiagnosticKind = switch (mode) {
        .Template, .TemplateEscape => .unterminated_template,
        .InterpolationBlockComment => .unterminated_block_comment,
        else => .unterminated_interpolation,
    };

    return .{
        .diag = .{
            .kind = diag_kind,
            .start = cur_start,
            .end = source.len,
        },
    };
}

/// Scalar ZX lexer reusing caller-owned `tokens` and `comments` buffers.
pub fn lexScalarInto(
    allocator: std.mem.Allocator,
    source: []const u8,
    tokens: *std.ArrayList(Token),
    comments: *std.ArrayList(Span),
) !Diagnostic {
    tokens.clearRetainingCapacity();
    comments.clearRetainingCapacity();

    if (!UtfScalar.validateUtf8(source)) {
        return failInto(tokens, comments, .{
            .kind = .invalid_utf8,
            .start = 0,
            .end = source.len,
        });
    }

    const min_cap = source.len / 4 + 16;

    if (tokens.capacity < min_cap) try tokens.ensureTotalCapacity(allocator, min_cap);
    if (comments.capacity < 16) try comments.ensureTotalCapacity(allocator, 16);

    var pos: usize = 0;
    var line_break = false;

    while (pos < source.len) {
        const b = source[pos];

        if (isWhitespace(b)) {
            if (isNewline(b)) line_break = true;

            pos += 1;

            continue;
        }

        if (b == '/' and pos + 1 < source.len) {
            const next = source[pos + 1];

            if (next == '/') {
                const start = pos;
                pos += 2;

                while (pos < source.len and !isNewline(source[pos])) : (pos += 1) {}
                try comments.append(allocator, .{ .start = start, .end = pos });

                if (pos < source.len) {
                    line_break = true;
                    pos += 1;
                }

                continue;
            }

            if (next == '*') {
                const start = pos;
                pos += 2;

                var closed = false;

                while (pos < source.len) {
                    const cb = source[pos];

                    if (cb == '*' and pos + 1 < source.len and source[pos + 1] == '/') {
                        try comments.append(allocator, .{ .start = start, .end = pos + 2 });

                        pos += 2;
                        closed = true;

                        break;
                    }

                    if (isNewline(cb)) line_break = true;

                    pos += 1;
                }

                if (!closed) {
                    return failInto(tokens, comments, .{
                        .kind = .unterminated_block_comment,
                        .start = start,
                        .end = source.len,
                    });
                }

                continue;
            }
        }

        if (isIdentStart(b)) {
            const start = pos;
            pos += 1;

            while (pos < source.len and isIdentContinue(source[pos])) : (pos += 1) {}

            const word = matchZxKeyword(source, start, pos);
            const kind: Kind = if (isReservedKeyword(word)) .Keyword else .Identifier;

            try tokens.append(allocator, .{
                .kind = kind,
                .word = word,
                .symbol = .None,
                .span = .{ .start = start, .end = pos },
                .line_break = tokens.items.len > 0 and line_break,
                .dollar = b == '$',
            });

            line_break = false;

            continue;
        }

        if (isDigit(b)) {
            switch (scanNumber(source, pos)) {
                .ok => |end_pos| {
                    try tokens.append(allocator, .{
                        .kind = .Number,
                        .word = .Root,
                        .symbol = .None,
                        .span = .{ .start = pos, .end = end_pos },
                        .line_break = tokens.items.len > 0 and line_break,
                        .dollar = false,
                    });

                    line_break = false;
                    pos = end_pos;

                    continue;
                },
                .diag => |d| return failInto(tokens, comments, d),
            }
        }

        if (b == '"') {
            switch (scanStringScalar(source, pos)) {
                .ok => |end_pos| {
                    try tokens.append(allocator, .{
                        .kind = .String,
                        .word = .Root,
                        .symbol = .None,
                        .span = .{ .start = pos, .end = end_pos },
                        .line_break = tokens.items.len > 0 and line_break,
                        .dollar = false,
                    });

                    line_break = false;
                    pos = end_pos;

                    continue;
                },
                .diag => |d| return failInto(tokens, comments, d),
            }
        }

        if (b == '\'') {
            switch (scanChar(source, pos, null)) {
                .ok => |end_pos| {
                    try tokens.append(allocator, .{
                        .kind = .Char,
                        .word = .Root,
                        .symbol = .None,
                        .span = .{ .start = pos, .end = end_pos },
                        .line_break = tokens.items.len > 0 and line_break,
                        .dollar = false,
                    });

                    line_break = false;
                    pos = end_pos;

                    continue;
                },
                .diag => |d| return failInto(tokens, comments, d),
            }
        }

        if (b == '`') {
            switch (scanTemplate(source, pos, false, null)) {
                .ok => |end_pos| {
                    try tokens.append(allocator, .{
                        .kind = .Template,
                        .word = .Root,
                        .symbol = .None,
                        .span = .{ .start = pos, .end = end_pos },
                        .line_break = tokens.items.len > 0 and line_break,
                        .dollar = false,
                    });

                    line_break = false;
                    pos = end_pos;

                    continue;
                },
                .diag => |d| return failInto(tokens, comments, d),
            }
        }

        if (!isPunctuation(b)) {
            return failInto(tokens, comments, .{
                .kind = .unexpected_character,
                .start = pos,
                .end = pos + 1,
            });
        }

        const has_next = pos + 1 < source.len;
        const has_after = pos + 2 < source.len;
        const next: u8 = if (has_next) source[pos + 1] else 0;
        const after: u8 = if (has_after) source[pos + 2] else 0;
        const len = operatorLength(b, next, after, has_next, has_after);
        const sym = punctuationSymbol(b, next, len);

        try tokens.append(allocator, .{
            .kind = .Punctuation,
            .word = .Root,
            .symbol = sym,
            .span = .{ .start = pos, .end = pos + len },
            .line_break = tokens.items.len > 0 and line_break,
            .dollar = false,
        });

        line_break = false;
        pos += len;
    }

    try tokens.append(allocator, .{
        .kind = .Eof,
        .word = .Root,
        .symbol = .None,
        .span = .{ .start = source.len, .end = source.len },
        .line_break = tokens.items.len > 0 and line_break,
        .dollar = false,
    });

    return .{ .kind = .none, .start = 0, .end = 0 };
}

/// Scalar ZX lexer matching the ZX compiler frontend lexer bit-for-bit.
pub fn lexScalar(allocator: std.mem.Allocator, source: []const u8) !Result {
    return lexWith(allocator, source, lexScalarInto);
}

const BlockMasks = struct {
    ws_mask: u64,
    nl_mask: u64,
    ident_mask: u64,
};

inline fn packMasks64(
    c0: @Vector(16, bool),
    c1: @Vector(16, bool),
    c2: @Vector(16, bool),
    c3: @Vector(16, bool),
) u64 {
    if (comptime simd.llvmSimdEnabled(false) and builtin.cpu.arch == .aarch64) {
        const ff: Vec16 = @splat(0xff);
        const zz: Vec16 = @splat(0);

        return simd.movemaskBulk64(
            @select(u8, c0, ff, zz),
            @select(u8, c1, ff, zz),
            @select(u8, c2, ff, zz),
            @select(u8, c3, ff, zz),
            false,
        );
    } else {
        return @as(u64, simd.boolMask16(c0)) |
            (@as(u64, simd.boolMask16(c1)) << 16) |
            (@as(u64, simd.boolMask16(c2)) << 32) |
            (@as(u64, simd.boolMask16(c3)) << 48);
    }
}

inline fn classifyVec16(
    v: Vec16,
    ws_out: *@Vector(16, bool),
    nl_out: *@Vector(16, bool),
    ident_out: *@Vector(16, bool),
) void {
    const space_v: Vec16 = @splat(' ');
    const tab_v: Vec16 = @splat(0x09);
    const ws_range: Vec16 = @splat(4);
    const lf_v: Vec16 = @splat('\n');
    const cr_v: Vec16 = @splat('\r');
    const case_bit: Vec16 = @splat(0x20);
    const lower_a: Vec16 = @splat('a');
    const alpha_range: Vec16 = @splat(25);
    const zero_v: Vec16 = @splat('0');
    const digit_range: Vec16 = @splat(9);
    const under_v: Vec16 = @splat('_');
    ws_out.* = (v == space_v) | ((v -% tab_v) <= ws_range);
    nl_out.* = (v == lf_v) | (v == cr_v);

    ident_out.* = (((v | case_bit) -% lower_a) <= alpha_range) |
        ((v -% zero_v) <= digit_range) |
        (v == under_v);
}

const Action = enum(u8) {
    single_punct,
    ident_start,
    digit,
    compound_op,
    slash,
    quote,
    apostrophe,
    backtick,
    unexpected,
};

const byte_action: [256]Action = blk: {
    var table: [256]Action = @splat(.unexpected);

    for (0..256) |i| {
        const b: u8 = @intCast(i);

        table[i] = switch (b) {
            '{', '}', '(', ')', '[', ']', ':', ';', ',', '^', '~', '#', '%' => .single_punct,
            'A'...'Z', 'a'...'z', '_', '$' => .ident_start,
            '0'...'9' => .digit,
            '.', '=', '-', '+', '*', '!', '<', '>', '?', '&', '|' => .compound_op,
            '/' => .slash,
            '"' => .quote,
            '\'' => .apostrophe,
            '`' => .backtick,
            else => .unexpected,
        };
    }

    break :blk table;
};

const single_symbol: [256]Symbol = blk: {
    var table: [256]Symbol = @splat(.None);

    for (0..256) |i| {
        const b: u8 = @intCast(i);

        if (byte_action[i] == .single_punct) {
            table[i] = punctuationSymbol(b, 0, 1);
        }
    }

    break :blk table;
};

inline fn classifyLoadedBlock64(blk: Block64) BlockMasks {
    var ws0: @Vector(16, bool) = undefined;
    var ws1: @Vector(16, bool) = undefined;
    var ws2: @Vector(16, bool) = undefined;
    var ws3: @Vector(16, bool) = undefined;
    var nl0: @Vector(16, bool) = undefined;
    var nl1: @Vector(16, bool) = undefined;
    var nl2: @Vector(16, bool) = undefined;
    var nl3: @Vector(16, bool) = undefined;
    var id0: @Vector(16, bool) = undefined;
    var id1: @Vector(16, bool) = undefined;
    var id2: @Vector(16, bool) = undefined;
    var id3: @Vector(16, bool) = undefined;

    classifyVec16(blk.c0, &ws0, &nl0, &id0);
    classifyVec16(blk.c1, &ws1, &nl1, &id1);
    classifyVec16(blk.c2, &ws2, &nl2, &id2);
    classifyVec16(blk.c3, &ws3, &nl3, &id3);

    return .{
        .ws_mask = packMasks64(ws0, ws1, ws2, ws3),
        .nl_mask = packMasks64(nl0, nl1, nl2, nl3),
        .ident_mask = packMasks64(id0, id1, id2, id3),
    };
}

/// Computes 64-byte whitespace, newline, and identifier-continue bitmasks in parallel.
pub inline fn classifyBlock64(ptr: [*]const u8) BlockMasks {
    return classifyLoadedBlock64(Block64.load(ptr));
}

fn scanIdentTail(source: []const u8, start: usize) usize {
    var p = start;

    while (p + 64 <= source.len) {
        const masks = classifyBlock64(source.ptr + p);
        const non_ident = ~masks.ident_mask;

        if (non_ident != 0) {
            return p + @ctz(non_ident);
        }

        p += 64;
    }

    while (p < source.len and isIdentContinue(source[p])) : (p += 1) {}

    return p;
}

fn scanStringSimdTracked(source: []const u8, start: usize, saw_non_ascii: *bool) ScanError {
    var p = start + 1;
    const quote_v: Vec16 = @splat('"');
    const slash_v: Vec16 = @splat('\\');
    const space_v: Vec16 = @splat(' ');

    while (p < source.len) {
        find_special: {
            while (p + 64 <= source.len) {
                const blk = Block64.load(source.ptr + p);

                if (!blk.isAscii()) saw_non_ascii.* = true;

                const mask = packMasks64(
                    (blk.c0 == quote_v) | (blk.c0 == slash_v) | (blk.c0 < space_v),
                    (blk.c1 == quote_v) | (blk.c1 == slash_v) | (blk.c1 < space_v),
                    (blk.c2 == quote_v) | (blk.c2 == slash_v) | (blk.c2 < space_v),
                    (blk.c3 == quote_v) | (blk.c3 == slash_v) | (blk.c3 < space_v),
                );

                if (mask != 0) {
                    p += @ctz(mask);

                    break :find_special;
                }

                p += 64;
            }

            while (p + 16 <= source.len) {
                const v: Vec16 = source[p..][0..16].*;

                if (@reduce(.Max, v) >= 0x80) saw_non_ascii.* = true;

                const hits = (v == quote_v) | (v == slash_v) | (v < space_v);

                if (@reduce(.Or, hits)) {
                    p += @ctz(simd.boolMask16(hits));

                    break :find_special;
                }

                p += 16;
            }
        }

        while (p < source.len) {
            const b = source[p];

            if (b == '"') {
                return .{ .ok = p + 1 };
            }

            if (b < ' ') {
                return .{
                    .diag = .{
                        .kind = .unescaped_control,
                        .start = start,
                        .end = p + 1,
                    },
                };
            }

            if (b == '\\') {
                const bs = p;
                p += 1;

                if (p >= source.len) {
                    return .{
                        .diag = .{
                            .kind = .unterminated_string,
                            .start = start,
                            .end = source.len,
                        },
                    };
                }

                const esc = source[p];

                if (esc == 'x') {
                    p += 1;

                    if (p >= source.len) {
                        return .{
                            .diag = .{
                                .kind = .unterminated_string,
                                .start = start,
                                .end = source.len,
                            },
                        };
                    }

                    if (!isHexDigit(source[p])) {
                        return .{
                            .diag = .{
                                .kind = .unsupported_string_escape,
                                .start = bs,
                                .end = p + 1,
                            },
                        };
                    }

                    p += 1;

                    if (p >= source.len) {
                        return .{
                            .diag = .{
                                .kind = .unterminated_string,
                                .start = start,
                                .end = source.len,
                            },
                        };
                    }

                    if (!isHexDigit(source[p])) {
                        return .{
                            .diag = .{
                                .kind = .unsupported_string_escape,
                                .start = bs,
                                .end = p + 1,
                            },
                        };
                    }

                    p += 1;

                    break;
                }

                if (esc == '0') {
                    if (p + 1 < source.len and isDigit(source[p + 1])) {
                        return .{
                            .diag = .{
                                .kind = .unsupported_string_escape,
                                .start = bs,
                                .end = p + 1,
                            },
                        };
                    }

                    p += 1;

                    break;
                }

                if (esc == '"' or esc == '\\' or esc == 'n' or esc == 'r' or esc == 't') {
                    p += 1;

                    break;
                }

                return .{
                    .diag = .{
                        .kind = .unsupported_string_escape,
                        .start = bs,
                        .end = p + 1,
                    },
                };
            }

            if ((b & 0x80) != 0) saw_non_ascii.* = true;

            p += 1;
        }
    }

    return .{
        .diag = .{
            .kind = .unterminated_string,
            .start = start,
            .end = source.len,
        },
    };
}

fn scanLineCommentSimdTracked(
    source: []const u8,
    scan_from: usize,
    saw_non_ascii: *bool,
) struct { end: usize, next_pos: usize, hit_nl: bool } {
    var p = scan_from;
    const lf_v: Vec16 = @splat('\n');
    const cr_v: Vec16 = @splat('\r');

    while (p + 64 <= source.len) {
        const blk = Block64.load(source.ptr + p);

        if (!blk.isAscii()) saw_non_ascii.* = true;

        const mask = packMasks64(
            (blk.c0 == lf_v) | (blk.c0 == cr_v),
            (blk.c1 == lf_v) | (blk.c1 == cr_v),
            (blk.c2 == lf_v) | (blk.c2 == cr_v),
            (blk.c3 == lf_v) | (blk.c3 == cr_v),
        );

        if (mask != 0) {
            const hit = p + @ctz(mask);

            return .{ .end = hit, .next_pos = hit + 1, .hit_nl = true };
        }

        p += 64;
    }

    while (p + 16 <= source.len) {
        const v: Vec16 = source[p..][0..16].*;

        if (@reduce(.Max, v) >= 0x80) saw_non_ascii.* = true;

        const hits = (v == lf_v) | (v == cr_v);

        if (@reduce(.Or, hits)) {
            const hit = p + @ctz(simd.boolMask16(hits));

            return .{ .end = hit, .next_pos = hit + 1, .hit_nl = true };
        }

        p += 16;
    }

    while (p < source.len) : (p += 1) {
        const b = source[p];

        if ((b & 0x80) != 0) saw_non_ascii.* = true;

        if (isNewline(b)) {
            return .{ .end = p, .next_pos = p + 1, .hit_nl = true };
        }
    }

    return .{ .end = source.len, .next_pos = source.len, .hit_nl = false };
}

fn scanBlockCommentSimdTracked(
    source: []const u8,
    start: usize,
    line_break: *bool,
    saw_non_ascii: *bool,
) ?usize {
    var p = start + 2;
    const star_v: Vec16 = @splat('*');
    const lf_v: Vec16 = @splat('\n');
    const cr_v: Vec16 = @splat('\r');

    while (p + 64 <= source.len) {
        const blk = Block64.load(source.ptr + p);

        if (!blk.isAscii()) saw_non_ascii.* = true;

        var stars = simd.eqMask64(blk, '*', false);

        const nl_mask = if (!line_break.*)
            packMasks64(
                (blk.c0 == lf_v) | (blk.c0 == cr_v),
                (blk.c1 == lf_v) | (blk.c1 == cr_v),
                (blk.c2 == lf_v) | (blk.c2 == cr_v),
                (blk.c3 == lf_v) | (blk.c3 == cr_v),
            )

        else
            0;

        while (stars != 0) : (stars &= stars - 1) {
            const bit_idx = @ctz(stars);
            const at = p + bit_idx;

            if (at + 1 < source.len and source[at + 1] == '/') {
                if (!line_break.* and bit_idx > 0) {
                    const before_mask = (@as(u64, 1) << @intCast(bit_idx)) - 1;

                    if ((nl_mask & before_mask) != 0) line_break.* = true;
                }

                return at + 2;
            }
        }

        if (!line_break.* and nl_mask != 0) {
            line_break.* = true;
        }

        p += 64;
    }

    while (p + 16 <= source.len) {
        const v: Vec16 = source[p..][0..16].*;

        if (@reduce(.Max, v) >= 0x80) saw_non_ascii.* = true;

        var stars: u16 = simd.boolMask16(v == star_v);
        const nl_mask: u16 = if (!line_break.*) simd.boolMask16((v == lf_v) | (v == cr_v)) else 0;

        while (stars != 0) : (stars &= stars - 1) {
            const bit_idx = @ctz(stars);
            const at = p + bit_idx;

            if (at + 1 < source.len and source[at + 1] == '/') {
                if (!line_break.* and bit_idx > 0) {
                    const before_mask: u16 = (@as(u16, 1) << @intCast(bit_idx)) - 1;

                    if ((nl_mask & before_mask) != 0) line_break.* = true;
                }

                return at + 2;
            }
        }

        if (!line_break.* and nl_mask != 0) {
            line_break.* = true;
        }

        p += 16;
    }

    while (p < source.len) : (p += 1) {
        const cb = source[p];

        if ((cb & 0x80) != 0) saw_non_ascii.* = true;

        if (cb == '*' and p + 1 < source.len and source[p + 1] == '/') {
            return p + 2;
        }

        if (isNewline(cb)) line_break.* = true;
    }

    return null;
}

/// 64-byte `@ctz`-compaction SIMD ZX lexer reusing caller-owned `tokens` and `comments` buffers.
pub fn lexSimdInto(
    allocator: std.mem.Allocator,
    source: []const u8,
    tokens: *std.ArrayList(Token),
    comments: *std.ArrayList(Span),
) !Diagnostic {
    tokens.clearRetainingCapacity();
    comments.clearRetainingCapacity();

    const min_cap = source.len / 4 + 16;

    if (tokens.capacity < min_cap) try tokens.ensureTotalCapacity(allocator, min_cap);
    if (comments.capacity < 16) try comments.ensureTotalCapacity(allocator, 16);

    var saw_non_ascii = false;
    var line_break = false;
    var block_base: usize = 0;

    while (block_base + 64 <= source.len) {
        try tokens.ensureUnusedCapacity(allocator, 64);

        const blk = Block64.load(source.ptr + block_base);

        if (!blk.isAscii()) saw_non_ascii = true;

        const masks = classifyLoadedBlock64(blk);
        var active: u64 = ~masks.ws_mask;
        var cursor: usize = 0;
        var jumped_to: usize = 0;

        while (active != 0) {
            const rel: u6 = @intCast(@ctz(active));

            if (!line_break) {
                const before_rel = (@as(u64, 1) << rel) - 1;

                if (((masks.nl_mask & before_rel) >> @as(u6, @intCast(cursor))) != 0) {
                    line_break = true;
                }
            }

            const pos = block_base + rel;
            const b = source[pos];

            switch (byte_action[b]) {
                .single_punct => {
                    tokens.appendAssumeCapacity(.{
                        .kind = .Punctuation,
                        .word = .Root,
                        .symbol = single_symbol[b],
                        .span = .{ .start = pos, .end = pos + 1 },
                        .line_break = tokens.items.len > 0 and line_break,
                        .dollar = false,
                    });

                    line_break = false;
                    cursor = @as(usize, rel) + 1;
                    active &= active - 1;
                },
                .ident_start => {
                    const non_ident = ((~masks.ident_mask) >> rel) >> 1;

                    if (non_ident != 0) {
                        const end_rel = @as(usize, rel) + 1 + @ctz(non_ident);
                        const end_pos = block_base + end_rel;
                        const word = matchZxKeyword(source, pos, end_pos);
                        const kind: Kind = if (isReservedKeyword(word)) .Keyword else .Identifier;

                        tokens.appendAssumeCapacity(.{
                            .kind = kind,
                            .word = word,
                            .symbol = .None,
                            .span = .{ .start = pos, .end = end_pos },
                            .line_break = tokens.items.len > 0 and line_break,
                            .dollar = b == '$',
                        });

                        line_break = false;
                        cursor = end_rel;
                        active &= @as(u64, std.math.maxInt(u64)) << @as(u6, @intCast(end_rel));
                    } else {
                        const end_pos = @call(.never_inline, scanIdentTail, .{ source, block_base + 64 });
                        const word = matchZxKeyword(source, pos, end_pos);
                        const kind: Kind = if (isReservedKeyword(word)) .Keyword else .Identifier;

                        tokens.appendAssumeCapacity(.{
                            .kind = kind,
                            .word = word,
                            .symbol = .None,
                            .span = .{ .start = pos, .end = end_pos },
                            .line_break = tokens.items.len > 0 and line_break,
                            .dollar = b == '$',
                        });

                        line_break = false;
                        jumped_to = end_pos;

                        break;
                    }
                },
                .digit => {
                    var end_pos = pos + 1;

                    while (end_pos < source.len and isDigit(source[end_pos])) : (end_pos += 1) {}

                    if (end_pos < source.len) {
                        const next_c = source[end_pos];
                        const next_lo = next_c | 32;

                        if (next_c == '.' or next_lo == 'e' or next_c == '_' or
                            ((next_lo == 'x' or next_lo == 'b' or next_lo == 'o') and end_pos == pos + 1 and b == '0'))
                        {
                            switch (@call(.never_inline, scanNumber, .{ source, pos })) {
                                .ok => |num_end| end_pos = num_end,
                                .diag => |d| return failWithUtf8Check(source, tokens, comments, d),
                            }
                        }
                    }

                    tokens.appendAssumeCapacity(.{
                        .kind = .Number,
                        .word = .Root,
                        .symbol = .None,
                        .span = .{ .start = pos, .end = end_pos },
                        .line_break = tokens.items.len > 0 and line_break,
                        .dollar = false,
                    });

                    line_break = false;

                    if (end_pos < block_base + 64) {
                        const end_rel = end_pos - block_base;

                        cursor = end_rel;
                        active &= @as(u64, std.math.maxInt(u64)) << @as(u6, @intCast(end_rel));
                    } else {
                        jumped_to = end_pos;

                        break;
                    }
                },
                .compound_op => {
                    const has_next = pos + 1 < source.len;
                    const has_after = pos + 2 < source.len;
                    const next: u8 = if (has_next) source[pos + 1] else 0;
                    const after: u8 = if (has_after) source[pos + 2] else 0;
                    const len = operatorLength(b, next, after, has_next, has_after);
                    const sym = punctuationSymbol(b, next, len);

                    tokens.appendAssumeCapacity(.{
                        .kind = .Punctuation,
                        .word = .Root,
                        .symbol = sym,
                        .span = .{ .start = pos, .end = pos + len },
                        .line_break = tokens.items.len > 0 and line_break,
                        .dollar = false,
                    });

                    line_break = false;

                    const end_rel = @as(usize, rel) + len;

                    if (end_rel < 64) {
                        cursor = end_rel;
                        active &= @as(u64, std.math.maxInt(u64)) << @as(u6, @intCast(end_rel));
                    } else {
                        jumped_to = block_base + end_rel;

                        break;
                    }
                },
                .slash => {
                    if (pos + 1 < source.len) {
                        const next = source[pos + 1];

                        if (next == '/') {
                            const nl_after = (masks.nl_mask >> rel) >> 2;

                            if (nl_after != 0) {
                                const hit_rel = @as(usize, rel) + 2 + @ctz(nl_after);
                                const hit_pos = block_base + hit_rel;

                                try comments.append(allocator, .{ .start = pos, .end = hit_pos });

                                line_break = true;
                                const next_rel = hit_rel + 1;

                                if (next_rel < 64) {
                                    cursor = next_rel;
                                    active &= @as(u64, std.math.maxInt(u64)) << @as(u6, @intCast(next_rel));

                                    continue;
                                }

                                jumped_to = block_base + 64;

                                break;
                            }

                            const scan_from = @max(pos + 2, block_base + 64);

                            const res = @call(.never_inline, scanLineCommentSimdTracked, .{
                                source,
                                scan_from,
                                &saw_non_ascii,
                            });

                            try comments.append(allocator, .{ .start = pos, .end = res.end });

                            if (res.hit_nl) line_break = true;

                            jumped_to = res.next_pos;

                            break;
                        }

                        if (next == '*') {
                            const end_pos = @call(.never_inline, scanBlockCommentSimdTracked, .{
                                source,
                                pos,
                                &line_break,
                                &saw_non_ascii,
                            }) orelse return failWithUtf8Check(source, tokens, comments, .{
                                .kind = .unterminated_block_comment,
                                .start = pos,
                                .end = source.len,
                            });

                            try comments.append(allocator, .{ .start = pos, .end = end_pos });

                            if (end_pos < block_base + 64) {
                                const end_rel = end_pos - block_base;
                                cursor = end_rel;
                                active &= @as(u64, std.math.maxInt(u64)) << @as(u6, @intCast(end_rel));

                                continue;
                            }

                            jumped_to = end_pos;

                            break;
                        }
                    }

                    tokens.appendAssumeCapacity(.{
                        .kind = .Punctuation,
                        .word = .Root,
                        .symbol = .Slash,
                        .span = .{ .start = pos, .end = pos + 1 },
                        .line_break = tokens.items.len > 0 and line_break,
                        .dollar = false,
                    });

                    line_break = false;
                    cursor = @as(usize, rel) + 1;
                    active &= active - 1;
                },
                .quote => {
                    switch (@call(.never_inline, scanStringSimdTracked, .{ source, pos, &saw_non_ascii })) {
                        .ok => |end_pos| {
                            tokens.appendAssumeCapacity(.{
                                .kind = .String,
                                .word = .Root,
                                .symbol = .None,
                                .span = .{ .start = pos, .end = end_pos },
                                .line_break = tokens.items.len > 0 and line_break,
                                .dollar = false,
                            });

                            line_break = false;

                            if (end_pos < block_base + 64) {
                                const end_rel = end_pos - block_base;
                                cursor = end_rel;
                                active &= @as(u64, std.math.maxInt(u64)) << @as(u6, @intCast(end_rel));
                            } else {
                                jumped_to = end_pos;

                                break;
                            }
                        },
                        .diag => |d| return failWithUtf8Check(source, tokens, comments, d),
                    }
                },
                .apostrophe => {
                    switch (@call(.never_inline, scanChar, .{ source, pos, &saw_non_ascii })) {
                        .ok => |end_pos| {
                            tokens.appendAssumeCapacity(.{
                                .kind = .Char,
                                .word = .Root,
                                .symbol = .None,
                                .span = .{ .start = pos, .end = end_pos },
                                .line_break = tokens.items.len > 0 and line_break,
                                .dollar = false,
                            });

                            line_break = false;

                            if (end_pos < block_base + 64) {
                                const end_rel = end_pos - block_base;
                                cursor = end_rel;
                                active &= @as(u64, std.math.maxInt(u64)) << @as(u6, @intCast(end_rel));
                            } else {
                                jumped_to = end_pos;

                                break;
                            }
                        },
                        .diag => |d| return failWithUtf8Check(source, tokens, comments, d),
                    }
                },
                .backtick => {
                    switch (@call(.never_inline, scanTemplate, .{ source, pos, true, &saw_non_ascii })) {
                        .ok => |end_pos| {
                            tokens.appendAssumeCapacity(.{
                                .kind = .Template,
                                .word = .Root,
                                .symbol = .None,
                                .span = .{ .start = pos, .end = end_pos },
                                .line_break = tokens.items.len > 0 and line_break,
                                .dollar = false,
                            });

                            line_break = false;

                            if (end_pos < block_base + 64) {
                                const end_rel = end_pos - block_base;
                                cursor = end_rel;
                                active &= @as(u64, std.math.maxInt(u64)) << @as(u6, @intCast(end_rel));
                            } else {
                                jumped_to = end_pos;

                                break;
                            }
                        },
                        .diag => |d| return failWithUtf8Check(source, tokens, comments, d),
                    }
                },
                .unexpected => {
                    return failWithUtf8Check(source, tokens, comments, .{
                        .kind = .unexpected_character,
                        .start = pos,
                        .end = pos + 1,
                    });
                },
            }
        }

        if (jumped_to != 0) {
            block_base = jumped_to;
        } else {
            if (!line_break and cursor < 64 and ((masks.nl_mask >> @as(u6, @intCast(cursor))) != 0)) {
                line_break = true;
            }

            block_base += 64;
        }
    }

    var pos = block_base;

    while (pos < source.len) {
        const b = source[pos];

        if ((b & 0x80) != 0) saw_non_ascii = true;

        if (isWhitespace(b)) {
            if (isNewline(b)) line_break = true;

            pos += 1;

            continue;
        }

        try tokens.ensureUnusedCapacity(allocator, 2);

        switch (byte_action[b]) {
            .single_punct => {
                tokens.appendAssumeCapacity(.{
                    .kind = .Punctuation,
                    .word = .Root,
                    .symbol = single_symbol[b],
                    .span = .{ .start = pos, .end = pos + 1 },
                    .line_break = tokens.items.len > 0 and line_break,
                    .dollar = false,
                });

                line_break = false;
                pos += 1;
            },
            .ident_start => {
                const ident_start = pos;
                pos += 1;

                while (pos < source.len and isIdentContinue(source[pos])) : (pos += 1) {}

                const word = matchZxKeyword(source, ident_start, pos);
                const kind: Kind = if (isReservedKeyword(word)) .Keyword else .Identifier;

                tokens.appendAssumeCapacity(.{
                    .kind = kind,
                    .word = word,
                    .symbol = .None,
                    .span = .{ .start = ident_start, .end = pos },
                    .line_break = tokens.items.len > 0 and line_break,
                    .dollar = b == '$',
                });

                line_break = false;
            },
            .digit => {
                switch (@call(.never_inline, scanNumber, .{ source, pos })) {
                    .ok => |end_pos| {
                        tokens.appendAssumeCapacity(.{
                            .kind = .Number,
                            .word = .Root,
                            .symbol = .None,
                            .span = .{ .start = pos, .end = end_pos },
                            .line_break = tokens.items.len > 0 and line_break,
                            .dollar = false,
                        });

                        line_break = false;
                        pos = end_pos;
                    },
                    .diag => |d| return failWithUtf8Check(source, tokens, comments, d),
                }
            },
            .compound_op => {
                const has_next = pos + 1 < source.len;
                const has_after = pos + 2 < source.len;
                const next: u8 = if (has_next) source[pos + 1] else 0;
                const after: u8 = if (has_after) source[pos + 2] else 0;
                const len = operatorLength(b, next, after, has_next, has_after);
                const sym = punctuationSymbol(b, next, len);

                tokens.appendAssumeCapacity(.{
                    .kind = .Punctuation,
                    .word = .Root,
                    .symbol = sym,
                    .span = .{ .start = pos, .end = pos + len },
                    .line_break = tokens.items.len > 0 and line_break,
                    .dollar = false,
                });

                line_break = false;
                pos += len;
            },
            .slash => {
                if (pos + 1 < source.len) {
                    const next = source[pos + 1];

                    if (next == '/') {
                        const start = pos;
                        pos += 2;

                        while (pos < source.len and !isNewline(source[pos])) {
                            if ((source[pos] & 0x80) != 0) saw_non_ascii = true;

                            pos += 1;
                        }

                        try comments.append(allocator, .{ .start = start, .end = pos });

                        if (pos < source.len) {
                            line_break = true;
                            pos += 1;
                        }

                        continue;
                    }

                    if (next == '*') {
                        const end_pos = @call(.never_inline, scanBlockCommentSimdTracked, .{
                            source,
                            pos,
                            &line_break,
                            &saw_non_ascii,
                        }) orelse return failWithUtf8Check(source, tokens, comments, .{
                            .kind = .unterminated_block_comment,
                            .start = pos,
                            .end = source.len,
                        });

                        try comments.append(allocator, .{ .start = pos, .end = end_pos });

                        pos = end_pos;

                        continue;
                    }
                }

                tokens.appendAssumeCapacity(.{
                    .kind = .Punctuation,
                    .word = .Root,
                    .symbol = .Slash,
                    .span = .{ .start = pos, .end = pos + 1 },
                    .line_break = tokens.items.len > 0 and line_break,
                    .dollar = false,
                });

                line_break = false;
                pos += 1;
            },
            .quote => {
                switch (@call(.never_inline, scanStringSimdTracked, .{ source, pos, &saw_non_ascii })) {
                    .ok => |end_pos| {
                        tokens.appendAssumeCapacity(.{
                            .kind = .String,
                            .word = .Root,
                            .symbol = .None,
                            .span = .{ .start = pos, .end = end_pos },
                            .line_break = tokens.items.len > 0 and line_break,
                            .dollar = false,
                        });

                        line_break = false;
                        pos = end_pos;
                    },
                    .diag => |d| return failWithUtf8Check(source, tokens, comments, d),
                }
            },
            .apostrophe => {
                switch (@call(.never_inline, scanChar, .{ source, pos, &saw_non_ascii })) {
                    .ok => |end_pos| {
                        tokens.appendAssumeCapacity(.{
                            .kind = .Char,
                            .word = .Root,
                            .symbol = .None,
                            .span = .{ .start = pos, .end = end_pos },
                            .line_break = tokens.items.len > 0 and line_break,
                            .dollar = false,
                        });

                        line_break = false;
                        pos = end_pos;
                    },
                    .diag => |d| return failWithUtf8Check(source, tokens, comments, d),
                }
            },
            .backtick => {
                switch (@call(.never_inline, scanTemplate, .{ source, pos, true, &saw_non_ascii })) {
                    .ok => |end_pos| {
                        tokens.appendAssumeCapacity(.{
                            .kind = .Template,
                            .word = .Root,
                            .symbol = .None,
                            .span = .{ .start = pos, .end = end_pos },
                            .line_break = tokens.items.len > 0 and line_break,
                            .dollar = false,
                        });

                        line_break = false;
                        pos = end_pos;
                    },
                    .diag => |d| return failWithUtf8Check(source, tokens, comments, d),
                }
            },
            .unexpected => {
                return failWithUtf8Check(source, tokens, comments, .{
                    .kind = .unexpected_character,
                    .start = pos,
                    .end = pos + 1,
                });
            },
        }
    }

    if (saw_non_ascii and !UtfSimd.validateUtf8(source)) {
        return failInto(tokens, comments, .{
            .kind = .invalid_utf8,
            .start = 0,
            .end = source.len,
        });
    }

    try tokens.append(allocator, .{
        .kind = .Eof,
        .word = .Root,
        .symbol = .None,
        .span = .{ .start = source.len, .end = source.len },
        .line_break = tokens.items.len > 0 and line_break,
        .dollar = false,
    });

    return .{ .kind = .none, .start = 0, .end = 0 };
}

/// 64-byte SIMD-accelerated ZX lexer matching `lexScalar` bit-for-bit.
pub fn lexSimd(allocator: std.mem.Allocator, source: []const u8) !Result {
    return lexWith(allocator, source, lexSimdInto);
}
