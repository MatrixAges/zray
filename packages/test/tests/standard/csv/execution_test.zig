const std = @import("std");
const program = @import("program");
const zsimd = @import("zsimd");
const allocation_testing = @import("allocation_testing");
const csv = zsimd.csv;
const testing = std.testing;
const Arena = std.heap.ArenaAllocator;

fn runZx(
    arena: *Arena,
    op: []const u8,
    src: []const u8,
    opts: csv.Options,
    row: u64,
    field_idx: u64,
) !program.Output {
    const raw = try program.execute(arena, .{
        .op = op,
        .source = src,
        .delimiter = opts.delimiter,
        .quote = opts.quote,
        .strict_quotes = opts.strict_quotes,
        .row = row,
        .field_idx = field_idx,
    });

    return if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;
}

fn docRowCount(doc: anytype) usize {
    return if (doc.row_starts.len <= 1) 0 else doc.row_starts.len - 1;
}

fn docRowFields(doc: anytype, row_idx: usize) []const @TypeOf(doc.fields[0]) {
    return doc.fields[doc.row_starts[row_idx]..doc.row_starts[row_idx + 1]];
}

fn docFieldLen(ref: anytype) usize {
    return @intCast(ref.len_and_flag & csv.LEN_MASK);
}

fn docIsFieldUnescaped(ref: anytype) bool {
    return (ref.len_and_flag & csv.UNESCAPED_FLAG) != 0;
}

fn docFieldBytes(doc: anytype, src: []const u8, ref: anytype) []const u8 {
    if (docIsFieldUnescaped(ref)) {
        return doc.unescape_buf[ref.start .. ref.start + docFieldLen(ref)];
    }

    return src[ref.start .. ref.start + docFieldLen(ref)];
}

fn expectZeroCopy(doc: anytype, src: []const u8, ref: anytype) !void {
    try testing.expect(!docIsFieldUnescaped(ref));

    const slice = docFieldBytes(doc, src, ref);

    if (slice.len > 0) {
        const ptr = @intFromPtr(slice.ptr);
        const base = @intFromPtr(src.ptr);

        try testing.expect(ptr >= base and ptr + slice.len <= base + src.len);
    }
}

