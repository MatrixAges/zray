const std = @import("std");
const zsimd = @import("zsimd");
const regex = zsimd.regex;

fn expectCompileFails(allocator: std.mem.Allocator, pattern: []const u8, flags: regex.Flags) !void {
    if (regex.Regex.compile(allocator, pattern, flags)) |compiled| {
        var re = compiled;

        re.deinit();

        return error.TestUnexpectedResult;
    } else |_| {}
}

fn collectStreamMatches(
    allocator: std.mem.Allocator,
    set: *const regex.RegexSet,
    input: []const u8,
    chunk_size: usize,
) ![]regex.SetMatch {
    var results: std.ArrayList(regex.SetMatch) = .empty;

    errdefer results.deinit(allocator);

    var scratch: [1024]regex.SetMatch = undefined;
    var state = set.initStream();
    var offset: usize = 0;

    while (offset < input.len) {
        const end = @min(offset + chunk_size, input.len);
        const chunk = input[offset..end];
        const count = set.scanStream(&state, chunk, &scratch);

        try std.testing.expect(count <= scratch.len);
        try results.appendSlice(allocator, scratch[0..count]);

        offset = end;
    }

    const tail_count = set.finishStream(&state, &scratch);

    try std.testing.expect(tail_count <= scratch.len);
    try results.appendSlice(allocator, scratch[0..tail_count]);

    return try results.toOwnedSlice(allocator);
}

test "Regex exact literal matching, missing needles, findAt, findAll, countMatches" {
    const alloc = std.testing.allocator;

    {
        var re = try regex.Regex.compile(alloc, "HTTP/1.1 503", .{});

        defer re.deinit();

        const hay = "2026-05-01 GET /a HTTP/1.1 200 ok\n2026-05-01 DELETE /b HTTP/1.1 503 fail\n2026-05-01 GET /c HTTP/1.1 503 retry";

        try std.testing.expect(re.isMatch(hay));
        try std.testing.expect(!re.isMatch("2026-05-01 GET /a HTTP/1.1 200 ok"));
        try std.testing.expect(!re.isMatch(""));

        const m1 = re.find(hay) orelse return error.TestUnexpectedResult;

        try std.testing.expectEqualStrings("HTTP/1.1 503", hay[m1.start..m1.end]);

        const m2 = re.findAt(hay, m1.end) orelse return error.TestUnexpectedResult;

        try std.testing.expect(m2.start > m1.end);
        try std.testing.expectEqualStrings("HTTP/1.1 503", hay[m2.start..m2.end]);
        try std.testing.expectEqual(@as(?regex.Match, null), re.findAt(hay, m2.end));
        try std.testing.expectEqual(@as(usize, 2), re.countMatches(hay));

        var matches: [8]regex.Match = undefined;
        const n = re.findAll(hay, &matches);

        try std.testing.expectEqual(@as(usize, 2), n);
        try std.testing.expectEqual(m1, matches[0]);
        try std.testing.expectEqual(m2, matches[1]);

        var small: [1]regex.Match = undefined;
        const n_small = re.findAll(hay, &small);

        try std.testing.expectEqual(@as(usize, 1), n_small);
        try std.testing.expectEqual(m1, small[0]);
    }

    // Long needle (> 64 bytes) to exercise SIMD literal prefilter & missing needles
    {
        const long_pat = "matrix_ages_zray_simd_regex_long_literal_needle_with_more_than_64_bytes_0123456789";
        var re = try regex.Regex.compile(alloc, long_pat, .{});

        defer re.deinit();

        const hay = "prefix_padding_0123456789abcdef_" ++ long_pat ++ "_suffix_padding_xyz";

        try std.testing.expect(re.isMatch(hay));

        const m = re.find(hay) orelse return error.TestUnexpectedResult;

        try std.testing.expectEqualStrings(long_pat, hay[m.start..m.end]);

        const miss_hay = "prefix_padding_0123456789abcdef_matrix_ages_zray_simd_regex_long_literal_needle_with_more_than_64_bytes_0123456788_suffix";

        try std.testing.expect(!re.isMatch(miss_hay));
        try std.testing.expectEqual(@as(?regex.Match, null), re.find(miss_hay));
        try std.testing.expectEqual(@as(usize, 0), re.countMatches(miss_hay));
    }

    // Empty pattern matches at offset 0 and steps through empty spans cleanly
    {
        var re = try regex.Regex.compile(alloc, "", .{});

        defer re.deinit();

        try std.testing.expect(re.isMatch(""));
        try std.testing.expect(re.isMatch("abc"));

        const m = re.find("abc") orelse return error.TestUnexpectedResult;

        try std.testing.expectEqual(@as(usize, 0), m.start);
        try std.testing.expectEqual(@as(usize, 0), m.end);
        try std.testing.expectEqual(@as(usize, 4), re.countMatches("abc"));
    }

    // EngineKind getter returns a valid EngineKind enum
    {
        var re = try regex.Regex.compile(alloc, "coordinates", .{});

        defer re.deinit();

        const kind = re.engineKind();

        try std.testing.expect(
            kind == .literal or
                kind == .dense_dfa or
                kind == .limex64 or
                kind == .limex128 or
                kind == .thompson_nfa,
        );
    }
}

