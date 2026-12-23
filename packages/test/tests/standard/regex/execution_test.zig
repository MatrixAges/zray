const std = @import("std");
const program = @import("program");
const zsimd = @import("zsimd");
const allocation_testing = @import("allocation_testing");
const regex = zsimd.regex;
const testing = std.testing;
const Arena = std.heap.ArenaAllocator;

const CaseSpec = struct {
    op: []const u8,
    pattern: []const u8 = "",
    patterns: []const []const u8 = &.{},
    text: []const u8 = "",
    flags_mask: u8 = 0,
    start: u64 = 0,
    chunk_size: u64 = 0,
};

const EngineCode = struct {
    pub const literal: u8 = 0;
    pub const dense_dfa: u8 = 1;
    pub const limex64: u8 = 2;
    pub const limex128: u8 = 3;
    pub const thompson_nfa: u8 = 4;
    pub const teddy8: u8 = 5;
    pub const empty: u8 = 6;
};

fn unwrapResult(raw: anytype) if (@typeInfo(@TypeOf(raw)) == .pointer and @typeInfo(@TypeOf(raw)).pointer.size == .one) @typeInfo(@TypeOf(raw)).pointer.child else @TypeOf(raw) {
    return if (@typeInfo(@TypeOf(raw)) == .pointer and @typeInfo(@TypeOf(raw)).pointer.size == .one) raw.* else raw;
}

const ProgramOutput = blk: {
    const ret = @typeInfo(@TypeOf(program.execute)).@"fn".return_type.?;
    const payload = @typeInfo(ret).error_union.payload;

    break :blk if (@typeInfo(payload) == .pointer) @typeInfo(payload).pointer.child else payload;
};

fn runZx(arena: *Arena, spec: CaseSpec) !ProgramOutput {
    const raw = try program.execute(arena, .{
        .op = spec.op,
        .pattern = spec.pattern,
        .patterns = spec.patterns,
        .text = spec.text,
        .flags_mask = spec.flags_mask,
        .start = spec.start,
        .chunk_size = spec.chunk_size,
    });

    return unwrapResult(raw);
}

fn toZsimdFlags(flags_mask: u8) regex.Flags {
    return .{
        .case_insensitive = (flags_mask & 1) != 0,
        .multiline = (flags_mask & 2) != 0,
        .dot_all = (flags_mask & 4) != 0,
    };
}

fn assertSingleParity(
    allocator: std.mem.Allocator,
    arena: *Arena,
    pattern: []const u8,
    flags_mask: u8,
    text: []const u8,
    find_start: u64,
) !void {
    var z_re = try regex.Regex.compile(allocator, pattern, toZsimdFlags(flags_mask));

    defer z_re.deinit();

    // 1. isMatch
    _ = arena.reset(.retain_capacity);

    const zx_match = try runZx(arena, .{
        .op = "isMatch",
        .pattern = pattern,
        .text = text,
        .flags_mask = flags_mask,
    });

    try testing.expectEqual(z_re.isMatch(text), zx_match.matched);

    // 2. find
    _ = arena.reset(.retain_capacity);

    const zx_find = try runZx(arena, .{
        .op = "find",
        .pattern = pattern,
        .text = text,
        .flags_mask = flags_mask,
    });

    const z_find = z_re.find(text);

    try testing.expectEqual(z_find != null, zx_find.found);

    if (z_find) |m| {
        try testing.expectEqual(@as(u64, m.start), zx_find.start);
        try testing.expectEqual(@as(u64, m.end), zx_find.end);
    }

    // 3. findAt
    _ = arena.reset(.retain_capacity);

    const zx_find_at = try runZx(arena, .{
        .op = "findAt",
        .pattern = pattern,
        .text = text,
        .flags_mask = flags_mask,
        .start = find_start,
    });

    const z_find_at = z_re.findAt(text, @intCast(find_start));

    try testing.expectEqual(z_find_at != null, zx_find_at.found);

    if (z_find_at) |m| {
        try testing.expectEqual(@as(u64, m.start), zx_find_at.start);
        try testing.expectEqual(@as(u64, m.end), zx_find_at.end);
    }

    // 4. findAll
    const max_matches = text.len + 16;
    const z_matches = try allocator.alloc(regex.Match, max_matches);

    defer allocator.free(z_matches);

    const z_all_count = z_re.findAll(text, z_matches);

    _ = arena.reset(.retain_capacity);

    const zx_all = try runZx(arena, .{
        .op = "findAll",
        .pattern = pattern,
        .text = text,
        .flags_mask = flags_mask,
    });

    try testing.expectEqual(zx_all.match_starts.len, zx_all.match_ends.len);
    try testing.expectEqual(z_all_count, zx_all.match_starts.len);

    for (0..z_all_count) |i| {
        try testing.expectEqual(@as(u64, z_matches[i].start), zx_all.match_starts[i]);
        try testing.expectEqual(@as(u64, z_matches[i].end), zx_all.match_ends[i]);
    }

    // 5. countMatches
    _ = arena.reset(.retain_capacity);

    const zx_count = try runZx(arena, .{
        .op = "countMatches",
        .pattern = pattern,
        .text = text,
        .flags_mask = flags_mask,
    });

    try testing.expectEqual(@as(u64, z_re.countMatches(text)), zx_count.count);
    try testing.expectEqual(@as(u64, z_all_count), zx_count.count);
}