fn assertParity(allocator: std.mem.Allocator, src: []const u8, opts: csv.Options) !void {
    var arena = Arena.init(allocator);

    defer arena.deinit();

    var simd_idx: std.ArrayList(u32) = .empty;

    defer simd_idx.deinit(allocator);

    var scalar_idx: std.ArrayList(u32) = .empty;

    defer scalar_idx.deinit(allocator);

    const simd_idx_res = csv.indexCsvInto(allocator, src, opts, &simd_idx);
    const scalar_idx_res = csv.indexCsvScalarInto(allocator, src, opts, &scalar_idx);
    const zx_idx_res = runZx(&arena, "index", src, opts, 0, 0);

    if (scalar_idx_res) |s_sum| {
        const z_sum = try simd_idx_res;
        const zx_sum = try zx_idx_res;

        try testing.expectEqual(s_sum.count, z_sum.count);
        try testing.expectEqual(s_sum.row_count, z_sum.row_count);
        try testing.expectEqual(s_sum.has_quotes, z_sum.has_quotes);
        try testing.expectEqualSlices(u32, scalar_idx.items, simd_idx.items);
        try testing.expectEqual(@as(u64, s_sum.count), zx_sum.count);
        try testing.expectEqual(@as(u64, s_sum.row_count), zx_sum.row_count);
        try testing.expectEqual(s_sum.has_quotes, zx_sum.has_quotes);
        try testing.expectEqualSlices(u32, scalar_idx.items, zx_sum.indexes);
    } else |s_err| {
        if (simd_idx_res) |_| {
            return error.TestExpectedError;
        } else |z_err| {
            try testing.expectEqual(s_err, z_err);
        }

        if (zx_idx_res) |_| {
            return error.TestExpectedError;
        } else |zx_err| {
            try testing.expectEqual(s_err, zx_err);
        }
    }

    var scratch: std.ArrayList(u32) = .empty;

    defer scratch.deinit(allocator);

    var simd_doc: csv.CsvDocument = .{};

    defer simd_doc.deinit(allocator);

    var scalar_doc: csv.CsvDocument = .{};

    defer scalar_doc.deinit(allocator);

    _ = arena.reset(.retain_capacity);

    const simd_parse_res = csv.parseCsvInto(allocator, src, opts, &scratch, &simd_doc);
    const scalar_parse_res = csv.parseCsvScalarInto(allocator, src, opts, &scalar_doc);
    const zx_parse_res = runZx(&arena, "parse", src, opts, 0, 0);

    if (scalar_parse_res) |_| {
        try simd_parse_res;

        const zx_out = try zx_parse_res;

        try testing.expectEqual(scalar_doc.rowCount(), simd_doc.rowCount());
        try testing.expectEqual(scalar_doc.rowCount(), @as(usize, @intCast(zx_out.row_count)));
        try testing.expectEqual(scalar_doc.rowCount(), docRowCount(zx_out.doc));

        for (0..scalar_doc.rowCount()) |r| {
            const s_fields = scalar_doc.rowFields(r);
            const z_fields = simd_doc.rowFields(r);
            const zx_fields = docRowFields(zx_out.doc, r);

            try testing.expectEqual(s_fields.len, z_fields.len);
            try testing.expectEqual(s_fields.len, zx_fields.len);

            for (s_fields, z_fields, zx_fields) |s_ref, z_ref, zx_ref| {
                const exp_bytes = scalar_doc.fieldBytes(src, s_ref);

                try testing.expectEqualStrings(exp_bytes, simd_doc.fieldBytes(src, z_ref));
                try testing.expectEqualStrings(exp_bytes, docFieldBytes(zx_out.doc, src, zx_ref));
                try testing.expectEqual(z_ref.isUnescaped(), docIsFieldUnescaped(zx_ref));
                try testing.expectEqual(exp_bytes.len, docFieldLen(zx_ref));
            }
        }
    } else |s_err| {
        if (simd_parse_res) |_| {
            return error.TestExpectedError;
        } else |z_err| {
            try testing.expectEqual(s_err, z_err);
        }

        if (zx_parse_res) |_| {
            return error.TestExpectedError;
        } else |zx_err| {
            try testing.expectEqual(s_err, zx_err);
        }
    }
}

fn parseChecked(arena: *Arena, src: []const u8, opts: csv.Options) !program.Output {
    try assertParity(testing.allocator, src, opts);

    return runZx(arena, "parse", src, opts, 0, 0);
}

fn expectRow(doc: anytype, src: []const u8, row: usize, expected: []const []const u8) !void {
    const fields = docRowFields(doc, row);

    try testing.expectEqual(expected.len, fields.len);

    for (fields, expected) |ref, exp| {
        try testing.expectEqualStrings(exp, docFieldBytes(doc, src, ref));
    }
}

test "std:csv basic and rfc4180 empty, trailing comma, crlf, and lone cr cases" {
    var arena = Arena.init(testing.allocator);

    defer arena.deinit();

    const opts: csv.Options = .{};

    {
        const src = "";
        const out = try parseChecked(&arena, src, opts);

        try testing.expectEqual(@as(u64, 0), out.row_count);
        try testing.expectEqual(@as(usize, 0), docRowCount(out.doc));
    }

    {
        const src = "a";
        const out = try parseChecked(&arena, src, opts);

        try testing.expectEqual(@as(u64, 1), out.row_count);
        try expectRow(out.doc, src, 0, &.{"a"});
    }

    {
        const src = "a,b,";
        const out = try parseChecked(&arena, src, opts);

        try testing.expectEqual(@as(u64, 1), out.row_count);
        try expectRow(out.doc, src, 0, &.{ "a", "b", "" });
    }

    {
        const src = ",";
        const out = try parseChecked(&arena, src, opts);

        try testing.expectEqual(@as(u64, 1), out.row_count);
        try expectRow(out.doc, src, 0, &.{ "", "" });
    }

    {
        const src = "a,b\n";
        const out = try parseChecked(&arena, src, opts);

        try testing.expectEqual(@as(u64, 1), out.row_count);
        try expectRow(out.doc, src, 0, &.{ "a", "b" });
    }

    {
        const src = "a,b\r\nc,d\r\n";
        const out = try parseChecked(&arena, src, opts);

        try testing.expectEqual(@as(u64, 2), out.row_count);
        try expectRow(out.doc, src, 0, &.{ "a", "b" });
        try expectRow(out.doc, src, 1, &.{ "c", "d" });
    }

    {
        const src = "a,b\rc,d\r";
        const out = try parseChecked(&arena, src, opts);

        try testing.expectEqual(@as(u64, 2), out.row_count);
        try expectRow(out.doc, src, 0, &.{ "a", "b" });
        try expectRow(out.doc, src, 1, &.{ "c", "d" });
    }

    {
        const src = "\n\n";
        const out = try parseChecked(&arena, src, opts);

        try testing.expectEqual(@as(u64, 2), out.row_count);
        try expectRow(out.doc, src, 0, &.{""});
        try expectRow(out.doc, src, 1, &.{""});
    }

    {
        const src = "\r\n\r\n";
        const out = try parseChecked(&arena, src, opts);

        try testing.expectEqual(@as(u64, 2), out.row_count);
        try expectRow(out.doc, src, 0, &.{""});
        try expectRow(out.doc, src, 1, &.{""});
    }
}