test "Regex escapes, hex literals, and escaped metacharacters" {
    const alloc = std.testing.allocator;

    const cases = [_]struct {
        pat: []const u8,
        yes: []const u8,
        no: []const u8,
    }{
        .{ .pat = "\\d+", .yes = "abc123def", .no = "abcdef" },
        .{ .pat = "^\\D+$", .yes = "abc_!@#", .no = "abc1def" },
        .{ .pat = "^\\w+$", .yes = "Az_09", .no = "a-b" },
        .{ .pat = "\\W+", .yes = "abc-+-xyz", .no = "abc_123" },
        .{ .pat = "a\\sb", .yes = "a\tb", .no = "ab" },
        .{ .pat = "^\\S+$", .yes = "token_!1", .no = "a b" },
        .{ .pat = "a\\nb\\tc\\rd", .yes = "a\nb\tc\rd", .no = "abcd" },
        .{ .pat = "\\x41\\x42\\x43", .yes = "zzABCyy", .no = "zzabcyy" },
        .{ .pat = "\\.\\+\\*\\(\\)\\\\", .yes = "x.+*()\\y", .no = "x.+*()y" },
    };

    for (cases) |tc| {
        var re = try regex.Regex.compile(alloc, tc.pat, .{});

        defer re.deinit();

        try std.testing.expect(re.isMatch(tc.yes));
        try std.testing.expect(!re.isMatch(tc.no));
    }
}

test "Regex character classes, negated classes, leading ]/-, and dot_all" {
    const alloc = std.testing.allocator;

    {
        var re = try regex.Regex.compile(alloc, "^[a-z0-9_]+$", .{});

        defer re.deinit();

        try std.testing.expect(re.isMatch("var_42_ok"));
        try std.testing.expect(!re.isMatch("Var_42"));
        try std.testing.expect(!re.isMatch("var-42"));
    }

    {
        var re = try regex.Regex.compile(alloc, "^[^0-9]+$", .{});

        defer re.deinit();

        try std.testing.expect(re.isMatch("hello world!"));
        try std.testing.expect(!re.isMatch("hello7world"));
    }

    // Leading ']' and '-' inside classes
    {
        var re_rbracket = try regex.Regex.compile(alloc, "^[]a]+$", .{});

        defer re_rbracket.deinit();

        try std.testing.expect(re_rbracket.isMatch("]a]]a"));
        try std.testing.expect(!re_rbracket.isMatch("[a]"));

        var re_neg_rbracket = try regex.Regex.compile(alloc, "^[^]a]+$", .{});

        defer re_neg_rbracket.deinit();

        try std.testing.expect(re_neg_rbracket.isMatch("bcdef"));
        try std.testing.expect(!re_neg_rbracket.isMatch("bc]ef"));
        try std.testing.expect(!re_neg_rbracket.isMatch("bcaef"));

        var re_lead_dash = try regex.Regex.compile(alloc, "^[-a]+$", .{});

        defer re_lead_dash.deinit();

        try std.testing.expect(re_lead_dash.isMatch("-a--a"));
        try std.testing.expect(!re_lead_dash.isMatch("b"));

        var re_trail_dash = try regex.Regex.compile(alloc, "^[a-]+$", .{});

        defer re_trail_dash.deinit();

        try std.testing.expect(re_trail_dash.isMatch("a-a-"));
        try std.testing.expect(!re_trail_dash.isMatch("b"));
    }

    // dot_all = false vs dot_all = true
    {
        var re_no_dot_all = try regex.Regex.compile(alloc, "a.b", .{ .dot_all = false });

        defer re_no_dot_all.deinit();

        try std.testing.expect(re_no_dot_all.isMatch("axb"));
        try std.testing.expect(!re_no_dot_all.isMatch("a\nb"));

        var re_dot_all = try regex.Regex.compile(alloc, "a.b", .{ .dot_all = true });

        defer re_dot_all.deinit();

        try std.testing.expect(re_dot_all.isMatch("axb"));
        try std.testing.expect(re_dot_all.isMatch("a\nb"));
    }
}

