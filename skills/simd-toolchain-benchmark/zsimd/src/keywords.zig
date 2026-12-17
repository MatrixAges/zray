const std = @import("std");

pub const Keyword = enum {
    kw_import,
    kw_export,
    kw_from,
    kw_type,
    kw_enum,
    kw_const,
    kw_function,
    kw_default,
    kw_return,
    kw_if,
    kw_else,
    kw_match,
    kw_switch,
    kw_case,
    kw_loop,
    kw_try,
    kw_throw,
    kw_error,
    kw_async,
    kw_await,
    kw_parallel,
    kw_as,
    kw_true,
    kw_false,
    kw_null,
    kw_void,
    kw_bool,
    kw_string,
    kw_declare,
    kw_capability,
    kw_hook,
    kw_yield,
    kw_in,
    kw_and,
    kw_or,
    kw_u8,
    kw_u16,
    kw_u32,
    kw_u64,
    kw_i32,
    kw_i64,
    kw_f32,
    kw_f64,
};

fn pack8(comptime s: []const u8) u64 {
    @setEvalBranchQuota(2000);

    var out: [8]u8 = @splat(0);

    for (s, 0..) |c, i| out[i] = c;

    return std.mem.readInt(u64, &out, .little);
}

fn packLo2(comptime s: []const u8) u16 {
    var out: [2]u8 = @splat(0);

    for (s[8..], 0..) |c, i| out[i] = c;

    return std.mem.readInt(u16, &out, .little);
}

const PackedKw = struct {
    const @"import" = pack8("import");
    const @"export" = pack8("export");
    const @"from" = pack8("from");
    const @"type" = pack8("type");
    const @"enum" = pack8("enum");
    const @"const" = pack8("const");
    const @"function" = pack8("function");
    const @"default" = pack8("default");
    const @"return" = pack8("return");
    const @"if" = pack8("if");
    const @"else" = pack8("else");
    const @"match" = pack8("match");
    const @"switch" = pack8("switch");
    const @"case" = pack8("case");
    const @"loop" = pack8("loop");
    const @"try" = pack8("try");
    const @"throw" = pack8("throw");
    const @"error" = pack8("error");
    const @"async" = pack8("async");
    const @"await" = pack8("await");
    const @"parallel" = pack8("parallel");
    const @"as" = pack8("as");
    const @"true" = pack8("true");
    const @"false" = pack8("false");
    const @"null" = pack8("null");
    const @"void" = pack8("void");
    const @"bool" = pack8("bool");
    const @"string" = pack8("string");
    const @"declare" = pack8("declare");
    const @"hook" = pack8("hook");
    const @"yield" = pack8("yield");
    const @"in" = pack8("in");
    const @"and" = pack8("and");
    const @"or" = pack8("or");
    const @"u8" = pack8("u8");
    const @"u16" = pack8("u16");
    const @"u32" = pack8("u32");
    const @"u64" = pack8("u64");
    const @"i32" = pack8("i32");
    const @"i64" = pack8("i64");
    const @"f32" = pack8("f32");
    const @"f64" = pack8("f64");
    const cap_hi = pack8("capabili");
    const cap_lo = packLo2("capability");
};

inline fn loadPadded8(slice: []const u8) u64 {
    if (slice.len == 8) return std.mem.readInt(u64, slice[0..8], .little);

    var buf: [8]u8 = @splat(0);

    @memcpy(buf[0..slice.len], slice);

    return std.mem.readInt(u64, &buf, .little);
}

