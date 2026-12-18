const std = @import("std");
const csv = @import("zsimd").csv;
const ScratchType = std.ArrayList(u32);
const DocType = csv.CsvDocument;

fn initValue(comptime T: type, _: std.mem.Allocator) T {
    if (@hasDecl(T, "empty")) return T.empty;

    return .{};
}

fn deinitValue(allocator: std.mem.Allocator, val: anytype) void {
    val.deinit(allocator);
}

fn assertParity(allocator: std.mem.Allocator, src: []const u8, opts: csv.Options) !void {
    var simd_idx: std.ArrayList(u32) = .empty;

    defer simd_idx.deinit(allocator);

    var scalar_idx: std.ArrayList(u32) = .empty;

    defer scalar_idx.deinit(allocator);

    const simd_idx_res = csv.indexCsvInto(allocator, src, opts, &simd_idx);
    const scalar_idx_res = csv.indexCsvScalarInto(allocator, src, opts, &scalar_idx);

    if (scalar_idx_res) |s_sum| {
        const z_sum = try simd_idx_res;

        try std.testing.expectEqual(s_sum.count, z_sum.count);
        try std.testing.expectEqual(s_sum.row_count, z_sum.row_count);
        try std.testing.expectEqual(s_sum.has_quotes, z_sum.has_quotes);
        try std.testing.expectEqualSlices(u32, scalar_idx.items, simd_idx.items);
    } else |s_err| {
        if (simd_idx_res) |_| {
            return error.TestExpectedError;
        } else |z_err| {
            try std.testing.expectEqual(s_err, z_err);
        }
    }

    var scratch = initValue(ScratchType, allocator);

    defer deinitValue(allocator, &scratch);

    var simd_doc = initValue(DocType, allocator);

    defer deinitValue(allocator, &simd_doc);

    var scalar_doc = initValue(DocType, allocator);

    defer deinitValue(allocator, &scalar_doc);

    const simd_parse_res = csv.parseCsvInto(allocator, src, opts, &scratch, &simd_doc);
    const scalar_parse_res = csv.parseCsvScalarInto(allocator, src, opts, &scalar_doc);

    if (scalar_parse_res) |_| {
        try simd_parse_res;
        try std.testing.expectEqual(scalar_doc.rowCount(), simd_doc.rowCount());

        for (0..scalar_doc.rowCount()) |r| {
            const s_fields = scalar_doc.rowFields(r);
            const z_fields = simd_doc.rowFields(r);

            try std.testing.expectEqual(s_fields.len, z_fields.len);

            for (s_fields, z_fields) |s_ref, z_ref| {
                try std.testing.expectEqualStrings(
                    scalar_doc.fieldBytes(src, s_ref),
                    simd_doc.fieldBytes(src, z_ref),
                );
            }
        }
    } else |s_err| {
        if (simd_parse_res) |_| {
            return error.TestExpectedError;
        } else |z_err| {
            try std.testing.expectEqual(s_err, z_err);
        }
    }
}

fn parseChecked(allocator: std.mem.Allocator, src: []const u8, opts: csv.Options) !DocType {
    try assertParity(allocator, src, opts);

    var scratch = initValue(ScratchType, allocator);

    defer deinitValue(allocator, &scratch);

    var doc = initValue(DocType, allocator);

    errdefer deinitValue(allocator, &doc);

    try csv.parseCsvInto(allocator, src, opts, &scratch, &doc);

    return doc;
}

fn expectRow(doc: *const DocType, src: []const u8, row: usize, expected: []const []const u8) !void {
    const fields = doc.rowFields(row);

    try std.testing.expectEqual(expected.len, fields.len);

    for (fields, expected) |ref, exp| {
        try std.testing.expectEqualStrings(exp, doc.fieldBytes(src, ref));
    }
}

fn expectZeroCopy(doc: *const DocType, src: []const u8, ref: anytype) !void {
    try std.testing.expect(!ref.isUnescaped());

    const slice = doc.fieldBytes(src, ref);

    if (slice.len > 0) {
        const ptr = @intFromPtr(slice.ptr);
        const base = @intFromPtr(src.ptr);

        try std.testing.expect(ptr >= base and ptr + slice.len <= base + src.len);
    }
}