test "Regex quantifiers, groups, and alternations" {
    const alloc = std.testing.allocator;

    {
        var re = try regex.Regex.compile(alloc, "^a*b+c?$", .{});

        defer re.deinit();

        try std.testing.expect(re.isMatch("b"));
        try std.testing.expect(re.isMatch("aaabbbc"));
        try std.testing.expect(!re.isMatch("a"));
        try std.testing.expect(!re.isMatch("abcc"));
    }

    // Bounded quantifiers {3}, {2,}, {2,4}
    {
        var re_exact = try regex.Regex.compile(alloc, "^x{3}$", .{});

        defer re_exact.deinit();

        try std.testing.expect(!re_exact.isMatch("xx"));
        try std.testing.expect(re_exact.isMatch("xxx"));
        try std.testing.expect(!re_exact.isMatch("xxxx"));

        var re_min = try regex.Regex.compile(alloc, "^x{2,}$", .{});

        defer re_min.deinit();

        try std.testing.expect(!re_min.isMatch("x"));
        try std.testing.expect(re_min.isMatch("xx"));
        try std.testing.expect(re_min.isMatch("xxxxxx"));

        var re_range = try regex.Regex.compile(alloc, "^x{2,4}$", .{});

        defer re_range.deinit();

        try std.testing.expect(!re_range.isMatch("x"));
        try std.testing.expect(re_range.isMatch("xx"));
        try std.testing.expect(re_range.isMatch("xxx"));
        try std.testing.expect(re_range.isMatch("xxxx"));
        try std.testing.expect(!re_range.isMatch("xxxxx"));
    }
    // Groups (...) and (?:...) with alternations
    {
        var re = try regex.Regex.compile(alloc, "^(foo|bar|baz)(?:_[0-9]{2})+$", .{});

        defer re.deinit();

        try std.testing.expect(re.isMatch("foo_12"));
        try std.testing.expect(re.isMatch("bar_01_99"));
        try std.testing.expect(re.isMatch("baz_42"));
        try std.testing.expect(!re.isMatch("qux_12"));
        try std.testing.expect(!re.isMatch("foo_1"));
    }
}

test "Regex case_insensitive, inline (?i), multiline anchors, \\A/\\z, and word boundaries" {
    const alloc = std.testing.allocator;
    // Flags{ .case_insensitive = true }
    {
        var re = try regex.Regex.compile(alloc, "select\\s+[a-z_]+", .{ .case_insensitive = true });

        defer re.deinit();

        try std.testing.expect(re.isMatch("SELECT user_name FROM accounts"));
        try std.testing.expect(re.isMatch("SeLeCt Audit_Log"));
        try std.testing.expect(!re.isMatch("insert into audit_log"));
    }

    // Inline (?i)
    {
        var re = try regex.Regex.compile(alloc, "(?i)(?:select|insert|update|delete)\\s+[a-z_]+", .{});

        defer re.deinit();

        try std.testing.expect(re.isMatch("SELECT user_name"));
        try std.testing.expect(re.isMatch("insert into"));
        try std.testing.expect(re.isMatch("Update session_state"));
        try std.testing.expect(re.isMatch("DELETE stale_cache"));
        try std.testing.expect(!re.isMatch("SELECT 123"));
    }

    // multiline ^/$ vs \A/\z
    {
        const multi_text = "first\nsecond\nthird";
        var re_line = try regex.Regex.compile(alloc, "^second$", .{ .multiline = true });

        defer re_line.deinit();

        const m_line = re_line.find(multi_text) orelse return error.TestUnexpectedResult;

        try std.testing.expectEqualStrings("second", multi_text[m_line.start..m_line.end]);

        var re_single = try regex.Regex.compile(alloc, "^second$", .{ .multiline = false });

        defer re_single.deinit();

        try std.testing.expect(!re_single.isMatch(multi_text));

        var re_az = try regex.Regex.compile(alloc, "\\Afirst\\nsecond\\nthird\\z", .{ .multiline = true });

        defer re_az.deinit();

        try std.testing.expect(re_az.isMatch(multi_text));

        var re_az_fail = try regex.Regex.compile(alloc, "\\Asecond\\z", .{ .multiline = true });

        defer re_az_fail.deinit();

        try std.testing.expect(!re_az_fail.isMatch(multi_text));
    }

    // Word boundaries \b and \B
    {
        var re_b = try regex.Regex.compile(alloc, "\\bcat\\b", .{});

        defer re_b.deinit();

        const text = "concatenate cat catalog _cat cat!";
        var matches: [8]regex.Match = undefined;
        const n = re_b.findAll(text, &matches);

        try std.testing.expectEqual(@as(usize, 2), n);
        try std.testing.expectEqual(@as(usize, 12), matches[0].start);
        try std.testing.expectEqual(@as(usize, 15), matches[0].end);
        try std.testing.expectEqual(@as(usize, 29), matches[1].start);
        try std.testing.expectEqual(@as(usize, 32), matches[1].end);

        var re_nb = try regex.Regex.compile(alloc, "\\Bcat\\B", .{});

        defer re_nb.deinit();

        const m_nb = re_nb.find("cat catalog concatenate") orelse return error.TestUnexpectedResult;

        try std.testing.expectEqual(@as(usize, 15), m_nb.start);
        try std.testing.expectEqual(@as(usize, 18), m_nb.end);
    }
}