fn collectZsimdStreamMatches(
    allocator: std.mem.Allocator,
    set: *const regex.RegexSet,
    text: []const u8,
    chunk_size: usize,
) ![]regex.SetMatch {
    var results: std.ArrayList(regex.SetMatch) = .empty;

    errdefer results.deinit(allocator);

    var scratch: [2048]regex.SetMatch = undefined;
    var state = set.initStream();
    var offset: usize = 0;

    while (offset < text.len) {
        const end = @min(offset + chunk_size, text.len);
        const count = set.scanStream(&state, text[offset..end], &scratch);

        try testing.expect(count <= scratch.len);
        try results.appendSlice(allocator, scratch[0..count]);

        offset = end;
    }

    const tail = set.finishStream(&state, &scratch);

    try testing.expect(tail <= scratch.len);
    try results.appendSlice(allocator, scratch[0..tail]);

    return try results.toOwnedSlice(allocator);
}

fn assertSetParity(
    allocator: std.mem.Allocator,
    arena: *Arena,
    patterns: []const []const u8,
    flags_mask: u8,
    text: []const u8,
) !void {
    var z_set = try regex.RegexSet.compile(allocator, patterns, toZsimdFlags(flags_mask));

    defer z_set.deinit();

    _ = arena.reset(.retain_capacity);

    const zx_any = try runZx(arena, .{
        .op = "isMatchAny",
        .patterns = patterns,
        .text = text,
        .flags_mask = flags_mask,
    });

    try testing.expectEqual(z_set.isMatchAny(text), zx_any.matched);

    const out_buf = try allocator.alloc(regex.SetMatch, (text.len + 1) * patterns.len + 64);

    defer allocator.free(out_buf);

    const z_n = z_set.scanBlock(text, out_buf);

    _ = arena.reset(.retain_capacity);

    const zx_scan = try runZx(arena, .{
        .op = "scanSet",
        .patterns = patterns,
        .text = text,
        .flags_mask = flags_mask,
    });

    try testing.expectEqual(zx_scan.set_pat_ids.len, zx_scan.set_ends.len);
    try testing.expectEqual(z_n, zx_scan.set_pat_ids.len);

    for (0..z_n) |i| {
        try testing.expectEqual(out_buf[i].pattern_id, zx_scan.set_pat_ids[i]);
        try testing.expectEqual(@as(u64, out_buf[i].end), zx_scan.set_ends[i]);
    }
}