test "csv basic and rfc4180 empty, trailing comma, crlf, and lone cr cases" {
    const allocator = std.testing.allocator;
    const opts: csv.Options = .{};

    {
        const src = "";
        var doc = try parseChecked(allocator, src, opts);

        defer deinitValue(allocator, &doc);

        try std.testing.expectEqual(@as(usize, 0), doc.rowCount());
    }

    {
        const src = "a";
        var doc = try parseChecked(allocator, src, opts);

        defer deinitValue(allocator, &doc);

        try std.testing.expectEqual(@as(usize, 1), doc.rowCount());
        try expectRow(&doc, src, 0, &.{"a"});
    }

    {
        const src = "a,b,";
        var doc = try parseChecked(allocator, src, opts);

        defer deinitValue(allocator, &doc);

        try std.testing.expectEqual(@as(usize, 1), doc.rowCount());
        try expectRow(&doc, src, 0, &.{ "a", "b", "" });
    }

    {
        const src = ",";
        var doc = try parseChecked(allocator, src, opts);

        defer deinitValue(allocator, &doc);

        try std.testing.expectEqual(@as(usize, 1), doc.rowCount());
        try expectRow(&doc, src, 0, &.{ "", "" });
    }

    {
        const src = "a,b\n";
        var doc = try parseChecked(allocator, src, opts);

        defer deinitValue(allocator, &doc);

        try std.testing.expectEqual(@as(usize, 1), doc.rowCount());
        try expectRow(&doc, src, 0, &.{ "a", "b" });
    }

    {
        const src = "a,b\r\nc,d\r\n";
        var doc = try parseChecked(allocator, src, opts);

        defer deinitValue(allocator, &doc);

        try std.testing.expectEqual(@as(usize, 2), doc.rowCount());
        try expectRow(&doc, src, 0, &.{ "a", "b" });
        try expectRow(&doc, src, 1, &.{ "c", "d" });
    }

    {
        const src = "a,b\rc,d\r";
        var doc = try parseChecked(allocator, src, opts);

        defer deinitValue(allocator, &doc);

        try std.testing.expectEqual(@as(usize, 2), doc.rowCount());
        try expectRow(&doc, src, 0, &.{ "a", "b" });
        try expectRow(&doc, src, 1, &.{ "c", "d" });
    }

    {
        const src = "\n\n";
        var doc = try parseChecked(allocator, src, opts);

        defer deinitValue(allocator, &doc);

        try std.testing.expectEqual(@as(usize, 2), doc.rowCount());
        try expectRow(&doc, src, 0, &.{""});
        try expectRow(&doc, src, 1, &.{""});
    }

    {
        const src = "\r\n\r\n";
        var doc = try parseChecked(allocator, src, opts);

        defer deinitValue(allocator, &doc);

        try std.testing.expectEqual(@as(usize, 2), doc.rowCount());
        try expectRow(&doc, src, 0, &.{""});
        try expectRow(&doc, src, 1, &.{""});
    }
}