test "Regex non-overlapping leftmost-first findAll spans" {
    const alloc = std.testing.allocator;

    {
        var re = try regex.Regex.compile(alloc, "ab|abc|a", .{});

        defer re.deinit();

        const hay = "abcab";
        var matches: [8]regex.Match = undefined;
        const n = re.findAll(hay, &matches);

        // Unanchored DFA uses leftmost-longest semantics: "abc" (0..3), then "ab" (3..5)
        try std.testing.expectEqual(@as(usize, 2), n);
        try std.testing.expectEqual(@as(usize, 0), matches[0].start);
        try std.testing.expectEqual(@as(usize, 3), matches[0].end);
        try std.testing.expectEqual(@as(usize, 3), matches[1].start);
        try std.testing.expectEqual(@as(usize, 5), matches[1].end);
    }

    {
        var re_lazy = try regex.Regex.compile(alloc, "a+?b", .{});

        defer re_lazy.deinit();

        const m = re_lazy.find("aaabaab") orelse return error.TestUnexpectedResult;

        try std.testing.expectEqual(@as(usize, 0), m.start);
        try std.testing.expectEqual(@as(usize, 4), m.end);
    }

    {
        var re = try regex.Regex.compile(alloc, "[0-9]{4}-[0-9]{2}-[0-9]{2}", .{});

        defer re.deinit();

        const hay = "2026-01-01..2026-02-14..2026-12-28";
        var matches: [8]regex.Match = undefined;
        const n = re.findAll(hay, &matches);

        try std.testing.expectEqual(@as(usize, 3), n);
        try std.testing.expectEqualStrings("2026-01-01", hay[matches[0].start..matches[0].end]);
        try std.testing.expectEqualStrings("2026-02-14", hay[matches[1].start..matches[1].end]);
        try std.testing.expectEqualStrings("2026-12-28", hay[matches[2].start..matches[2].end]);
    }
}