/// Fast SWAR keyword lookup for 1..10-byte ZX keywords using masked `u64` comparisons
/// (zero heap, zero trie pointer chase, single integer jump table).
pub inline fn matchKeywordSwar(ident: []const u8) ?Keyword {
    if (ident.len < 2 or ident.len > 10) return null;

    if (ident.len <= 8) {
        // Note: combining len into top/xor or switching directly on len -> u64 compare!
        const w = loadPadded8(ident);

        return switch (w) {
            PackedKw.@"import" => if (ident.len == 6) .kw_import else null,
            PackedKw.@"export" => if (ident.len == 6) .kw_export else null,
            PackedKw.@"from" => if (ident.len == 4) .kw_from else null,
            PackedKw.@"type" => if (ident.len == 4) .kw_type else null,
            PackedKw.@"enum" => if (ident.len == 4) .kw_enum else null,
            PackedKw.@"const" => if (ident.len == 5) .kw_const else null,
            PackedKw.@"function" => if (ident.len == 8) .kw_function else null,
            PackedKw.@"default" => if (ident.len == 7) .kw_default else null,
            PackedKw.@"return" => if (ident.len == 6) .kw_return else null,
            PackedKw.@"if" => if (ident.len == 2) .kw_if else null,
            PackedKw.@"else" => if (ident.len == 4) .kw_else else null,
            PackedKw.@"match" => if (ident.len == 5) .kw_match else null,
            PackedKw.@"switch" => if (ident.len == 6) .kw_switch else null,
            PackedKw.@"case" => if (ident.len == 4) .kw_case else null,
            PackedKw.@"loop" => if (ident.len == 4) .kw_loop else null,
            PackedKw.@"try" => if (ident.len == 3) .kw_try else null,
            PackedKw.@"throw" => if (ident.len == 5) .kw_throw else null,
            PackedKw.@"error" => if (ident.len == 5) .kw_error else null,
            PackedKw.@"async" => if (ident.len == 5) .kw_async else null,
            PackedKw.@"await" => if (ident.len == 5) .kw_await else null,
            PackedKw.@"parallel" => if (ident.len == 8) .kw_parallel else null,
            PackedKw.@"as" => if (ident.len == 2) .kw_as else null,
            PackedKw.@"true" => if (ident.len == 4) .kw_true else null,
            PackedKw.@"false" => if (ident.len == 5) .kw_false else null,
            PackedKw.@"null" => if (ident.len == 4) .kw_null else null,
            PackedKw.@"void" => if (ident.len == 4) .kw_void else null,
            PackedKw.@"bool" => if (ident.len == 4) .kw_bool else null,
            PackedKw.@"string" => if (ident.len == 6) .kw_string else null,
            PackedKw.@"declare" => if (ident.len == 7) .kw_declare else null,
            PackedKw.@"hook" => if (ident.len == 4) .kw_hook else null,
            PackedKw.@"yield" => if (ident.len == 5) .kw_yield else null,
            PackedKw.@"in" => if (ident.len == 2) .kw_in else null,
            PackedKw.@"and" => if (ident.len == 3) .kw_and else null,
            PackedKw.@"or" => if (ident.len == 2) .kw_or else null,
            PackedKw.@"u8" => if (ident.len == 2) .kw_u8 else null,
            PackedKw.@"u16" => if (ident.len == 3) .kw_u16 else null,
            PackedKw.@"u32" => if (ident.len == 3) .kw_u32 else null,
            PackedKw.@"u64" => if (ident.len == 3) .kw_u64 else null,
            PackedKw.@"i32" => if (ident.len == 3) .kw_i32 else null,
            PackedKw.@"i64" => if (ident.len == 3) .kw_i64 else null,
            PackedKw.@"f32" => if (ident.len == 3) .kw_f32 else null,
            PackedKw.@"f64" => if (ident.len == 3) .kw_f64 else null,
            else => null,
        };
    }

    if (ident.len == 10) {
        const w0 = std.mem.readInt(u64, ident[0..8], .little);
        const w1 = std.mem.readInt(u16, ident[8..10], .little);

        if (w0 == PackedKw.cap_hi and w1 == PackedKw.cap_lo) return .kw_capability;
    }

    return null;
}

