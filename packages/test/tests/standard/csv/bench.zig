const std = @import("std");
const bench_entry = @import("bench_entry");
const zsimd = @import("zsimd");
const csv = zsimd.csv;
var g_sink_u64: u64 = 0;

const CorpusFilter = enum {
    all,
    numeric,
    quoted,
    wide,
};

const OpFilter = enum {
    all,
    idx,
    parse,
};

const BenchResult = struct {
    median_gbps: f64,
    best_gbps: f64,
    median_us: f64,
    iters: usize,
    checksum: u64,
};

inline fn blackBoxPtr(comptime T: type, p: T) T {
    var v = p;

    asm volatile (""
        : [val] "+r" (v),
        :
        : .{ .memory = true });

    return v;
}

inline fn blackBoxSlice(s: []const u8) []const u8 {
    return blackBoxPtr([*]const u8, s.ptr)[0..blackBoxPtr(usize, s.len)];
}

fn splitmix64(state: *u64) u64 {
    state.* +%= 0x9e3779b97f4a7c15;
    var z = state.*;
    z = (z ^ (z >> 30)) *% 0xbf58476d1ce4e5b9;
    z = (z ^ (z >> 27)) *% 0x94d049bb133111eb;

    return z ^ (z >> 31);
}

fn nowNs(io: std.Io) i128 {
    return std.Io.Timestamp.now(io, .awake).nanoseconds;
}

fn runBench(io: std.Io, bytes: usize, ctx: anytype, comptime func: fn (@TypeOf(ctx)) anyerror!u64) !BenchResult {
    for (0..8) |_| {
        g_sink_u64 ^= try func(ctx);
    }

    const rounds = 15;
    var durations_ns: [rounds]f64 = undefined;
    const t0 = nowNs(io);
    var last_sum = try func(ctx);
    const t1 = nowNs(io);
    var single_ns: f64 = @floatFromInt(t1 - t0);

    if (single_ns < 500.0) single_ns = 500.0;

    var iters: usize = @intFromFloat(25_000_000.0 / single_ns);

    if (iters < 5) iters = 5;
    if (iters > 4000) iters = 4000;

    for (0..rounds) |r| {
        const s = nowNs(io);
        var acc: u64 = 0;

        for (0..iters) |_| {
            acc ^= try func(ctx);
        }

        const e = nowNs(io);

        std.mem.doNotOptimizeAway(&acc);

        g_sink_u64 ^= acc;
        last_sum = acc;
        const elapsed_ns: f64 = @floatFromInt(e - s);
        durations_ns[r] = elapsed_ns / @as(f64, @floatFromInt(iters));
    }

    std.mem.sort(f64, &durations_ns, {}, comptime std.sort.asc(f64));

    const med_ns = durations_ns[rounds / 2];
    const best_ns = durations_ns[0];
    const b_f64: f64 = @floatFromInt(bytes);

    return .{
        .median_gbps = if (med_ns > 0) b_f64 / med_ns else 0,
        .best_gbps = if (best_ns > 0) b_f64 / best_ns else 0,
        .median_us = med_ns / 1000.0,
        .iters = iters,
        .checksum = last_sum,
    };
}