test "RegexSet Teddy8 multi-literal (8 & 16 literals, 1B/2B/3B prefixes) and LimEx/LimEx128" {
    const alloc = std.testing.allocator;

    // 8 literals (Teddy8)
    {
        const pats = [_][]const u8{
            "ERROR",
            "FATAL",
            "CRITICAL",
            "PANIC",
            "TIMEOUT",
            "REFUSED",
            "CORRUPT",
            "OVERFLOW",
        };

        var set = try regex.RegexSet.compile(alloc, &pats, .{});

        defer set.deinit();

        const hay = "ok INFO line\nFATAL: disk\nTIMEOUT waiting\nCORRUPT block\n";

        try std.testing.expect(set.isMatchAny(hay));
        try std.testing.expect(!set.isMatchAny("all good INFO DEBUG WARN"));

        var out: [16]regex.SetMatch = undefined;
        const n = set.scanBlock(hay, &out);

        try std.testing.expectEqual(@as(usize, 3), n);
        try std.testing.expectEqual(@as(u32, 1), out[0].pattern_id);
        try std.testing.expectEqualStrings("FATAL", hay[out[0].end - 5 .. out[0].end]);
        try std.testing.expectEqual(@as(u32, 4), out[1].pattern_id);
        try std.testing.expectEqualStrings("TIMEOUT", hay[out[1].end - 7 .. out[1].end]);
        try std.testing.expectEqual(@as(u32, 6), out[2].pattern_id);
        try std.testing.expectEqualStrings("CORRUPT", hay[out[2].end - 7 .. out[2].end]);
    }

    // 16 literals with 1B, 2B, and 3B+ prefixes
    {
        const pats16 = [_][]const u8{
            "A",
            "BC",
            "DEF",
            "GHIJ",
            "KLMNO",
            "PQRSTU",
            "VWXYZ12",
            "alpha01",
            "beta_02",
            "gamma03",
            "delta04",
            "epsil05",
            "zeta_06",
            "theta07",
            "omega08",
            "sigma09",
        };

        var set = try regex.RegexSet.compile(alloc, &pats16, .{});

        defer set.deinit();

        const hay = "xx A yy BC zz DEF ww GHIJ .. alpha01 .. sigma09!";

        try std.testing.expect(set.isMatchAny(hay));

        var out: [32]regex.SetMatch = undefined;
        const n = set.scanBlock(hay, &out);

        try std.testing.expectEqual(@as(usize, 6), n);
        try std.testing.expectEqual(@as(u32, 0), out[0].pattern_id);
        try std.testing.expectEqual(@as(u32, 1), out[1].pattern_id);
        try std.testing.expectEqual(@as(u32, 2), out[2].pattern_id);
        try std.testing.expectEqual(@as(u32, 3), out[3].pattern_id);
        try std.testing.expectEqual(@as(u32, 7), out[4].pattern_id);
        try std.testing.expectEqual(@as(u32, 15), out[5].pattern_id);
    }
    // Mixed regex RegexSet (LimEx shift-mask <= 64 states)
    {
        const mixed = [_][]const u8{
            "[0-9]{4}-[0-9]{2}-[0-9]{2}",
            "(?:GET|POST) /[a-z]+",
            "warn:[0-9]+",
        };

        var set = try regex.RegexSet.compile(alloc, &mixed, .{});

        defer set.deinit();

        const hay = "2026-06-15 POST /login warn:42";

        try std.testing.expect(set.isMatchAny(hay));

        var out: [16]regex.SetMatch = undefined;
        const n = set.scanBlock(hay, &out);

        try std.testing.expect(n >= 3);
    }

    // Larger >64-state RegexSet (LimEx128)
    {
        const large_set = [_][]const u8{
            "alpha_[a-z]{4}_[0-9]{4}",
            "bravo_[a-z]{4}_[0-9]{4}",
            "charlie_[a-z]{4}_[0-9]{4}",
            "delta_[a-z]{4}_[0-9]{4}",
            "echo_[a-z]{4}_[0-9]{4}",
            "foxtrot_[a-z]{4}_[0-9]{4}",
            "golf_[a-z]{4}_[0-9]{4}",
            "hotel_[a-z]{4}_[0-9]{4}",
        };

        var set = try regex.RegexSet.compile(alloc, &large_set, .{});

        defer set.deinit();

        const hay = "noise bravo_test_1234 more_noise hotel_node_9876 end";

        try std.testing.expect(set.isMatchAny(hay));
        try std.testing.expect(!set.isMatchAny("noise bravo_test_123 more_noise"));

        var out: [16]regex.SetMatch = undefined;
        const n = set.scanBlock(hay, &out);

        try std.testing.expectEqual(@as(usize, 2), n);
        try std.testing.expectEqual(@as(u32, 1), out[0].pattern_id);
        try std.testing.expectEqual(@as(u32, 7), out[1].pattern_id);
    }
}