/// Fast-path SWAR match when caller guarantees at least 8 readable bytes (zero copy, single `u64` load + shift mask).
pub inline fn matchKeywordFast8(ptr: [*]const u8, len: usize) ?Keyword {
    if (len < 2 or len > 10) return null;

    if (len <= 8) {
        const raw = std.mem.readInt(u64, ptr[0..8], .little);
        const shift: u6 = @intCast((8 - len) * 8);
        const w = raw & (@as(u64, 0xFFFFFFFFFFFFFFFF) >> shift);

        return switch (w) {
            PackedKw.@"import" => .kw_import,
            PackedKw.@"export" => .kw_export,
            PackedKw.@"from" => .kw_from,
            PackedKw.@"type" => .kw_type,
            PackedKw.@"enum" => .kw_enum,
            PackedKw.@"const" => .kw_const,
            PackedKw.@"function" => .kw_function,
            PackedKw.@"default" => .kw_default,
            PackedKw.@"return" => .kw_return,
            PackedKw.@"if" => .kw_if,
            PackedKw.@"else" => .kw_else,
            PackedKw.@"match" => .kw_match,
            PackedKw.@"switch" => .kw_switch,
            PackedKw.@"case" => .kw_case,
            PackedKw.@"loop" => .kw_loop,
            PackedKw.@"try" => .kw_try,
            PackedKw.@"throw" => .kw_throw,
            PackedKw.@"error" => .kw_error,
            PackedKw.@"async" => .kw_async,
            PackedKw.@"await" => .kw_await,
            PackedKw.@"parallel" => .kw_parallel,
            PackedKw.@"as" => .kw_as,
            PackedKw.@"true" => .kw_true,
            PackedKw.@"false" => .kw_false,
            PackedKw.@"null" => .kw_null,
            PackedKw.@"void" => .kw_void,
            PackedKw.@"bool" => .kw_bool,
            PackedKw.@"string" => .kw_string,
            PackedKw.@"declare" => .kw_declare,
            PackedKw.@"hook" => .kw_hook,
            PackedKw.@"yield" => .kw_yield,
            PackedKw.@"in" => .kw_in,
            PackedKw.@"and" => .kw_and,
            PackedKw.@"or" => .kw_or,
            PackedKw.@"u8" => .kw_u8,
            PackedKw.@"u16" => .kw_u16,
            PackedKw.@"u32" => .kw_u32,
            PackedKw.@"u64" => .kw_u64,
            PackedKw.@"i32" => .kw_i32,
            PackedKw.@"i64" => .kw_i64,
            PackedKw.@"f32" => .kw_f32,
            PackedKw.@"f64" => .kw_f64,
            else => null,
        };
    }

    return matchKeywordSwar(ptr[0..len]);
}

/// Scalar baseline (`std.StaticStringMap`) for fair A/B benchmark comparison.
pub fn matchKeywordBaseline(ident: []const u8) ?Keyword {
    const map = std.StaticStringMap(Keyword).initComptime(.{
        .{ "import", .kw_import },
        .{ "export", .kw_export },
        .{ "from", .kw_from },
        .{ "type", .kw_type },
        .{ "enum", .kw_enum },
        .{ "const", .kw_const },
        .{ "function", .kw_function },
        .{ "default", .kw_default },
        .{ "return", .kw_return },
        .{ "if", .kw_if },
        .{ "else", .kw_else },
        .{ "match", .kw_match },
        .{ "switch", .kw_switch },
        .{ "case", .kw_case },
        .{ "loop", .kw_loop },
        .{ "try", .kw_try },
        .{ "throw", .kw_throw },
        .{ "error", .kw_error },
        .{ "async", .kw_async },
        .{ "await", .kw_await },
        .{ "parallel", .kw_parallel },
        .{ "as", .kw_as },
        .{ "true", .kw_true },
        .{ "false", .kw_false },
        .{ "null", .kw_null },
        .{ "void", .kw_void },
        .{ "bool", .kw_bool },
        .{ "string", .kw_string },
        .{ "declare", .kw_declare },
        .{ "capability", .kw_capability },
        .{ "hook", .kw_hook },
        .{ "yield", .kw_yield },
        .{ "in", .kw_in },
        .{ "and", .kw_and },
        .{ "or", .kw_or },
        .{ "u8", .kw_u8 },
        .{ "u16", .kw_u16 },
        .{ "u32", .kw_u32 },
        .{ "u64", .kw_u64 },
        .{ "i32", .kw_i32 },
        .{ "i64", .kw_i64 },
        .{ "f32", .kw_f32 },
        .{ "f64", .kw_f64 },
    });

    return map.get(ident);
}