test "std:csv quoted fields, escaped quotes, zero-copy check, and custom delimiters" {
    var arena = Arena.init(testing.allocator);

    defer arena.deinit();

    const opts: csv.Options = .{};

    {
        const src = "\"\",\"\"\"\"";
        const out = try parseChecked(&arena, src, opts);

        try testing.expectEqual(@as(u64, 1), out.row_count);
        try expectRow(out.doc, src, 0, &.{ "", "\"" });

        const fields = docRowFields(out.doc, 0);

        try expectZeroCopy(out.doc, src, fields[0]);
        try testing.expect(docIsFieldUnescaped(fields[1]));
    }

    {
        const src = "\"\"\"a,b\"\"\",\"he said \"\"hi\"\"\"";
        const out = try parseChecked(&arena, src, opts);

        try testing.expectEqual(@as(u64, 1), out.row_count);
        try expectRow(out.doc, src, 0, &.{ "\"a,b\"", "he said \"hi\"" });

        const fields = docRowFields(out.doc, 0);

        try testing.expect(docIsFieldUnescaped(fields[0]));
        try testing.expect(docIsFieldUnescaped(fields[1]));
    }

    {
        const src = "\"New York\",42.5,\"he said \"\"hi\"\"\"\n";
        const out = try parseChecked(&arena, src, opts);

        try testing.expectEqual(@as(u64, 1), out.row_count);
        try expectRow(out.doc, src, 0, &.{ "New York", "42.5", "he said \"hi\"" });

        const fields = docRowFields(out.doc, 0);

        try expectZeroCopy(out.doc, src, fields[0]);
        try expectZeroCopy(out.doc, src, fields[1]);
        try testing.expect(docIsFieldUnescaped(fields[2]));
    }

    {
        const src = "a,\"line1\nline2\",\"r1\r\nr2\"\nc,\"mid\rbreak\",d\n";
        const out = try parseChecked(&arena, src, opts);

        try testing.expectEqual(@as(u64, 2), out.row_count);
        try expectRow(out.doc, src, 0, &.{ "a", "line1\nline2", "r1\r\nr2" });
        try expectRow(out.doc, src, 1, &.{ "c", "mid\rbreak", "d" });

        for (0..docRowCount(out.doc)) |r| {
            for (docRowFields(out.doc, r)) |ref| {
                try expectZeroCopy(out.doc, src, ref);
            }
        }
    }

    for ([_]u8{ '\t', ';', '|' }) |delim| {
        const custom_opts: csv.Options = .{ .delimiter = delim };

        const src = switch (delim) {
            '\t' => "id\t\"city\tstate\"\t\"q \"\"x\"\"\"\n1\t\"a,b\"\tok\n",
            ';' => "id;\"city;state\";\"q \"\"x\"\"\"\n1;\"a,b\";ok\n",
            '|' => "id|\"city|state\"|\"q \"\"x\"\"\"\n1|\"a,b\"|ok\n",
            else => unreachable,
        };

        const out = try parseChecked(&arena, src, custom_opts);

        try testing.expectEqual(@as(u64, 2), out.row_count);
        try testing.expectEqual(@as(usize, 3), docRowFields(out.doc, 0).len);
        try testing.expectEqual(@as(usize, 3), docRowFields(out.doc, 1).len);
    }
}