test "RegexSet streaming chunk invariance across seam boundaries" {
    const alloc = std.testing.allocator;
    // Build deterministic ~4 KiB buffer with matches intentionally crossing 1..65B boundaries
    var buf: std.ArrayList(u8) = .empty;

    defer buf.deinit(alloc);

    const filler = ".........";

    try buf.appendSlice(alloc, filler[0..1]);
    try buf.appendSlice(alloc, "ERROR"); // spans byte 1..6
    try buf.appendSlice(alloc, filler[0..9]);
    try buf.appendSlice(alloc, "2026-07-19"); // spans byte 15..25 (crosses 16B)
    try buf.appendSlice(alloc, "___");
    try buf.appendSlice(alloc, "GET /api/v1/users HTTP/1.1"); // crosses 32B & 64B
    try buf.appendSlice(alloc, filler[0..5]);
    try buf.appendSlice(alloc, "CRITICAL"); // crosses 64B/65B boundary
    try buf.appendSlice(alloc, "\n");

    for (0..64) |i| {
        try buf.appendSlice(alloc, "line_padding_prefix_");

        switch (i % 5) {
            0 => try buf.appendSlice(alloc, "TIMEOUT_in_worker"),
            1 => try buf.appendSlice(alloc, "2026-11-23"),
            2 => try buf.appendSlice(alloc, "POST /auth/token HTTP/1.0"),
            3 => try buf.appendSlice(alloc, "OVERFLOW_ring_buf"),
            else => try buf.appendSlice(alloc, "normal_heartbeat_ok"),
        }

        try buf.appendSlice(alloc, "_tail\n");
    }

    const input = buf.items;
    const chunk_sizes = [_]usize{ 1, 2, 3, 7, 15, 16, 17, 63, 64, 65, 512, input.len };
    // Case A: Multi-literal Teddy8 RegexSet
    {
        const pats = [_][]const u8{
            "ERROR",
            "FATAL",
            "CRITICAL",
            "PANIC",
            "TIMEOUT",
            "REFUSED",
            "CORRUPT",
            "OVERFLOW",
        };

        var set = try regex.RegexSet.compile(alloc, &pats, .{});

        defer set.deinit();

        const baseline = try collectStreamMatches(alloc, &set, input, input.len);

        defer alloc.free(baseline);

        try std.testing.expect(baseline.len > 20);

        for (chunk_sizes) |cs| {
            const actual = try collectStreamMatches(alloc, &set, input, cs);

            defer alloc.free(actual);

            try std.testing.expectEqualSlices(regex.SetMatch, baseline, actual);
        }
    }

    // Case B: Mixed regex LimEx RegexSet
    {
        const mixed = [_][]const u8{
            "[0-9]{4}-[0-9]{2}-[0-9]{2}",
            "(?:GET|POST) /[a-z0-9/_-]+ HTTP/1\\.[01]",
            "ERROR|CRITICAL|TIMEOUT|OVERFLOW",
        };

        var set = try regex.RegexSet.compile(alloc, &mixed, .{});

        defer set.deinit();

        const baseline = try collectStreamMatches(alloc, &set, input, input.len);

        defer alloc.free(baseline);

        try std.testing.expect(baseline.len > 20);

        for (chunk_sizes) |cs| {
            const actual = try collectStreamMatches(alloc, &set, input, cs);

            defer alloc.free(actual);

            try std.testing.expectEqualSlices(regex.SetMatch, baseline, actual);
        }
    }
}

test "Regex anti-ReDoS linear O(N) behavior on 10,000-byte pathological inputs" {
    const alloc = std.testing.allocator;
    const input_ac = try alloc.alloc(u8, 10_000);

    defer alloc.free(input_ac);
    @memset(input_ac[0..9999], 'a');

    input_ac[9999] = 'c';

    const input_ad = try alloc.alloc(u8, 10_000);

    defer alloc.free(input_ad);
    @memset(input_ad[0..9999], 'a');

    input_ad[9999] = 'd';

    const cases = [_]struct {
        pat: []const u8,
        hay: []const u8,
    }{
        .{ .pat = "(a+)+b", .hay = input_ac },
        .{ .pat = "(a|aa)+b", .hay = input_ac },
        .{ .pat = "(a+)*c", .hay = input_ad },
        .{ .pat = "([a-z]+)+[0-9]", .hay = input_ac },
    };

    for (cases) |tc| {
        var re = try regex.Regex.compile(alloc, tc.pat, .{});

        defer re.deinit();

        try std.testing.expect(!re.isMatch(tc.hay));
        try std.testing.expectEqual(@as(?regex.Match, null), re.find(tc.hay));
    }
}

test "Regex negative syntax error tests and zero memory leaks" {
    const alloc = std.testing.allocator;

    const bad_patterns = [_][]const u8{
        "[abc",
        "(abc",
        "*",
        "a{5,2}",
        "\\xZZ",
        "?",
        "+",
        "abc)",
        "\\",
    };

    for (bad_patterns) |pat| {
        try expectCompileFails(alloc, pat, .{});
    }

    try std.testing.expectError(
        regex.Error.EmptyPatternSet,
        regex.RegexSet.compile(alloc, &.{}, .{}),
    );
}