fn assertStreamParity(
    allocator: std.mem.Allocator,
    arena: *Arena,
    patterns: []const []const u8,
    flags_mask: u8,
    text: []const u8,
    chunk_sizes: []const u64,
) !void {
    var z_set = try regex.RegexSet.compile(allocator, patterns, toZsimdFlags(flags_mask));

    defer z_set.deinit();

    _ = arena.reset(.retain_capacity);

    const zx_oneshot = try runZx(arena, .{
        .op = "scanSet",
        .patterns = patterns,
        .text = text,
        .flags_mask = flags_mask,
    });

    const exp_ids = try allocator.dupe(u32, zx_oneshot.set_pat_ids);

    defer allocator.free(exp_ids);

    const exp_ends = try allocator.dupe(u64, zx_oneshot.set_ends);

    defer allocator.free(exp_ends);

    for (chunk_sizes) |cs| {
        const z_stream = try collectZsimdStreamMatches(allocator, &z_set, text, @intCast(cs));

        defer allocator.free(z_stream);

        _ = arena.reset(.retain_capacity);

        const zx_stream = try runZx(arena, .{
            .op = "streamScan",
            .patterns = patterns,
            .text = text,
            .flags_mask = flags_mask,
            .chunk_size = cs,
        });

        try testing.expectEqual(zx_stream.set_pat_ids.len, zx_stream.set_ends.len);
        try testing.expectEqual(z_stream.len, zx_stream.set_pat_ids.len);
        try testing.expectEqual(exp_ids.len, zx_stream.set_pat_ids.len);

        for (0..z_stream.len) |i| {
            try testing.expectEqual(z_stream[i].pattern_id, zx_stream.set_pat_ids[i]);
            try testing.expectEqual(@as(u64, z_stream[i].end), zx_stream.set_ends[i]);
            try testing.expectEqual(exp_ids[i], zx_stream.set_pat_ids[i]);
            try testing.expectEqual(exp_ends[i], zx_stream.set_ends[i]);
        }
    }
}

test "std:regex literals differential parity: ASCII, case-insensitive, short, long >64B, and empty" {
    const allocator = testing.allocator;
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const long_needle = "matrix_ages_zray_simd_regex_long_literal_needle_with_more_than_64_bytes_0123456789";
    const long_hay = "prefix_0123456789_" ++ long_needle ++ "_mid_" ++ long_needle ++ "_tail";
    const long_miss = "prefix_0123456789_matrix_ages_zray_simd_regex_long_literal_needle_with_more_than_64_bytes_0123456788_tail";

    const Cases = struct {
        pat: []const u8,
        flags: u8,
        text: []const u8,
        start: u64,
    };

    const cases = [_]Cases{
        .{ .pat = "HTTP/1.1 503", .flags = 0, .text = "2026 GET /a HTTP/1.1 200\nDELETE /b HTTP/1.1 503 fail\nGET /c HTTP/1.1 503 ok", .start = 40 },
        .{ .pat = "HTTP/1.1 503", .flags = 0, .text = "all 200 ok", .start = 0 },
        .{ .pat = "HTTP/1.1 503", .flags = 0, .text = "", .start = 0 },
        .{ .pat = "a", .flags = 0, .text = "abracadabra", .start = 4 },
        .{ .pat = "aa", .flags = 0, .text = "aaaaa", .start = 1 },
        .{ .pat = "hello", .flags = 1, .text = "HeLLo world HELLO zray!", .start = 3 },
        .{ .pat = "(?i)select", .flags = 0, .text = "SELECT x; select y; SeLeCt z;", .start = 6 },
        .{ .pat = long_needle, .flags = 0, .text = long_hay, .start = 25 },
        .{ .pat = long_needle, .flags = 0, .text = long_miss, .start = 0 },
        .{ .pat = "", .flags = 0, .text = "", .start = 0 },
        .{ .pat = "", .flags = 0, .text = "abc", .start = 2 },
    };

    for (cases) |tc| {
        try assertSingleParity(allocator, &arena, tc.pat, tc.flags, tc.text, tc.start);
    }
}