test "std:csv error and strict_quotes parity including UnclosedQuote precedence" {
    const allocator = testing.allocator;
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const unclosed_cases = [_][]const u8{
        "\"abc",
        "a,\"b\"\"",
    };

    for (unclosed_cases) |src| {
        for ([_]bool{ false, true }) |strict| {
            const opts: csv.Options = .{ .strict_quotes = strict };

            try assertParity(allocator, src, opts);
            try testing.expectError(error.UnclosedQuote, runZx(&arena, "index", src, opts, 0, 0));
            try testing.expectError(error.UnclosedQuote, runZx(&arena, "parse", src, opts, 0, 0));
        }
    }

    var buf: std.ArrayList(u8) = .empty;

    defer buf.deinit(allocator);

    for ([_]usize{ 63, 64, 65 }) |quote_pos| {
        buf.clearRetainingCapacity();

        try buf.appendNTimes(allocator, 'a', quote_pos - 1);
        try buf.append(allocator, ',');
        try buf.append(allocator, '"');
        try buf.appendSlice(allocator, "unterminated_tail");

        for ([_]bool{ false, true }) |strict| {
            const opts: csv.Options = .{ .strict_quotes = strict };

            try assertParity(allocator, buf.items, opts);
            try testing.expectError(error.UnclosedQuote, runZx(&arena, "index", buf.items, opts, 0, 0));
            try testing.expectError(error.UnclosedQuote, runZx(&arena, "parse", buf.items, opts, 0, 0));
        }
    }

    const odd_quote_cases = [_][]const u8{
        "ab\"cd",
        "\"a\"b\"",
    };

    for (odd_quote_cases) |src| {
        try assertParity(allocator, src, .{ .strict_quotes = false });
        try assertParity(allocator, src, .{ .strict_quotes = true });

        try testing.expectError(
            error.UnclosedQuote,
            runZx(&arena, "index", src, .{ .strict_quotes = true }, 0, 0),
        );

        try testing.expectError(
            error.UnclosedQuote,
            runZx(&arena, "parse", src, .{ .strict_quotes = true }, 0, 0),
        );
    }

    const invalid_quote_cases = [_][]const u8{
        "ab\"cd\"ef",
        "\"ab\"cd",
        "\"a\"\"b\"c",
        "a,\"bad\"tail",
    };

    for (invalid_quote_cases) |src| {
        try assertParity(allocator, src, .{ .strict_quotes = false });
        try assertParity(allocator, src, .{ .strict_quotes = true });

        try testing.expectError(
            error.InvalidQuote,
            runZx(&arena, "parse", src, .{ .strict_quotes = true }, 0, 0),
        );

        try testing.expectError(
            error.InvalidQuote,
            runZx(&arena, "parse_quoted", src, .{ .strict_quotes = true }, 0, 0),
        );
    }

    const mixed_precedence_cases = [_][]const u8{
        "a,\"bad\"tail,\"unclosed",
        "ab\"cd\"ef,\"unclosed",
    };

    for (mixed_precedence_cases) |src| {
        try assertParity(allocator, src, .{ .strict_quotes = false });
        try assertParity(allocator, src, .{ .strict_quotes = true });

        try testing.expectError(
            error.UnclosedQuote,
            runZx(&arena, "parse", src, .{ .strict_quotes = true }, 0, 0),
        );
    }
}

test "std:csv 64-byte alignment boundary stress across 0..132 byte offsets" {
    const allocator = testing.allocator;
    const opts: csv.Options = .{};
    var buf: std.ArrayList(u8) = .empty;

    defer buf.deinit(allocator);

    const suffixes = [_][]const u8{
        ",\"hello,world\",tail\n",
        ",\"x\"\"y\",z\n",
        "\r\nb,c\r\n",
        "\rx,y\n",
        "\r\"x,y\",z\n",
        ",",
        ",\"q\r\nr\",s\n",
    };

    for (0..133) |pad| {
        for (suffixes) |suffix| {
            buf.clearRetainingCapacity();

            try buf.appendNTimes(allocator, 'a', pad);
            try buf.appendSlice(allocator, suffix);
            try assertParity(allocator, buf.items, opts);
        }
    }
}

