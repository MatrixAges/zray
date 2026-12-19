const std = @import("std");
const csv_rx = @import("csv_rx");
const zsimd = @import("zsimd");
const allocation_testing = @import("allocation_testing");
const csv = zsimd.csv;
const testing = std.testing;
const Arena = std.heap.ArenaAllocator;

fn runRx(arena: *Arena, src: []const u8, opts: csv.Options) !csv_rx.Output {
    const raw = try csv_rx.execute(arena, .{
        .source = src,
        .delimiter = opts.delimiter,
        .quote = opts.quote,
        .strict_quotes = opts.strict_quotes,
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

fn assertRxParity(allocator: std.mem.Allocator, src: []const u8, opts: csv.Options) !void {
    var arena = Arena.init(allocator);

    defer arena.deinit();

    var scalar_doc: csv.CsvDocument = .{};

    defer scalar_doc.deinit(allocator);

    const scalar_res = csv.parseCsvScalarInto(allocator, src, opts, &scalar_doc);
    const rx_res = runRx(&arena, src, opts);

    if (scalar_res) |_| {
        const rx_doc = try rx_res;

        try testing.expectEqual(scalar_doc.rowCount(), docRowCount(rx_doc));

        for (0..scalar_doc.rowCount()) |r| {
            const s_fields = scalar_doc.rowFields(r);
            const r_fields = docRowFields(rx_doc, r);

            try testing.expectEqual(s_fields.len, r_fields.len);

            for (s_fields, r_fields) |s_ref, r_ref| {
                const exp_bytes = scalar_doc.fieldBytes(src, s_ref);

                try testing.expectEqualStrings(exp_bytes, docFieldBytes(rx_doc, src, r_ref));
                try testing.expectEqual(s_ref.isUnescaped(), docIsFieldUnescaped(r_ref));
                try testing.expectEqual(exp_bytes.len, docFieldLen(r_ref));
            }
        }
    } else |s_err| {
        if (rx_res) |_| {
            return error.TestExpectedError;
        } else |r_err| {
            try testing.expectEqual(s_err, r_err);
        }
    }
}

test "std:csv RX two-stage pipeline parity on RFC4180, zero-copy, errors, boundary stress, and fuzz" {
    const allocator = testing.allocator;

    const samples = [_]struct { src: []const u8, opts: csv.Options }{
        .{ .src = "", .opts = .{} },
        .{ .src = "a,b,", .opts = .{} },
        .{ .src = "a,b\r\nc,d\r\n", .opts = .{} },
        .{ .src = "a,b\rc,d\r", .opts = .{} },
        .{ .src = "\"New York\",42.5,\"he said \"\"hi\"\"\"\n", .opts = .{} },
        .{ .src = "id;\"city;state\";\"q \"\"x\"\"\"\n1;\"a,b\";ok\n", .opts = .{ .delimiter = ';' } },
        .{ .src = "\"abc", .opts = .{ .strict_quotes = true } },
        .{ .src = "ab\"cd\"ef", .opts = .{ .strict_quotes = true } },
        .{ .src = "\"ab\"cd,\"ef", .opts = .{ .strict_quotes = true } },
    };

    for (samples) |item| {
        try assertRxParity(allocator, item.src, item.opts);
    }

    var arena = Arena.init(allocator);

    defer arena.deinit();

    {
        const src = "\"New York\",42.5,\"he said \"\"hi\"\"\"\n";
        const rx_doc = try runRx(&arena, src, .{});
        const fields = docRowFields(rx_doc, 0);

        try expectZeroCopy(rx_doc, src, fields[0]);
        try expectZeroCopy(rx_doc, src, fields[1]);
        try testing.expect(docIsFieldUnescaped(fields[2]));
    }

    // 64-byte boundary stress across both RX branches
    var pad_buf: [256]u8 = undefined;

    for (0..133) |pad_len| {
        @memset(pad_buf[0..pad_len], 'x');

        const s1 = try std.fmt.allocPrint(allocator, "{s},\"a,b\"\r\n\"{s}\"", .{ pad_buf[0..pad_len], pad_buf[0 .. pad_len / 2] });

        defer allocator.free(s1);

        try assertRxParity(allocator, s1, .{});
    }

    var prng = std.Random.DefaultPrng.init(0x9e37_79b9_7f4a_7c15);
    const rand = prng.random();
    var doc_buf: std.ArrayList(u8) = .empty;

    defer doc_buf.deinit(allocator);

    for (0..200) |_| {
        doc_buf.clearRetainingCapacity();

        const rows = 1 + rand.uintLessThan(usize, 5);

        for (0..rows) |_| {
            const cols = 1 + rand.uintLessThan(usize, 5);

            for (0..cols) |c| {
                if (c > 0) try doc_buf.append(allocator, ',');

                if (rand.boolean()) {
                    try doc_buf.appendSlice(allocator, "\"x\"\"y\"");
                } else {
                    try doc_buf.appendSlice(allocator, "abc");
                }
            }

            if (rand.uintLessThan(u8, 4) != 0) try doc_buf.appendSlice(allocator, "\r\n");
        }

        try assertRxParity(allocator, doc_buf.items, .{ .strict_quotes = false });
        try assertRxParity(allocator, doc_buf.items, .{ .strict_quotes = true });
    }
}

fn checkRxAllocations(allocator: std.mem.Allocator) !void {
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const u_doc = try runRx(&arena, "id,name,score\n1,alice,95\n", .{});
    const q_doc = try runRx(&arena, "id,\"city,st\",note\r\n1,\"San Jose, CA\",\"he said \"\"hi\"\"\"\r\n", .{});

    try testing.expectEqual(@as(usize, 2), docRowCount(u_doc));
    try testing.expectEqual(@as(usize, 2), docRowCount(q_doc));
}

test "std:csv RX zero-alloc empty input and OOM cleanup" {
    var zero_arena = Arena.init(testing.failing_allocator);

    defer zero_arena.deinit();

    const empty_rx = try runRx(&zero_arena, "", .{});

    try testing.expectEqual(@as(usize, 0), docRowCount(empty_rx));
    try allocation_testing.checkAllAllocationFailures(testing.allocator, checkRxAllocations, .{});
}