test "std:regex character classes, ranges, negated classes, and escapes differential parity" {
    const allocator = testing.allocator;
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const cases = [_]struct {
        pat: []const u8,
        flags: u8,
        text: []const u8,
        start: u64,
    }{
        .{ .pat = "\\d+", .flags = 0, .text = "abc123def456", .start = 5 },
        .{ .pat = "\\D+", .flags = 0, .text = "12abc_!34xy", .start = 2 },
        .{ .pat = "\\w+", .flags = 0, .text = "---Az_09--foo_bar!", .start = 6 },
        .{ .pat = "\\W+", .flags = 0, .text = "abc-+-xyz===end", .start = 5 },
        .{ .pat = "a\\sb", .flags = 0, .text = "a\tb a\nb a b ab", .start = 2 },
        .{ .pat = "\\S+", .flags = 0, .text = "  tok_1\t tok!2  ", .start = 4 },
        .{ .pat = "a\\nb\\tc\\rd", .flags = 0, .text = "xxa\nb\tc\rdyy", .start = 0 },
        .{ .pat = "\\x41\\x42\\x43", .flags = 0, .text = "zzABCyyabcABC", .start = 5 },
        .{ .pat = "\\.\\+\\*\\(\\)\\\\", .flags = 0, .text = "x.+*()\\y", .start = 0 },
        .{ .pat = "[a-z0-9_]+", .flags = 0, .text = "VAR_1 var_42_ok Z", .start = 4 },
        .{ .pat = "[^0-9]+", .flags = 0, .text = "hello7world!99end", .start = 6 },
        .{ .pat = "[]a]+", .flags = 0, .text = "x]a]]ay", .start = 2 },
        .{ .pat = "[^]a]+", .flags = 0, .text = "]abc]def", .start = 2 },
        .{ .pat = "[-a]+", .flags = 0, .text = "b-a--ac", .start = 2 },
        .{ .pat = "[a-]+", .flags = 0, .text = "ba-a-c", .start = 2 },
        .{ .pat = "[a-f]+", .flags = 1, .text = "0xDEADBEEF_cafe", .start = 4 },
    };

    for (cases) |tc| {
        try assertSingleParity(allocator, &arena, tc.pat, tc.flags, tc.text, tc.start);
    }
}

test "std:regex alternation, grouping, non-capturing, inline flags, and dot_all differential parity" {
    const allocator = testing.allocator;
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const cases = [_]struct {
        pat: []const u8,
        flags: u8,
        text: []const u8,
        start: u64,
    }{
        .{ .pat = "(foo|bar|baz)(?:_[0-9]{2})+", .flags = 0, .text = "foo_12 bar_01_99 qux_12 baz_42", .start = 7 },
        .{ .pat = "ab|abc|a", .flags = 0, .text = "abcab", .start = 1 },
        .{ .pat = "(?i:select|insert)\\s+(?-i:[a-z_]+)", .flags = 0, .text = "SELECT user_name; insert audit_log; SELECT UPPER", .start = 10 },
        .{ .pat = "(?im-s:^hello.*world$)", .flags = 0, .text = "skip\nHELLO zray WORLD\nhello\nworld", .start = 2 },
        .{ .pat = "a.b", .flags = 0, .text = "a\nb axb", .start = 1 },
        .{ .pat = "a.b", .flags = 4, .text = "a\nb axb", .start = 1 },
        .{ .pat = "(?s:a.b)", .flags = 0, .text = "a\nb axb", .start = 0 },
        .{ .pat = "(?:GET|POST|PUT|DELETE) /[a-z0-9/_-]+ HTTP/1\\.[01]", .flags = 0, .text = "GET /api/v1/users HTTP/1.1 POST /auth HTTP/1.0", .start = 10 },
    };

    for (cases) |tc| {
        try assertSingleParity(allocator, &arena, tc.pat, tc.flags, tc.text, tc.start);
    }
}

test "std:regex anchors ^, $, \\A, \\z, \\b, \\B, and (?m) multiline differential parity" {
    const allocator = testing.allocator;
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const multi = "first\nsecond\nthird";

    const cases = [_]struct {
        pat: []const u8,
        flags: u8,
        text: []const u8,
        start: u64,
    }{
        .{ .pat = "^second$", .flags = 0, .text = multi, .start = 0 },
        .{ .pat = "^second$", .flags = 2, .text = multi, .start = 0 },
        .{ .pat = "(?m)^second$", .flags = 0, .text = multi, .start = 3 },
        .{ .pat = "\\Afirst\\nsecond\\nthird\\z", .flags = 2, .text = multi, .start = 0 },
        .{ .pat = "\\Asecond\\z", .flags = 2, .text = multi, .start = 0 },
        .{ .pat = "^[a-z]+$", .flags = 2, .text = "one\n2\nthree\nfour", .start = 4 },
        .{ .pat = "\\bcat\\b", .flags = 0, .text = "concatenate cat catalog _cat cat!", .start = 13 },
        .{ .pat = "\\Bcat\\B", .flags = 0, .text = "cat catalog concatenate", .start = 0 },
    };

    for (cases) |tc| {
        try assertSingleParity(allocator, &arena, tc.pat, tc.flags, tc.text, tc.start);
    }
}