test "std:csv deterministic PRNG fuzz parity (600 documents)" {
    const allocator = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x5eed_c570_0001_2026);
    const rand = prng.random();
    const quote_probs = [_]u8{ 0, 15, 50, 85 };
    const newlines = [_][]const u8{ "\n", "\r\n", "\r" };
    const utf8_tokens = [_][]const u8{ "中文", "café", "🚀", "αβγ", "日本語" };
    var doc_buf: std.ArrayList(u8) = .empty;

    defer doc_buf.deinit(allocator);

    for (0..600) |doc_idx| {
        doc_buf.clearRetainingCapacity();

        const target_len = rand.intRangeAtMost(usize, 0, 6144);
        const q_prob = quote_probs[doc_idx % quote_probs.len];
        const nl = newlines[(doc_idx / quote_probs.len) % newlines.len];

        while (doc_buf.items.len < target_len) {
            const cols = rand.intRangeAtMost(usize, 1, 10);

            for (0..cols) |col| {
                if (col > 0) try doc_buf.append(allocator, ',');

                const roll = rand.uintLessThan(u8, 100);

                if (roll < q_prob) {
                    try doc_buf.append(allocator, '"');

                    const pieces = rand.intRangeAtMost(usize, 0, 6);

                    for (0..pieces) |_| {
                        const kind = rand.uintLessThan(u8, 8);

                        switch (kind) {
                            0 => try doc_buf.appendSlice(allocator, "\"\""),
                            1 => try doc_buf.append(allocator, ','),
                            2 => try doc_buf.appendSlice(allocator, nl),
                            3 => try doc_buf.appendSlice(allocator, utf8_tokens[rand.uintLessThan(usize, utf8_tokens.len)]),
                            4 => if (rand.uintLessThan(u8, 32) == 0) {
                                try doc_buf.append(allocator, '"');
                            } else {
                                try doc_buf.appendSlice(allocator, "val");
                            },
                            else => {
                                const ch = 'a' + rand.uintLessThan(u8, 26);

                                try doc_buf.append(allocator, ch);
                            },
                        }
                    }

                    if (rand.uintLessThan(u8, 100) != 0 or doc_buf.items.len + 16 < target_len) {
                        try doc_buf.append(allocator, '"');
                    }
                } else {
                    const pieces = rand.intRangeAtMost(usize, 0, 5);

                    for (0..pieces) |_| {
                        const kind = rand.uintLessThan(u8, 12);

                        switch (kind) {
                            0 => try doc_buf.appendSlice(allocator, utf8_tokens[rand.uintLessThan(usize, utf8_tokens.len)]),
                            1 => if (rand.uintLessThan(u8, 24) == 0) {
                                try doc_buf.append(allocator, '"');
                            } else {
                                try doc_buf.append(allocator, '0' + rand.uintLessThan(u8, 10));
                            },
                            else => {
                                const ch = 'a' + rand.uintLessThan(u8, 26);

                                try doc_buf.append(allocator, ch);
                            },
                        }
                    }
                }
            }

            if (rand.uintLessThan(u8, 12) == 0) {
                try doc_buf.append(allocator, ',');
            }

            if (rand.uintLessThan(u8, 10) != 0) {
                try doc_buf.appendSlice(allocator, nl);
            }
        }

        try assertParity(allocator, doc_buf.items, .{ .strict_quotes = false });
        try assertParity(allocator, doc_buf.items, .{ .strict_quotes = true });
    }
}

fn checkCsvAllocations(allocator: std.mem.Allocator) !void {
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const unquoted_src = "id,name,score\n1,alice,95\n";
    const quoted_src = "id,\"city,st\",note\r\n1,\"San Jose, CA\",\"he said \"\"hi\"\"\"\r\n";
    const u_out = try runZx(&arena, "parse_unquoted", unquoted_src, .{}, 0, 0);

    try testing.expectEqual(@as(u64, 2), u_out.row_count);
    try testing.expect(!u_out.has_quotes);

    const q_out = try runZx(&arena, "parse_quoted", quoted_src, .{}, 0, 0);

    try testing.expectEqual(@as(u64, 2), q_out.row_count);
    try testing.expect(q_out.has_quotes);
}