fn printRow(cat: []const u8, name: []const u8, bytes: usize, r: BenchResult, note: []const u8) void {
    std.debug.print("{s:<16}{s:<20}{d:>10} B  med={d:>6.3} GB/s  best={d:>6.3} GB/s  ({d:>8.2} us){s}{s}\n", .{
        cat,
        name,
        bytes,
        r.median_gbps,
        r.best_gbps,
        r.median_us,
        if (note.len > 0) "  " else "",
        note,
    });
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

fn checksumCsvDoc(src: []const u8, doc: anytype) u64 {
    var h: u64 = 14695981039346656037;
    const is_zsimd = @hasDecl(@TypeOf(doc), "rowCount");
    const rows = if (is_zsimd) doc.rowCount() else docRowCount(doc);

    h ^= rows;
    h *%= 1099511628211;

    for (0..rows) |r| {
        const fields = if (is_zsimd) doc.rowFields(r) else docRowFields(doc, r);

        h ^= fields.len;
        h *%= 1099511628211;

        for (fields) |ref| {
            const bytes = if (is_zsimd) doc.fieldBytes(src, ref) else docFieldBytes(doc, src, ref);

            h ^= bytes.len;
            h *%= 1099511628211;

            for (bytes) |b| {
                h ^= b;
                h *%= 1099511628211;
            }
        }
    }

    return h;
}

fn buildCsvNumeric1Mb(gpa: std.mem.Allocator) ![]u8 {
    const target_bytes: usize = 1024 * 1024;
    var out: std.ArrayList(u8) = try .initCapacity(gpa, target_bytes + 256);

    errdefer out.deinit(gpa);

    try out.appendSlice(gpa, "id,ts,lat,lon,val,code\n");

    const codes = [_][]const u8{ "US_CA_01", "US_NY_02", "DE_BE_03", "JP_TY_04", "SG_SG_05" };
    var state: u64 = 0x1234_5678_9abc_def0;
    var row_id: usize = 1;
    var line_buf: [192]u8 = undefined;

    while (out.items.len < target_bytes) : (row_id += 1) {
        const r1 = splitmix64(&state);
        const r2 = splitmix64(&state);
        const sec = r1 % 60;
        const min = (r1 >> 8) % 60;
        const hour = (r1 >> 16) % 24;
        const day = 1 + ((r1 >> 24) % 28);
        const lat_int: i64 = @as(i64, @intCast(r2 % 180)) - 90;
        const lat_frac = (r2 >> 12) % 1_000_000;
        const lon_int: i64 = @as(i64, @intCast((r2 >> 20) % 360)) - 180;
        const lon_frac = (r2 >> 32) % 1_000_000;
        const val_int = (r1 >> 32) % 10_000;
        const val_frac = (r1 >> 48) % 1000;
        const code = codes[row_id % codes.len];

        const line = try std.fmt.bufPrint(
            &line_buf,
            "{d},2026-12-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z,{d}.{d:0>6},{d}.{d:0>6},{d}.{d:0>3},{s}\n",
            .{ row_id, day, hour, min, sec, lat_int, lat_frac, lon_int, lon_frac, val_int, val_frac, code },
        );

        try out.appendSlice(gpa, line);
    }

    return out.toOwnedSlice(gpa);
}

fn buildCsvQuoted1Mb(gpa: std.mem.Allocator) ![]u8 {
    const target_bytes: usize = 1024 * 1024;
    var out: std.ArrayList(u8) = try .initCapacity(gpa, target_bytes + 256);

    errdefer out.deinit(gpa);

    try out.appendSlice(gpa, "id,\"City, ST\",\"Note \"\"A\"\"\r\n\",score\r\n");

    const cities = [_][]const u8{
        "San José, CA",
        "New York, NY",
        "東京, JP",
        "Zürich, CH",
        "München, DE",
    };

    const notes = [_][]const u8{
        "Note \"\"A\"\"\r\ncheck ok",
        "Quoted, \"\"beta\"\" entry\r\nline2",
        "中文备注 \"\"C\"\", verified",
        "Rocket 🚀 \"\"D\"\"\r\nfast",
    };

    var state: u64 = 0xfedc_ba98_7654_3210;
    var row_id: usize = 1;
    var line_buf: [256]u8 = undefined;

    while (out.items.len < target_bytes) : (row_id += 1) {
        const r = splitmix64(&state);
        const city = cities[row_id % cities.len];
        const note = notes[(r >> 8) % notes.len];
        const score_int = r % 100;
        const score_frac = (r >> 16) % 100;

        const line = try std.fmt.bufPrint(
            &line_buf,
            "{d},\"{s}\",\"{s}\",{d}.{d:0>2}\r\n",
            .{ row_id, city, note, score_int, score_frac },
        );

        try out.appendSlice(gpa, line);
    }

    return out.toOwnedSlice(gpa);
}

fn buildCsvWide1Mb(gpa: std.mem.Allocator) ![]u8 {
    const target_bytes: usize = 1024 * 1024;
    var out: std.ArrayList(u8) = try .initCapacity(gpa, target_bytes + 256);

    errdefer out.deinit(gpa);

    try out.appendSlice(gpa, "c0,c1,c2,c3,c4,c5,c6,c7,c8,c9,c10,c11,c12,c13,c14,c15\n");

    const tags = [_][]const u8{ "\"ok,1\"", "\"tag\"\"x\"\"\"", "\"fast\"", "plain" };
    var state: u64 = 0x0f1e_2d3c_4b5a_6978;
    var row_id: usize = 1;
    var line_buf: [256]u8 = undefined;

    while (out.items.len < target_bytes) : (row_id += 1) {
        const r = splitmix64(&state);
        const f0 = r % 1000;
        const f1 = (r >> 10) % 1000;
        const f2 = if ((r & 3) == 0) "1" else "0";
        const f3 = if (((r >> 2) & 3) == 0) "true" else "false";
        const f4 = (r >> 20) % 500;
        const f5 = (r >> 30) % 500;
        const f6 = tags[(r >> 4) % tags.len];
        const f7 = (r >> 40) % 99;
        const f8 = (r >> 48) % 99;
        const f9 = if (((r >> 6) & 1) == 0) "Y" else "N";

        const line = try std.fmt.bufPrint(
            &line_buf,
            "{d},{d},{d},{s},{s},,{d},{d},{s},,{d},{d},{s},,,{d}\n",
            .{ row_id, f0, f1, f2, f3, f4, f5, f6, f7, f8, f9, row_id & 255 },
        );

        try out.appendSlice(gpa, line);
    }

    return out.toOwnedSlice(gpa);
}

fn unwrapResult(raw: anytype) if (@typeInfo(@TypeOf(raw)) == .pointer) @typeInfo(@TypeOf(raw)).pointer.child else @TypeOf(raw) {
    return if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var corpus_filter: CorpusFilter = .all;
    var op_filter: OpFilter = .all;
    var i: usize = 1;

    while (i < args.len) : (i += 1) {
        const arg = args[i];

        if (std.mem.eql(u8, arg, "--corpus")) {
            i += 1;

            if (i >= args.len) return error.MissingCorpusValue;

            const val = args[i];

            if (std.mem.eql(u8, val, "numeric")) {
                corpus_filter = .numeric;
            } else if (std.mem.eql(u8, val, "quoted")) {
                corpus_filter = .quoted;
            } else if (std.mem.eql(u8, val, "wide")) {
                corpus_filter = .wide;
            } else {
                return error.InvalidCorpusValue;
            }
        } else if (std.mem.eql(u8, arg, "--op")) {
            i += 1;

            if (i >= args.len) return error.MissingOpValue;

            const val = args[i];

            if (std.mem.eql(u8, val, "idx")) {
                op_filter = .idx;
            } else if (std.mem.eql(u8, val, "parse")) {
                op_filter = .parse;
            } else if (std.mem.eql(u8, val, "all")) {
                op_filter = .all;
            } else {
                return error.InvalidOpValue;
            }
        } else {
            return error.UnknownFlag;
        }
    }

    const csv_numeric = try buildCsvNumeric1Mb(gpa);

    defer gpa.free(csv_numeric);

    const csv_quoted = try buildCsvQuoted1Mb(gpa);

    defer gpa.free(csv_quoted);

    const csv_wide = try buildCsvWide1Mb(gpa);

    defer gpa.free(csv_wide);

    const Corpus = struct {
        kind: CorpusFilter,
        name: []const u8,
        data: []const u8,
    };

    const corpora = [_]Corpus{
        .{ .kind = .numeric, .name = "csv_numeric_1mb", .data = csv_numeric },
        .{ .kind = .quoted, .name = "csv_quoted_1mb", .data = csv_quoted },
        .{ .kind = .wide, .name = "csv_wide_1mb", .data = csv_wide },
    };

    var simd_idx: std.ArrayList(u32) = try .initCapacity(gpa, 256 * 1024);

    defer simd_idx.deinit(gpa);

    var scratch: std.ArrayList(u32) = try .initCapacity(gpa, 256 * 1024);

    defer scratch.deinit(gpa);

    var simd_doc: csv.CsvDocument = .{};

    defer simd_doc.deinit(gpa);

    var arena = std.heap.ArenaAllocator.init(gpa);

    defer arena.deinit();

    const ZrayCtx = struct {
        arena: *std.heap.ArenaAllocator,
        src: []const u8,
    };

    const ZsimdIdxCtx = struct {
        gpa: std.mem.Allocator,
        src: []const u8,
        idx: *std.ArrayList(u32),
    };

    const ZsimdParseCtx = struct {
        gpa: std.mem.Allocator,
        src: []const u8,
        scratch: *std.ArrayList(u32),
        doc: *csv.CsvDocument,
    };

    std.debug.print("\n--- ST-8b CSV Benchmark: Pure RX/ZX std:csv vs Pure Zig zsimd.csv ---\n", .{});

    var min_parity_ratio: f64 = std.math.inf(f64);
    var measured_items: usize = 0;

    for (corpora) |corpus| {
        if (corpus_filter != .all and corpus.kind != corpus_filter) continue;

        const opts: csv.Options = .{};

        simd_idx.clearRetainingCapacity();

        const simd_sum = try csv.indexCsvInto(gpa, corpus.data, opts, &simd_idx);

        _ = arena.reset(.retain_capacity);

        const zray_idx_raw = unwrapResult(try bench_entry.execute(&arena, .{
            .parse = false,
            .source = corpus.data,
            .options = .{ .delimiter = ',', .quote = '"', .strict_quotes = false },
        }));

        const zray_idx_out = switch (zray_idx_raw) {
            .Indexed => |v| v,
            .Parsed => return error.UnexpectedBenchVariant,
        };

        if (zray_idx_out.count != simd_sum.count or
            zray_idx_out.row_count != simd_sum.row_count or
            zray_idx_out.has_quotes != simd_sum.has_quotes or
            !std.mem.eql(u32, zray_idx_out.indexes, simd_idx.items))
        {
            return error.CsvIndexParityMismatch;
        }

        scratch.clearRetainingCapacity();
        simd_doc.clearRetainingCapacity();

        try csv.parseCsvInto(gpa, corpus.data, opts, &scratch, &simd_doc);

        _ = arena.reset(.retain_capacity);

        const zray_parse_raw = unwrapResult(try bench_entry.execute(&arena, .{
            .parse = true,
            .source = corpus.data,
            .options = .{ .delimiter = ',', .quote = '"', .strict_quotes = false },
        }));

        const zray_doc = switch (zray_parse_raw) {
            .Parsed => |v| v,
            .Indexed => return error.UnexpectedBenchVariant,
        };

        if (docRowCount(zray_doc) != simd_doc.rowCount()) {
            return error.CsvRowCountMismatch;
        }

        for (0..simd_doc.rowCount()) |r| {
            const z_fields = simd_doc.rowFields(r);
            const r_fields = docRowFields(zray_doc, r);

            if (r_fields.len != z_fields.len) return error.CsvFieldCountMismatch;

            for (r_fields, z_fields) |r_ref, z_ref| {
                if (!std.mem.eql(u8, docFieldBytes(zray_doc, corpus.data, r_ref), simd_doc.fieldBytes(corpus.data, z_ref))) {
                    return error.CsvFieldBytesMismatch;
                }
            }
        }

        if (checksumCsvDoc(corpus.data, zray_doc) != checksumCsvDoc(corpus.data, simd_doc)) {
            return error.CsvChecksumMismatch;
        }

        const note = try std.fmt.allocPrint(gpa, "rows={d}", .{simd_doc.rowCount()});

        defer gpa.free(note);

        const zray_ctx = ZrayCtx{ .arena = &arena, .src = corpus.data };
        const zsimd_idx_ctx = ZsimdIdxCtx{ .gpa = gpa, .src = corpus.data, .idx = &simd_idx };
        const zsimd_parse_ctx = ZsimdParseCtx{ .gpa = gpa, .src = corpus.data, .scratch = &scratch, .doc = &simd_doc };
        var idx_ratio: f64 = 0;
        var parse_ratio: f64 = 0;

        if (op_filter == .all or op_filter == .idx) {
            const zray_idx_res = try runBench(io, corpus.data.len, zray_ctx, struct {
                fn f(c: ZrayCtx) !u64 {
                    _ = c.arena.reset(.retain_capacity);

                    const res_raw = unwrapResult(try bench_entry.execute(c.arena, .{
                        .parse = false,
                        .source = blackBoxSlice(c.src),
                        .options = .{ .delimiter = ',', .quote = '"', .strict_quotes = false },
                    }));

                    const res = switch (res_raw) {
                        .Indexed => |v| v,
                        .Parsed => return error.UnexpectedBenchVariant,
                    };

                    const tail: u64 = if (res.indexes.len > 0) res.indexes[res.indexes.len - 1] else 0;

                    return res.count ^ (res.row_count << 32) ^ tail;
                }
            }.f);

            const zsimd_idx_res = try runBench(io, corpus.data.len, zsimd_idx_ctx, struct {
                fn f(c: ZsimdIdxCtx) !u64 {
                    c.idx.clearRetainingCapacity();

                    const sum = try csv.indexCsvInto(c.gpa, blackBoxSlice(c.src), .{}, c.idx);
                    const tail: u64 = if (c.idx.items.len > 0) c.idx.items[c.idx.items.len - 1] else 0;

                    return @as(u64, sum.count) ^ (@as(u64, sum.row_count) << 32) ^ tail;
                }
            }.f);

            printRow("zray_csv_idx", corpus.name, corpus.data.len, zray_idx_res, note);
            printRow("zsimd_csv_idx", corpus.name, corpus.data.len, zsimd_idx_res, note);

            idx_ratio = if (zsimd_idx_res.median_gbps > 0) zray_idx_res.median_gbps / zsimd_idx_res.median_gbps else 0;
            min_parity_ratio = @min(min_parity_ratio, idx_ratio);
            measured_items += 1;
        }

        if (op_filter == .all or op_filter == .parse) {
            const zray_parse_res = try runBench(io, corpus.data.len, zray_ctx, struct {
                fn f(c: ZrayCtx) !u64 {
                    _ = c.arena.reset(.retain_capacity);

                    const doc_raw = unwrapResult(try bench_entry.execute(c.arena, .{
                        .parse = true,
                        .source = blackBoxSlice(c.src),
                        .options = .{ .delimiter = ',', .quote = '"', .strict_quotes = false },
                    }));

                    const doc = switch (doc_raw) {
                        .Parsed => |v| v,
                        .Indexed => return error.UnexpectedBenchVariant,
                    };

                    const rows = docRowCount(doc);
                    const first_cols: u64 = if (rows > 0) docRowFields(doc, 0).len else 0;

                    return @as(u64, rows) ^ (first_cols << 32);
                }
            }.f);

            const zsimd_parse_res = try runBench(io, corpus.data.len, zsimd_parse_ctx, struct {
                fn f(c: ZsimdParseCtx) !u64 {
                    c.scratch.clearRetainingCapacity();
                    c.doc.clearRetainingCapacity();

                    try csv.parseCsvInto(c.gpa, blackBoxSlice(c.src), .{}, c.scratch, c.doc);

                    const rows = c.doc.rowCount();
                    const first_cols: u64 = if (rows > 0) c.doc.rowFields(0).len else 0;

                    return @as(u64, rows) ^ (first_cols << 32);
                }
            }.f);

            printRow("zray_csv_parse", corpus.name, corpus.data.len, zray_parse_res, note);
            printRow("zsimd_csv_parse", corpus.name, corpus.data.len, zsimd_parse_res, note);

            parse_ratio = if (zsimd_parse_res.median_gbps > 0) zray_parse_res.median_gbps / zsimd_parse_res.median_gbps else 0;
            min_parity_ratio = @min(min_parity_ratio, parse_ratio);
            measured_items += 1;
        }

        std.debug.print("SUMMARY {s}: idx_PARITY_RATIO={d:.4}  parse_PARITY_RATIO={d:.4}\n", .{
            corpus.name,
            idx_ratio,
            parse_ratio,
        });
    }

    if (measured_items == 0) return error.NoBenchmarksExecuted;

    const all_pass = min_parity_ratio >= 0.9400;

    std.debug.print("MIN_PARITY_RATIO={d:.4}\n", .{min_parity_ratio});
    std.debug.print("ALL_PARITY_PASS={s}\n", .{if (all_pass) "true" else "false"});
}