test "std:regex greedy and lazy quantifiers differential parity" {
    const allocator = testing.allocator;
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const cases = [_]struct {
        pat: []const u8,
        flags: u8,
        text: []const u8,
        start: u64,
    }{
        .{ .pat = "a*b+c?", .flags = 0, .text = "b aaabbbc a abcc", .start = 2 },
        .{ .pat = "x{3}", .flags = 0, .text = "xx xxx xxxx xxxxxxx", .start = 3 },
        .{ .pat = "x{2,}", .flags = 0, .text = "x xx xxxxxx", .start = 2 },
        .{ .pat = "x{2,4}", .flags = 0, .text = "x xx xxx xxxx xxxxx", .start = 5 },
        .{ .pat = "a+?b", .flags = 0, .text = "aaabaab", .start = 1 },
        .{ .pat = "a*?b", .flags = 0, .text = "baaab", .start = 1 },
        .{ .pat = "a??b", .flags = 0, .text = "ab b aab", .start = 1 },
        .{ .pat = "[a-z]+?:", .flags = 0, .text = "foo:bar:baz:", .start = 4 },
    };

    for (cases) |tc| {
        try assertSingleParity(allocator, &arena, tc.pat, tc.flags, tc.text, tc.start);
    }
}

test "std:regex engineKind and setEngineKind routing checks" {
    const allocator = testing.allocator;
    var arena = Arena.init(allocator);

    defer arena.deinit();
    // Literal
    {
        _ = arena.reset(.retain_capacity);

        const r = try runZx(&arena, .{ .op = "engineKind", .pattern = "coordinates" });

        try testing.expectEqual(EngineCode.literal, r.engine);
    }

    // DenseDfa
    {
        _ = arena.reset(.retain_capacity);
        const r = try runZx(&arena, .{ .op = "engineKind", .pattern = "[0-9]{4}-[0-9]{2}-[0-9]{2}" });

        try testing.expectEqual(EngineCode.dense_dfa, r.engine);
    }

    // LimEx64: DFA > 2048 states, NFA positions <= 64
    {
        _ = arena.reset(.retain_capacity);

        const r = try runZx(&arena, .{ .op = "engineKind", .pattern = "[01]*1[01]{11}" });

        try testing.expectEqual(EngineCode.limex64, r.engine);
        try assertSingleParity(allocator, &arena, "[01]*1[01]{11}", 0, "0000000100000000000", 0);
    }

    // LimEx128: DFA > 2048 states, NFA positions in 65..128
    {
        _ = arena.reset(.retain_capacity);

        const r = try runZx(&arena, .{ .op = "engineKind", .pattern = "[01]*1[01]{64}" });

        try testing.expectEqual(EngineCode.limex128, r.engine);

        const hay = "0001" ++ "0000000000000000000000000000000000000000000000000000000000000000" ++ "x";

        try assertSingleParity(allocator, &arena, "[01]*1[01]{64}", 0, hay, 0);
    }

    // ThompsonNfa: anchored or lazy
    {
        _ = arena.reset(.retain_capacity);

        const r_anc = try runZx(&arena, .{ .op = "engineKind", .pattern = "^abc$" });

        try testing.expectEqual(EngineCode.thompson_nfa, r_anc.engine);

        _ = arena.reset(.retain_capacity);

        const r_lazy = try runZx(&arena, .{ .op = "engineKind", .pattern = "a+?b" });

        try testing.expectEqual(EngineCode.thompson_nfa, r_lazy.engine);
    }

    // Empty pattern engine code
    {
        _ = arena.reset(.retain_capacity);

        const r_empty = try runZx(&arena, .{ .op = "engineKind", .pattern = "" });

        try testing.expect(
            r_empty.engine == EngineCode.literal or
                r_empty.engine == EngineCode.dense_dfa or
                r_empty.engine == EngineCode.empty,
        );
    }

    // RegexSet: Teddy8
    {
        const pats = [_][]const u8{ "ERROR", "FATAL", "CRITICAL", "PANIC", "TIMEOUT", "REFUSED", "CORRUPT", "OVERFLOW" };
        _ = arena.reset(.retain_capacity);

        const r = try runZx(&arena, .{ .op = "setEngineKind", .patterns = &pats });

        try testing.expect(r.engine == EngineCode.teddy8 or r.engine == EngineCode.literal);
    }

    // RegexSet: LimEx64
    {
        const pats = [_][]const u8{ "[0-9]{4}-[0-9]{2}-[0-9]{2}", "warn:[0-9]+" };
        _ = arena.reset(.retain_capacity);

        const r = try runZx(&arena, .{ .op = "setEngineKind", .patterns = &pats });

        try testing.expectEqual(EngineCode.limex64, r.engine);
    }

    // RegexSet: LimEx128
    {
        const pats = [_][]const u8{
            "alpha_[a-z]{4}_[0-9]{4}",
            "bravo_[a-z]{4}_[0-9]{4}",
            "charlie_[a-z]{4}_[0-9]{4}",
            "delta_[a-z]{4}_[0-9]{4}",
            "echo_[a-z]{4}_[0-9]{4}",
            "foxtrot_[a-z]{4}_[0-9]{4}",
            "golf_[a-z]{4}_[0-9]{4}",
            "hotel_[a-z]{4}_[0-9]{4}",
        };

        _ = arena.reset(.retain_capacity);

        const r = try runZx(&arena, .{ .op = "setEngineKind", .patterns = &pats });

        try testing.expectEqual(EngineCode.limex128, r.engine);
    }

    // RegexSet: ThompsonNfa (anchored)
    {
        const pats = [_][]const u8{ "^foo", "bar$" };
        _ = arena.reset(.retain_capacity);

        const r = try runZx(&arena, .{ .op = "setEngineKind", .patterns = &pats });

        try testing.expectEqual(EngineCode.thompson_nfa, r.engine);
    }
}