test "std:csv accessors, split stages, constants, zero-alloc empty input, and OOM cleanup" {
    var zero_arena = Arena.init(testing.failing_allocator);

    defer zero_arena.deinit();

    {
        const empty_idx = try runZx(&zero_arena, "index", "", .{}, 0, 0);

        try testing.expectEqual(@as(u64, 0), empty_idx.count);
        try testing.expectEqual(@as(u64, 0), empty_idx.row_count);
        try testing.expect(!empty_idx.has_quotes);

        const empty_doc = try runZx(&zero_arena, "parse", "", .{}, 0, 0);

        try testing.expectEqual(@as(u64, 0), empty_doc.row_count);
    }

    var arena = Arena.init(testing.allocator);

    defer arena.deinit();

    {
        const constants = try runZx(&arena, "constants", "", .{}, 0, 0);

        try testing.expect(constants.has_quotes);

        try testing.expectEqualSlices(
            u32,
            &.{ csv.ROW_END_FLAG, csv.OFFSET_MASK, csv.UNESCAPED_FLAG, csv.LEN_MASK },
            constants.indexes,
        );
    }

    {
        const src = "id,\"city,st\",note\r\n1,\"San Jose, CA\",\"he said \"\"hi\"\"\"\r\n";
        const a0 = try runZx(&arena, "accessors", src, .{}, 0, 1);

        try testing.expectEqual(@as(u64, 2), a0.row_count);
        try testing.expectEqual(@as(u64, 3), a0.count);
        try testing.expectEqualStrings("city,st", a0.field_bytes);
        try testing.expectEqual(@as(u64, 7), a0.field_len);
        try testing.expect(!a0.unescaped);

        const a1 = try runZx(&arena, "accessors", src, .{}, 1, 2);

        try testing.expectEqual(@as(u64, 2), a1.row_count);
        try testing.expectEqual(@as(u64, 3), a1.count);
        try testing.expectEqualStrings("he said \"hi\"", a1.field_bytes);
        try testing.expectEqual(@as(u64, 12), a1.field_len);
        try testing.expect(a1.unescaped);
    }

    try allocation_testing.checkAllAllocationFailures(testing.allocator, checkCsvAllocations, .{});
}

fn unquotedCsv(arena: *Arena) !void {
    const src = "a,b\nc,d\n";
    const index = try allocation_testing.expectZeroCopies(program, runZx, .{ arena, "index", src, csv.Options{}, 0, 0 });

    try testing.expect(index.indexes.len > 0);

    const parsed = try allocation_testing.expectZeroCopies(program, parseChecked, .{ arena, src, csv.Options{} });

    try expectRow(parsed.doc, src, 1, &.{ "c", "d" });
}

test "unquoted CSV index and parse reuse arena capacity without copies" {
    try allocation_testing.expectWarmArena(unquotedCsv);
}

fn expectScannerParity(src: []const u8, opts: csv.Options) !void {
    var arena = Arena.init(testing.allocator);

    defer arena.deinit();

    const parsed = try runZx(&arena, "parse", src, opts, 0, 0);
    const summary = try runZx(&arena, "scan", src, opts, 0, 0);

    try testing.expectEqual(parsed.row_count, summary.row_count);
    try testing.expectEqual(parsed.doc.fields.len, summary.count);

    for (0..docRowCount(parsed.doc)) |row| {
        for (docRowFields(parsed.doc, row), 0..) |ref, col| {
            const field = try runZx(&arena, "decode", src, opts, row, col);

            try testing.expectEqualStrings(docFieldBytes(parsed.doc, src, ref), field.field_bytes);
            try testing.expectEqual(docIsFieldUnescaped(ref), field.unescaped);
        }
    }
}