test "csv quoted fields, escaped quotes, zero-copy check, and custom delimiters" {
    const allocator = std.testing.allocator;
    const opts: csv.Options = .{};

    {
        const src = "\"\",\"\"\"\"";
        var doc = try parseChecked(allocator, src, opts);

        defer deinitValue(allocator, &doc);

        try std.testing.expectEqual(@as(usize, 1), doc.rowCount());
        try expectRow(&doc, src, 0, &.{ "", "\"" });

        const fields = doc.rowFields(0);

        try expectZeroCopy(&doc, src, fields[0]);
        try std.testing.expect(fields[1].isUnescaped());
    }

    {
        const src = "\"\"\"a,b\"\"\",\"he said \"\"hi\"\"\"";
        var doc = try parseChecked(allocator, src, opts);

        defer deinitValue(allocator, &doc);

        try std.testing.expectEqual(@as(usize, 1), doc.rowCount());
        try expectRow(&doc, src, 0, &.{ "\"a,b\"", "he said \"hi\"" });

        const fields = doc.rowFields(0);

        try std.testing.expect(fields[0].isUnescaped());
        try std.testing.expect(fields[1].isUnescaped());
    }

    {
        const src = "\"New York\",42.5,\"he said \"\"hi\"\"\"\n";
        var doc = try parseChecked(allocator, src, opts);

        defer deinitValue(allocator, &doc);

        try std.testing.expectEqual(@as(usize, 1), doc.rowCount());
        try expectRow(&doc, src, 0, &.{ "New York", "42.5", "he said \"hi\"" });

        const fields = doc.rowFields(0);

        try expectZeroCopy(&doc, src, fields[0]);
        try expectZeroCopy(&doc, src, fields[1]);
        try std.testing.expect(fields[2].isUnescaped());
    }

    {
        const src = "a,\"line1\nline2\",\"r1\r\nr2\"\nc,\"mid\rbreak\",d\n";
        var doc = try parseChecked(allocator, src, opts);

        defer deinitValue(allocator, &doc);

        try std.testing.expectEqual(@as(usize, 2), doc.rowCount());
        try expectRow(&doc, src, 0, &.{ "a", "line1\nline2", "r1\r\nr2" });
        try expectRow(&doc, src, 1, &.{ "c", "mid\rbreak", "d" });

        for (0..doc.rowCount()) |r| {
            for (doc.rowFields(r)) |ref| {
                try expectZeroCopy(&doc, src, ref);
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

        var doc = try parseChecked(allocator, src, custom_opts);

        defer deinitValue(allocator, &doc);

        try std.testing.expectEqual(@as(usize, 2), doc.rowCount());
        try std.testing.expectEqual(@as(usize, 3), doc.rowFields(0).len);
        try std.testing.expectEqual(@as(usize, 3), doc.rowFields(1).len);
    }
}

test "csv error and strict_quotes parity" {
    const allocator = std.testing.allocator;

    const unclosed_cases = [_][]const u8{
        "\"abc",
        "a,\"b\"\"",
    };

    for (unclosed_cases) |src| {
        for ([_]bool{ false, true }) |strict| {
            const opts: csv.Options = .{ .strict_quotes = strict };

            try assertParity(allocator, src, opts);

            var idx: std.ArrayList(u32) = .empty;

            defer idx.deinit(allocator);

            try std.testing.expectError(error.UnclosedQuote, csv.indexCsvInto(allocator, src, opts, &idx));

            var scratch = initValue(ScratchType, allocator);

            defer deinitValue(allocator, &scratch);

            var doc = initValue(DocType, allocator);

            defer deinitValue(allocator, &doc);

            try std.testing.expectError(error.UnclosedQuote, csv.parseCsvInto(allocator, src, opts, &scratch, &doc));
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

            var idx: std.ArrayList(u32) = .empty;

            defer idx.deinit(allocator);

            try std.testing.expectError(error.UnclosedQuote, csv.indexCsvInto(allocator, buf.items, opts, &idx));
        }
    }

    const odd_quote_cases = [_][]const u8{
        "ab\"cd",
        "\"a\"b\"",
    };

    for (odd_quote_cases) |src| {
        try assertParity(allocator, src, .{ .strict_quotes = false });
        try assertParity(allocator, src, .{ .strict_quotes = true });

        var idx: std.ArrayList(u32) = .empty;

        defer idx.deinit(allocator);

        try std.testing.expectError(
            error.UnclosedQuote,
            csv.indexCsvInto(allocator, src, .{ .strict_quotes = true }, &idx),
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

        var scratch = initValue(ScratchType, allocator);

        defer deinitValue(allocator, &scratch);

        var doc = initValue(DocType, allocator);

        defer deinitValue(allocator, &doc);

        try std.testing.expectError(
            error.InvalidQuote,
            csv.parseCsvInto(allocator, src, .{ .strict_quotes = true }, &scratch, &doc),
        );
    }
}

test "csv 64-byte alignment boundary stress across 0..132 byte offsets" {
    const allocator = std.testing.allocator;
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

test "csv deterministic PRNG fuzz parity (600 documents)" {
    const allocator = std.testing.allocator;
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
                                // Occasional stray quote to exercise strict_quotes and error paths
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

                    // Mostly close the quote, occasionally leave unclosed at EOF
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