test "std:regex multi-pattern sets: 1, 2..8 (Teddy8), >8 patterns, dedup, and case-insensitive" {
    const allocator = testing.allocator;
    var arena = Arena.init(allocator);

    defer arena.deinit();
    // 1 pattern
    {
        const pats = [_][]const u8{"ERROR"};

        try assertSetParity(allocator, &arena, &pats, 0, "INFO ok\nERROR disk\nERROR net\n");
        try assertSetParity(allocator, &arena, &pats, 0, "INFO ok\nWARN ok\n");
    }

    // 8 patterns (Teddy8)
    {
        const pats8 = [_][]const u8{ "ERROR", "FATAL", "CRITICAL", "PANIC", "TIMEOUT", "REFUSED", "CORRUPT", "OVERFLOW" };

        try assertSetParity(allocator, &arena, &pats8, 0, "ok INFO\nFATAL: disk\nTIMEOUT waiting\nCORRUPT block\nPANIC!\n");
        try assertSetParity(allocator, &arena, &pats8, 1, "error lower\nFatal mixed\noverflow!\n");
    }

    // 16 patterns (>8 literals: multi-bank Teddy)
    {
        const pats16 = [_][]const u8{
            "A",       "BC",      "DEF",     "GHIJ",
            "KLMNO",   "PQRSTU",  "VWXYZ12", "alpha01",
            "beta_02", "gamma03", "delta04", "epsil05",
            "zeta_06", "theta07", "omega08", "sigma09",
        };

        try assertSetParity(allocator, &arena, &pats16, 0, "xx A yy BC zz DEF ww GHIJ .. alpha01 .. sigma09!");
    }

    // >64 patterns (fallback to LimEx / ThompsonNfa)
    {
        var pats70_storage: [70][8]u8 = undefined;
        var pats70: [70][]const u8 = undefined;

        for (0..70) |i| {
            const s = std.fmt.bufPrint(&pats70_storage[i], "kw_{d:0>3}", .{i}) catch unreachable;
            pats70[i] = s;
        }

        try assertSetParity(allocator, &arena, &pats70, 0, "prefix kw_000 mid kw_033 tail kw_069 end");
    }

    // Identical literal dedup & case-insensitive
    {
        const dedup_pats = [_][]const u8{ "ERROR", "ERROR", "WARN", "ERROR" };

        try assertSetParity(allocator, &arena, &dedup_pats, 0, "WARN 1 ERROR 2");
        try assertSetParity(allocator, &arena, &dedup_pats, 1, "warn 1 error 2");
    }

    // Mixed regex set (LimEx64 & LimEx128 & anchored ThompsonNfa)
    {
        const mixed = [_][]const u8{
            "[0-9]{4}-[0-9]{2}-[0-9]{2}",
            "(?:GET|POST) /[a-z]+",
            "warn:[0-9]+",
        };

        try assertSetParity(allocator, &arena, &mixed, 0, "2026-06-15 POST /login warn:42");

        const anchored = [_][]const u8{ "^start", "end$", "\\bword\\b" };

        try assertSetParity(allocator, &arena, &anchored, 0, "start middle word end");
        try assertSetParity(allocator, &arena, &anchored, 0, "nope word nope");
    }
}