test "CSV streaming preserves empty fields, quotes, escaped spans and row endings" {
    const opts: csv.Options = .{ .strict_quotes = true };

    for ([_][]const u8{
        "", ",", "x,", "\r", "\n", "\r\n", "a,b\r\n", "a,b\nc,d", "a\rb,\rc\n\n",
        "\"\"", "\"a,\r\nb\",\"x\"\"y\"\r\nz,", "\"\"\"\"",
    }) |src| {
        try expectScannerParity(src, opts);
    }

    try expectScannerParity("a;'b;c';'d''e'\n", .{ .delimiter = ';', .quote = '\'', .strict_quotes = true });

    var arena = Arena.init(testing.allocator);

    defer arena.deinit();

    const src = "a,\"b,c\",\"x\"\"y\"";
    const plain = try runZx(&arena, "scan", src, opts, 0, 0);
    const quoted = try runZx(&arena, "scan", src, opts, 0, 1);
    const escaped = try runZx(&arena, "scan", src, opts, 0, 2);

    try testing.expect(!plain.has_quotes and !plain.unescaped);
    try testing.expect(quoted.has_quotes and !quoted.unescaped);
    try testing.expect(escaped.has_quotes and escaped.unescaped);
    try testing.expectEqualStrings("b,c", quoted.field_bytes);
    try testing.expectEqualStrings("x\"\"y", escaped.field_bytes);
    try testing.expectEqual(@as(u64, 4), escaped.field_len);
    try testing.expect(escaped.field_bytes.ptr == src[9..].ptr);
}

test "CSV streaming handles CRLF, lone CR and quote pairs on both sides of a block boundary" {
    const opts: csv.Options = .{ .strict_quotes = true };
    const padding: [192]u8 = @splat('x');

    for (62..67) |offset| {
        var buf: [320]u8 = undefined;

        for ([_][]const u8{ "\r", "\r\n", "\n", ",", "\rx", "\r\n," }) |separator| {
            const text = try std.fmt.bufPrint(&buf, "{s}{s}{s}", .{ padding[0..offset], separator, padding[0..72] });

            try expectScannerParity(text, opts);
            try expectScannerParity(text[0 .. offset + separator.len], opts);
        }

        const quoted = try std.fmt.bufPrint(&buf, "\"{s}\"\"\r\n,{s}\",z", .{ padding[0 .. offset - 1], &padding });

        try expectScannerParity(quoted, opts);
    }
}

test "CSV streaming distinguishes bare, unclosed and trailing quotes" {
    var arena = Arena.init(testing.allocator);

    defer arena.deinit();

    const opts: csv.Options = .{ .strict_quotes = true };

    try testing.expectError(error.BareQuote, runZx(&arena, "scan", "ok,ba\"re", opts, 0, 0));
    try testing.expectError(error.BareQuote, runZx(&arena, "scan", "a\"x\"b,c", opts, 0, 0));
    try testing.expectError(error.UnclosedQuote, runZx(&arena, "scan", "x,\"a\"\"", opts, 0, 0));
    try testing.expectError(error.TrailingAfterQuote, runZx(&arena, "scan", "\"a\"x,\n", opts, 0, 0));

    var unclosed: [129]u8 = @splat('x');
    unclosed[0] = '"';

    try testing.expectError(error.UnclosedQuote, runZx(&arena, "scan", &unclosed, opts, 0, 0));
}

test "CSV streaming allocates nothing even when escaped fields span blocks" {
    var counting: allocation_testing.CountingAllocator = .{ .child = testing.allocator };
    var arena = Arena.init(counting.allocator());

    defer arena.deinit();

    const row = "ab,\"b,c\",\"x\"\"y\"\r\n";
    var src: [row.len * 32 + 4]u8 = undefined;

    for (0..32) |i| {
        @memcpy(src[i * row.len ..][0..row.len], row);
    }

    @memcpy(src[row.len * 32 ..], "end,");

    const opts: csv.Options = .{ .strict_quotes = true };
    const out = try allocation_testing.expectZeroHeapAllocsWith(&counting, runZx, .{ &arena, "scan", &src, opts, 0, 2 });

    try testing.expectEqualStrings("x\"\"y", out.field_bytes);
    try testing.expectEqual(@as(u64, 33), out.row_count);
    try testing.expectEqual(@as(u64, 98), out.count);
}