test "std:regex streaming consistency across chunk sizes 1, 3, 7, 64, 4096 vs one-shot scanSet" {
    const allocator = testing.allocator;
    var arena = Arena.init(allocator);

    defer arena.deinit();

    var buf: std.ArrayList(u8) = .empty;

    defer buf.deinit(allocator);

    // Build > 8 KiB deterministic corpus so 4096-byte chunks also cross multiple seams
    try buf.appendSlice(allocator, ".ERROR.........2026-07-19___GET /api/v1/users HTTP/1.1.....CRITICAL\n");

    for (0..220) |i| {
        try buf.appendSlice(allocator, "line_padding_prefix_");

        switch (i % 5) {
            0 => try buf.appendSlice(allocator, "TIMEOUT_in_worker"),
            1 => try buf.appendSlice(allocator, "2026-11-23"),
            2 => try buf.appendSlice(allocator, "POST /auth/token HTTP/1.0"),
            3 => try buf.appendSlice(allocator, "OVERFLOW_ring_buf"),
            else => try buf.appendSlice(allocator, "normal_heartbeat_ok"),
        }

        try buf.appendSlice(allocator, "_tail\n");
    }

    const chunk_sizes = [_]u64{ 1, 3, 7, 64, 4096 };
    const teddy_pats = [_][]const u8{ "ERROR", "FATAL", "CRITICAL", "PANIC", "TIMEOUT", "REFUSED", "CORRUPT", "OVERFLOW" };

    try assertStreamParity(allocator, &arena, &teddy_pats, 0, buf.items, &chunk_sizes);

    const mixed_pats = [_][]const u8{
        "[0-9]{4}-[0-9]{2}-[0-9]{2}",
        "(?:GET|POST) /[a-z0-9/_-]+ HTTP/1\\.[01]",
        "ERROR|CRITICAL|TIMEOUT|OVERFLOW",
    };

    try assertStreamParity(allocator, &arena, &mixed_pats, 0, buf.items, &chunk_sizes);

    const anchored_pats = [_][]const u8{ "^\\.ERROR", "tail$", "\\bTIMEOUT_in_worker\\b" };

    try assertStreamParity(allocator, &arena, &anchored_pats, 0, buf.items, &chunk_sizes);
}

test "std:regex anti-ReDoS linear-time behavior on pathological patterns" {
    const allocator = testing.allocator;
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const short_evil = "aaaaaaaaaaaaaaaaaaaa!"; // 20 'a' + '!'
    const long_evil = try allocator.alloc(u8, 4096);

    defer allocator.free(long_evil);
    @memset(long_evil[0..4095], 'a');

    long_evil[4095] = '!';

    const cases = [_]struct {
        pat: []const u8,
        hay: []const u8,
    }{
        .{ .pat = "^(a+)+$", .hay = short_evil },
        .{ .pat = "(a|aa)+b", .hay = short_evil },
        .{ .pat = "^(a+)+$", .hay = long_evil },
        .{ .pat = "(a|aa)+b", .hay = long_evil },
    };

    for (cases) |tc| {
        var z_re = try regex.Regex.compile(allocator, tc.pat, .{});

        defer z_re.deinit();

        try testing.expect(!z_re.isMatch(tc.hay));

        _ = arena.reset(.retain_capacity);

        const r = try runZx(&arena, .{ .op = "isMatch", .pattern = tc.pat, .text = tc.hay });

        try testing.expect(!r.matched);

        _ = arena.reset(.retain_capacity);

        const f = try runZx(&arena, .{ .op = "find", .pattern = tc.pat, .text = tc.hay });

        try testing.expect(!f.found);
    }
}

test "std:regex negative syntax and validation errors without leaks" {
    const allocator = testing.allocator;
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const err_cases = [_]struct {
        pat: []const u8,
        err: anyerror,
    }{
        .{ .pat = "(abc", .err = error.UnclosedGroup },
        .{ .pat = "[abc", .err = error.UnclosedClass },
        .{ .pat = "abc)", .err = error.SyntaxError },
        .{ .pat = "\\xZZ", .err = error.InvalidEscape },
        .{ .pat = "\\", .err = error.InvalidEscape },
        .{ .pat = "\\q", .err = error.InvalidEscape },
        .{ .pat = "a{5,2}", .err = error.InvalidQuantifier },
        .{ .pat = "*", .err = error.InvalidQuantifier },
        .{ .pat = "?", .err = error.InvalidQuantifier },
        .{ .pat = "+", .err = error.InvalidQuantifier },
        .{ .pat = "a{1001}", .err = error.PatternTooLarge },
    };

    for (err_cases) |tc| {
        _ = arena.reset(.retain_capacity);

        try testing.expectError(tc.err, runZx(&arena, .{ .op = "isMatch", .pattern = tc.pat, .text = "abc" }));
    }

    _ = arena.reset(.retain_capacity);

    try testing.expectError(error.EmptyPatternSet, runZx(&arena, .{
        .op = "isMatchAny",
        .patterns = &.{},
        .text = "abc",
    }));

    const bad_set = [_][]const u8{ "ok", "(unclosed" };

    _ = arena.reset(.retain_capacity);

    try testing.expectError(error.UnclosedGroup, runZx(&arena, .{
        .op = "scanSet",
        .patterns = &bad_set,
        .text = "ok",
    }));
}

fn checkRegexAllocations(allocator: std.mem.Allocator) !void {
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const hay = "2026-12-19 ERROR POST /v1/login alice@zray.io 10.0.1.2";

    const r1 = try runZx(&arena, .{
        .op = "findAll",
        .pattern = "[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\\.[a-zA-Z]{2,}",
        .text = hay,
    });

    try testing.expectEqual(@as(usize, 1), r1.match_starts.len);

    const pats = [_][]const u8{ "ERROR", "WARN", "[0-9]{4}-[0-9]{2}-[0-9]{2}" };

    const r2 = try runZx(&arena, .{
        .op = "streamScan",
        .patterns = &pats,
        .text = hay,
        .chunk_size = 7,
    });

    try testing.expectEqual(@as(usize, 2), r2.set_pat_ids.len);
}

test "std:regex OOM allocation failure zero-leak check" {
    try allocation_testing.checkAllAllocationFailures(testing.allocator, checkRegexAllocations, .{});
}

fn regexSearch(arena: *Arena) !void {
    var spec = CaseSpec{ .op = "isMatch", .pattern = "ab+c", .text = "xabbcy" };
    const match = try allocation_testing.expectZeroCopies(program, runZx, .{ arena, spec });

    try testing.expect(match.matched);

    spec.op = "find";

    try testing.expect((try runZx(arena, spec)).found);
}

test "regex isMatch avoids copies and both searches reuse the warm arena" {
    try allocation_testing.expectWarmArena(regexSearch);
}
