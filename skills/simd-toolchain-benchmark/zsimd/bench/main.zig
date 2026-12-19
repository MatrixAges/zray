const std = @import("std");
const zsimd = @import("zsimd");
const bench_config = @import("bench_config");
const Utf = zsimd.utf.Utf(false);
const Enc = zsimd.encoding.Encoding(false);
const Bytes = zsimd.bytes.Bytes(false);
const hash = zsimd.hash;
const keywords = zsimd.keywords;
const float_parse = zsimd.float_parse;
const dragonbox = zsimd.dragonbox;
const prng = zsimd.prng;
const cpu = zsimd.cpu;
const regex = zsimd.regex;
const mem_bench = @import("mem_bench.zig");
const default_examples_dir = "../../../tmp/simdjson-lab/upstream/simdjson-data/jsonexamples";
var g_sink_u64: u64 = 0;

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

inline fn blackBoxMutSlice(s: []u8) []u8 {
    return blackBoxPtr([*]u8, s.ptr)[0..blackBoxPtr(usize, s.len)];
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
    const rounds = 15;
    var durations_ns: [rounds]f64 = undefined;
    const w0 = nowNs(io);
    var first_warm = try func(ctx);

    std.mem.doNotOptimizeAway(&first_warm);

    const w1 = nowNs(io);

    g_sink_u64 ^= first_warm;

    var single_ns: f64 = @floatFromInt(w1 - w0);
    const warm_extra: usize = if (single_ns >= 5_000_000.0) 1 else 7;

    for (0..warm_extra) |_| {
        var wv = try func(ctx);

        std.mem.doNotOptimizeAway(&wv);

        g_sink_u64 ^= wv;
    }

    const t0 = nowNs(io);
    var last_sum = try func(ctx);

    std.mem.doNotOptimizeAway(&last_sum);

    const t1 = nowNs(io);

    g_sink_u64 ^= last_sum;
    single_ns = @floatFromInt(t1 - t0);

    if (single_ns < 500.0) single_ns = 500.0;

    var iters: usize = @intFromFloat(25_000_000.0 / single_ns);
    const min_iters: usize = if (single_ns >= 10_000_000.0) 1 else 5;

    if (iters < min_iters) iters = min_iters;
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
    std.debug.print("{s:<14}{s:<28}{d:>10} B  med={d:>6.3} GB/s  best={d:>6.3} GB/s  ({d:>8.2} us){s}{s}\n", .{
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

fn checksumLexResult(res: zsimd.lexer.Result) u64 {
    var h: u64 = 14695981039346656037;

    const mix = struct {
        inline fn step(acc: *u64, v: u64) void {
            acc.* ^= v;
            acc.* *%= 1099511628211;
        }
    }.step;

    mix(&h, res.tokens.len);
    mix(&h, res.comments.len);
    mix(&h, @intFromEnum(res.diagnostic.kind));
    mix(&h, res.diagnostic.start);
    mix(&h, res.diagnostic.end);

    for (res.tokens) |tok| {
        mix(&h, @intFromEnum(tok.kind));
        mix(&h, @intFromEnum(tok.word));
        mix(&h, @intFromEnum(tok.symbol));
        mix(&h, tok.span.start);
        mix(&h, tok.span.end);
        mix(&h, @intFromBool(tok.line_break));
        mix(&h, @intFromBool(tok.dollar));
    }

    for (res.comments) |c| {
        mix(&h, c.start);
        mix(&h, c.end);
    }

    return h;
}

fn buildZxBenchBuffer(gpa: std.mem.Allocator, io: std.Io, zx_corpus_dir: []const u8) ![]u8 {
    const target_bytes: usize = 1024 * 1024;
    var out: std.ArrayList(u8) = .empty;

    errdefer out.deinit(gpa);

    if (zx_corpus_dir.len > 0) {
        var dir = try std.Io.Dir.cwd().openDir(io, zx_corpus_dir, .{ .iterate = true });

        defer dir.close(io);

        var walker = try dir.walk(gpa);

        defer walker.deinit();

        while (try walker.next(io)) |entry| {
            if (entry.kind != .file) continue;
            if (!std.mem.endsWith(u8, entry.basename, ".zx")) continue;

            const content = try entry.dir.readFileAlloc(io, entry.basename, gpa, .limited(16 * 1024 * 1024));

            defer gpa.free(content);

            if (out.items.len > 0) try out.append(gpa, '\n');
            try out.appendSlice(gpa, content);
            if (out.items.len >= target_bytes) break;
        }

        if (out.items.len == 0) return error.NoZxCorpusFilesFound;

        if (out.items.len < target_bytes) {
            const seed_len = out.items.len;

            while (out.items.len < target_bytes) {
                try out.append(gpa, '\n');
                try out.ensureUnusedCapacity(gpa, seed_len);

                out.appendSliceAssumeCapacity(out.items[0..seed_len]);
            }
        }
    } else {
        const zx_snippet =
            \\import { Input, Output, State } from "./pipeline/state"
            \\import fs from "std:fs"
            \\
            \\export enum Opcode {
            \\    Load,
            \\    Store,
            \\    Branch,
            \\    Call,
            \\    Return
            \\}
            \\
            \\export type HexRow = {
            \\    code: u64,
            \\    mask: u64,
            \\    label: string,
            \\    active: bool
            \\}
            \\
            \\const hex_table: HexRow[] = [
            \\    { code: 0xdead_beef, mask: 0Xff_00, label: "alpha\n\t\"\\中文🌱", active: true },
            \\    { code: 0x1234_abcd, mask: 0x0f_f0, label: "beta\r\n", active: false },
            \\    { code: 0xface_b00c, mask: 0xaa_55, label: "gamma", active: true }
            \\]
            \\
            \\// Evaluate state transition with arithmetic, range, and template formatting
            \\export default function ($in: Input, allocator: Allocator): Output {
            \\    let acc: u64 = 0x10_00 +% (1_000 -| 42) *% 3
            \\    let ratio = 1.25e+2 + 2.5E-1
            \\    const sep = '\x7f'
            \\    const quote = '\''
            \\    /* multi-line block comment
            \\       tracking line_break across spans */
            \\    if ($in.count == 0 || $in.mode != Opcode.Return && $in.depth <= 16) {
            \\        for (idx in 0..8) {
            \\            acc = (acc << 1) ^ (hex_table[idx % 3].code >> 2) ?? 0
            \\        }
            \\    } else {
            \\        match $in.kind {
            \\            Opcode.Load => acc = acc + 1,
            \\            Opcode.Store => acc = acc - 1,
            \\            _ => acc = ~acc
            \\        }
            \\    }
            \\    const summary = `row ${ `id=${ acc + "}\"" /* nested */ }` } ratio=${ ratio } sep=${ sep }`
            \\    const next_state = $in.items -> transform(...$in.flags)
            \\    return {
            \\        ok: next_state.valid && quote == '\'',
            \\        total: acc,
            \\        summary: summary
            \\    }
            \\}
            \\
        ;

        while (out.items.len < target_bytes) {
            try out.appendSlice(gpa, zx_snippet);
        }
    }

    return out.toOwnedSlice(gpa);
}

fn csvInitValue(comptime T: type, _: std.mem.Allocator) T {
    if (@hasDecl(T, "empty")) return T.empty;

    return .{};
}

fn csvClearValue(val: anytype) void {
    val.clearRetainingCapacity();
}

fn csvDeinitValue(allocator: std.mem.Allocator, val: anytype) void {
    val.deinit(allocator);
}

fn checksumCsvDoc(src: []const u8, doc: anytype) u64 {
    var h: u64 = 14695981039346656037;
    const rows = doc.rowCount();

    h ^= rows;
    h *%= 1099511628211;

    for (0..rows) |r| {
        const fields = doc.rowFields(r);

        h ^= fields.len;
        h *%= 1099511628211;

        for (fields) |ref| {
            const bytes = doc.fieldBytes(src, ref);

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

fn roaringInitValue(comptime T: type) T {
    if (@hasDecl(T, "empty")) return T.empty;

    return .{};
}

fn roaringCallMut(res: anytype) !void {
    const T = @TypeOf(res);

    switch (@typeInfo(T)) {
        .error_union => |eu| {
            if (eu.payload == void) {
                try res;
            } else {
                _ = try res;
            }
        },
        .void => {},
        else => {},
    }
}

fn roaringEquals(a: *const zsimd.roaring.RoaringBitmap, b: *const zsimd.roaring.RoaringBitmap) bool {
    return a.equals(b);
}

fn verifyRoaringPairParity(
    gpa: std.mem.Allocator,
    r_a: *const zsimd.roaring.RoaringBitmap,
    r_b: *const zsimd.roaring.RoaringBitmap,
    s_a: *const zsimd.roaring.ScalarBitSet,
    s_b: *const zsimd.roaring.ScalarBitSet,
) !void {
    const roaring = zsimd.roaring;

    if (@as(u64, @intCast(r_a.cardinality())) != @as(u64, @intCast(s_a.cardinality())) or
        @as(u64, @intCast(r_b.cardinality())) != @as(u64, @intCast(s_b.cardinality())))
    {
        return error.RoaringCardinalityMismatch;
    }

    var r_or = try roaring.RoaringBitmap.unionOf(gpa, r_a, r_b);

    defer r_or.deinit(gpa);

    var s_or = try roaring.ScalarBitSet.unionOf(gpa, s_a, s_b);

    defer s_or.deinit(gpa);

    var r_or_clone = try r_or.clone(gpa);

    defer r_or_clone.deinit(gpa);

    if (!roaringEquals(&r_or, &r_or_clone) or !s_or.equals(&s_or)) {
        return error.RoaringEqualsMismatch;
    }

    const r_or_arr = try r_or.toArray(gpa);

    defer gpa.free(r_or_arr);

    const s_or_arr = try s_or.toArray(gpa);

    defer gpa.free(s_or_arr);

    if (!std.mem.eql(u32, r_or_arr, s_or_arr)) {
        return error.RoaringUnionParityMismatch;
    }

    var r_and = try roaring.RoaringBitmap.intersectOf(gpa, r_a, r_b);

    defer r_and.deinit(gpa);

    var s_and = try roaring.ScalarBitSet.intersectOf(gpa, s_a, s_b);

    defer s_and.deinit(gpa);

    const r_and_arr = try r_and.toArray(gpa);

    defer gpa.free(r_and_arr);

    const s_and_arr = try s_and.toArray(gpa);

    defer gpa.free(s_and_arr);

    if (!std.mem.eql(u32, r_and_arr, s_and_arr)) {
        return error.RoaringIntersectParityMismatch;
    }

    const r_and_card = roaring.RoaringBitmap.andCardinality(r_a, r_b);
    const s_and_card: u64 = @intCast(roaring.ScalarBitSet.andCardinality(s_a, s_b));

    if (r_and_card != s_and_card or r_and_card != @as(u64, @intCast(r_and.cardinality()))) {
        return error.RoaringAndCardMismatch;
    }

    const r_or_card = roaring.RoaringBitmap.orCardinality(r_a, r_b);
    const s_or_card: u64 = @intCast(roaring.ScalarBitSet.orCardinality(s_a, s_b));

    if (r_or_card != s_or_card or r_or_card != @as(u64, @intCast(r_or.cardinality()))) {
        return error.RoaringOrCardMismatch;
    }
}

fn buildDeflateMixed1Mb(gpa: std.mem.Allocator) ![]u8 {
    const target_bytes: usize = 1024 * 1024;
    var out: std.ArrayList(u8) = try .initCapacity(gpa, target_bytes + 512);

    errdefer out.deinit(gpa);

    const services = [_][]const u8{ "edge-gateway", "compiler-ir", "auth-token", "billing-worker", "search-index" };
    const methods = [_][]const u8{ "GET", "POST", "PUT", "DELETE" };

    const paths = [_][]const u8{
        "/v1/compile/stream",
        "/v1/items/search?limit=50&sort=score",
        "/v1/session/refresh",
        "/v2/telemetry/ingest",
        "/healthz",
    };

    const levels = [_][]const u8{ "INFO", "WARN", "DEBUG", "TRACE" };
    const regions = [_][]const u8{ "us-west-2", "us-east-1", "eu-central-1", "ap-northeast-1" };
    var state: u64 = 0x9e37_79b9_7f4a_7c15;
    var seq: usize = 0;
    var line_buf: [512]u8 = undefined;

    while (out.items.len < target_bytes) : (seq += 1) {
        const r1 = splitmix64(&state);
        const r2 = splitmix64(&state);
        const svc = services[seq % services.len];
        const method = methods[(r1 >> 4) % methods.len];
        const path = paths[(r1 >> 8) % paths.len];
        const lvl = levels[(r1 >> 12) % levels.len];
        const region = regions[(r1 >> 16) % regions.len];

        const status: u16 = switch ((r1 >> 20) % 10) {
            0...7 => 200,
            8 => 206,
            else => 429,
        };

        const latency_us = (r2 % 4800) + 120;
        const bytes_out = (r2 >> 16) % 65536;
        const day = 1 + ((r1 >> 24) % 28);
        const hour = (r1 >> 32) % 24;
        const minute = (r1 >> 40) % 60;
        const sec = (r1 >> 48) % 60;

        const line = if ((seq & 1) == 0)
            try std.fmt.bufPrint(
                &line_buf,
                "{{\"seq\":{d},\"ts\":\"2026-12-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z\",\"svc\":\"{s}\",\"region\":\"{s}\",\"method\":\"{s}\",\"path\":\"{s}\",\"status\":{d},\"latency_us\":{d},\"bytes\":{d},\"ok\":{s}}}\n",
                .{
                    seq,
                    day,
                    hour,
                    minute,
                    sec,
                    svc,
                    region,
                    method,
                    path,
                    status,
                    latency_us,
                    bytes_out,
                    if (status < 400) "true" else "false",
                },
            )

        else
            try std.fmt.bufPrint(
                &line_buf,
                "2026-12-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z level={s} svc={s} region={s} req_id={x:0>12} method={s} path=\"{s}\" status={d} dur_us={d} bytes={d}\n",
                .{
                    day,
                    hour,
                    minute,
                    sec,
                    lvl,
                    svc,
                    region,
                    r2 & 0xffff_ffff_ffff,
                    method,
                    path,
                    status,
                    latency_us,
                    bytes_out,
                },
            );

        try out.appendSlice(gpa, line);
    }

    return out.toOwnedSlice(gpa);
}

fn toStdFlateContainer(c: zsimd.deflate.Container) std.compress.flate.Container {
    return switch (c) {
        .raw => .raw,
        .zlib => .zlib,
        .gzip => .gzip,
    };
}

fn stdFlateCompressFixed(
    src: []const u8,
    dst: []u8,
    window_buf: []u8,
    container: std.compress.flate.Container,
    opts: std.compress.flate.Compress.Options,
) !usize {
    var out_w: std.Io.Writer = .fixed(dst);
    var comp = try std.compress.flate.Compress.init(&out_w, window_buf, container, opts);

    try comp.writer.writeAll(src);
    try comp.finish();

    return out_w.end;
}

fn stdFlateDecompressFixed(
    src: []const u8,
    dst: []u8,
    container: std.compress.flate.Container,
) !usize {
    var in_r: std.Io.Reader = .fixed(src);
    var out_w: std.Io.Writer = .fixed(dst);
    var dec = std.compress.flate.Decompress.init(&in_r, container, &.{});

    return try dec.reader.streamRemaining(&out_w);
}

fn verifyDeflateRoundtripPair(
    corpus: []const u8,
    expected_crc: u32,
    expected_adler: u32,
    compressed: []const u8,
    container: zsimd.deflate.Container,
    decomp_scratch: []u8,
) !void {
    const z_len = try zsimd.deflate.decompressInto(compressed, decomp_scratch, container);

    if (z_len != corpus.len) return error.DeflateLengthMismatch;
    if (zsimd.deflate.crc32(decomp_scratch[0..z_len]) != expected_crc) return error.DeflateChecksumMismatch;
    if (zsimd.deflate.adler32(decomp_scratch[0..z_len]) != expected_adler) return error.DeflateChecksumMismatch;
    if (!std.mem.eql(u8, decomp_scratch[0..z_len], corpus)) return error.DeflatePayloadMismatch;

    const s_len = try stdFlateDecompressFixed(compressed, decomp_scratch, toStdFlateContainer(container));

    if (s_len != corpus.len) return error.DeflateStdLengthMismatch;
    if (std.hash.Crc32.hash(decomp_scratch[0..s_len]) != expected_crc) return error.DeflateStdChecksumMismatch;
    if (std.hash.Adler32.hash(decomp_scratch[0..s_len]) != expected_adler) return error.DeflateStdChecksumMismatch;
    if (!std.mem.eql(u8, decomp_scratch[0..s_len], corpus)) return error.DeflateStdPayloadMismatch;
}

fn benchDeflateCorpus(gpa: std.mem.Allocator, io: std.Io, suffix: []const u8, corpus: []const u8) !void {
    const deflate = zsimd.deflate;
    const flate = std.compress.flate;
    const z_adler = deflate.adler32(corpus);
    const s_adler = std.hash.Adler32.hash(corpus);

    if (z_adler != s_adler) return error.Adler32ParityMismatch;

    const z_crc = deflate.crc32(corpus);
    const s_crc = std.hash.Crc32.hash(corpus);

    if (z_crc != s_crc) return error.Crc32ParityMismatch;

    const decomp_buf = try gpa.alloc(u8, corpus.len);

    defer gpa.free(decomp_buf);

    const comp_cap = @max(deflate.compressBound(corpus.len, .gzip), corpus.len + corpus.len / 2 + 4096);
    const comp_buf = try gpa.alloc(u8, comp_cap);

    defer gpa.free(comp_buf);

    const window_buf = try gpa.alloc(u8, flate.max_window_len);

    defer gpa.free(window_buf);

    const raw_zsimd = try deflate.compress(gpa, corpus, .raw, 6);

    defer gpa.free(raw_zsimd);

    const zlib_zsimd = try deflate.compress(gpa, corpus, .zlib, 6);

    defer gpa.free(zlib_zsimd);

    const gzip_zsimd = try deflate.compress(gpa, corpus, .gzip, 6);

    defer gpa.free(gzip_zsimd);

    const containers = [_]struct {
        name: []const u8,
        container: deflate.Container,
        compressed: []const u8,
    }{
        .{ .name = "inflate_raw", .container = .raw, .compressed = raw_zsimd },
        .{ .name = "inflate_zlib", .container = .zlib, .compressed = zlib_zsimd },
        .{ .name = "inflate_gzip", .container = .gzip, .compressed = gzip_zsimd },
    };

    for (containers) |item| {
        try verifyDeflateRoundtripPair(corpus, z_crc, z_adler, item.compressed, item.container, decomp_buf);

        const std_len = try stdFlateCompressFixed(
            corpus,
            comp_buf,
            window_buf,
            toStdFlateContainer(item.container),
            .level_6,
        );

        try verifyDeflateRoundtripPair(corpus, z_crc, z_adler, comp_buf[0..std_len], item.container, decomp_buf);
    }

    const CompSpec = struct {
        name: []const u8,
        container: deflate.Container,
        level: i32,
        std_opts: flate.Compress.Options,
    };

    const comp_specs = [_]CompSpec{
        .{ .name = "deflate_l1", .container = .raw, .level = 1, .std_opts = .level_1 },
        .{ .name = "deflate_l6", .container = .raw, .level = 6, .std_opts = .level_6 },
        .{ .name = "deflate_l9", .container = .raw, .level = 9, .std_opts = .level_9 },
        .{ .name = "gzip_l6", .container = .gzip, .level = 6, .std_opts = .level_6 },
    };

    for (comp_specs) |spec| {
        const z_len = try deflate.compressInto(corpus, comp_buf, spec.container, spec.level);

        try verifyDeflateRoundtripPair(corpus, z_crc, z_adler, comp_buf[0..z_len], spec.container, decomp_buf);

        const s_len = try stdFlateCompressFixed(
            corpus,
            comp_buf,
            window_buf,
            toStdFlateContainer(spec.container),
            spec.std_opts,
        );

        try verifyDeflateRoundtripPair(corpus, z_crc, z_adler, comp_buf[0..s_len], spec.container, decomp_buf);
    }

    const SliceCtx = struct { s: []const u8 };

    const checksum_suffix = if (suffix.len == 0) "_1mb" else suffix;

    {
        const adler_name = try std.fmt.allocPrint(gpa, "adler32{s}", .{checksum_suffix});

        defer gpa.free(adler_name);

        const z_res = try runBench(io, corpus.len, SliceCtx{ .s = corpus }, struct {
            fn f(c: SliceCtx) !u64 {
                return deflate.adler32(blackBoxSlice(c.s));
            }
        }.f);

        const s_res = try runBench(io, corpus.len, SliceCtx{ .s = corpus }, struct {
            fn f(c: SliceCtx) !u64 {
                return std.hash.Adler32.hash(blackBoxSlice(c.s));
            }
        }.f);

        const ratio = if (s_res.median_gbps > 0) z_res.median_gbps / s_res.median_gbps else 0;
        const note = try std.fmt.allocPrint(gpa, "ratio={d:.2}x", .{ratio});

        defer gpa.free(note);
        printRow("zsimd_adler32", adler_name, corpus.len, z_res, note);
        printRow("std_adler32", adler_name, corpus.len, s_res, "");
    }

    {
        const crc_name = try std.fmt.allocPrint(gpa, "crc32{s}", .{checksum_suffix});

        defer gpa.free(crc_name);

        const z_res = try runBench(io, corpus.len, SliceCtx{ .s = corpus }, struct {
            fn f(c: SliceCtx) !u64 {
                return deflate.crc32(blackBoxSlice(c.s));
            }
        }.f);

        const s_res = try runBench(io, corpus.len, SliceCtx{ .s = corpus }, struct {
            fn f(c: SliceCtx) !u64 {
                return std.hash.Crc32.hash(blackBoxSlice(c.s));
            }
        }.f);

        const ratio = if (s_res.median_gbps > 0) z_res.median_gbps / s_res.median_gbps else 0;
        const note = try std.fmt.allocPrint(gpa, "ratio={d:.2}x", .{ratio});

        defer gpa.free(note);
        printRow("zsimd_crc32", crc_name, corpus.len, z_res, note);
        printRow("std_crc32", crc_name, corpus.len, s_res, "");
    }

    const InflateCtx = struct {
        src: []const u8,
        dst: []u8,
        container: deflate.Container,
    };

    for (containers) |item| {
        const row_name = try std.fmt.allocPrint(gpa, "{s}{s}", .{ item.name, suffix });

        defer gpa.free(row_name);

        const ctx = InflateCtx{
            .src = item.compressed,
            .dst = decomp_buf,
            .container = item.container,
        };

        const z_res = try runBench(io, corpus.len, ctx, struct {
            fn f(c: InflateCtx) !u64 {
                return try deflate.decompressInto(
                    blackBoxSlice(c.src),
                    blackBoxMutSlice(c.dst),
                    c.container,
                );
            }
        }.f);

        const s_res = try runBench(io, corpus.len, ctx, struct {
            fn f(c: InflateCtx) !u64 {
                return try stdFlateDecompressFixed(
                    blackBoxSlice(c.src),
                    blackBoxMutSlice(c.dst),
                    toStdFlateContainer(c.container),
                );
            }
        }.f);

        const ratio = if (s_res.median_gbps > 0) z_res.median_gbps / s_res.median_gbps else 0;
        const note = try std.fmt.allocPrint(gpa, "ratio={d:.2}x", .{ratio});

        defer gpa.free(note);
        printRow("zsimd_inflate", row_name, corpus.len, z_res, note);
        printRow("std_inflate", row_name, corpus.len, s_res, "");
    }

    const DeflateCtx = struct {
        src: []const u8,
        dst: []u8,
        window: []u8,
        container: deflate.Container,
        level: i32,
        std_opts: flate.Compress.Options,
    };

    for (comp_specs) |spec| {
        const row_name = try std.fmt.allocPrint(gpa, "{s}{s}", .{ spec.name, suffix });

        defer gpa.free(row_name);

        const z_out_len = try deflate.compressInto(corpus, comp_buf, spec.container, spec.level);

        const s_out_len = try stdFlateCompressFixed(
            corpus,
            comp_buf,
            window_buf,
            toStdFlateContainer(spec.container),
            spec.std_opts,
        );

        const ctx = DeflateCtx{
            .src = corpus,
            .dst = comp_buf,
            .window = window_buf,
            .container = spec.container,
            .level = spec.level,
            .std_opts = spec.std_opts,
        };

        const z_res = try runBench(io, corpus.len, ctx, struct {
            fn f(c: DeflateCtx) !u64 {
                return try deflate.compressInto(
                    blackBoxSlice(c.src),
                    blackBoxMutSlice(c.dst),
                    c.container,
                    c.level,
                );
            }
        }.f);

        const s_res = try runBench(io, corpus.len, ctx, struct {
            fn f(c: DeflateCtx) !u64 {
                return try stdFlateCompressFixed(
                    blackBoxSlice(c.src),
                    blackBoxMutSlice(c.dst),
                    blackBoxMutSlice(c.window),
                    toStdFlateContainer(c.container),
                    c.std_opts,
                );
            }
        }.f);

        const ratio = if (s_res.median_gbps > 0) z_res.median_gbps / s_res.median_gbps else 0;
        const corpus_f: f64 = @floatFromInt(corpus.len);
        const z_pct: f64 = 100.0 * @as(f64, @floatFromInt(z_out_len)) / corpus_f;
        const s_pct: f64 = 100.0 * @as(f64, @floatFromInt(s_out_len)) / corpus_f;

        const note = try std.fmt.allocPrint(
            gpa,
            "ratio={d:.2}x out_zsimd={d}B ({d:.1}%) vs std={d}B ({d:.1}%)",
            .{ ratio, z_out_len, z_pct, s_out_len, s_pct },
        );

        defer gpa.free(note);
        printRow("zsimd_deflate", row_name, corpus.len, z_res, note);
        printRow("std_deflate", row_name, corpus.len, s_res, "");
    }
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;

    var examples_dir: []const u8 = if (bench_config.examples_dir.len > 0)
        bench_config.examples_dir

    else
        default_examples_dir;

    var zx_corpus_dir: []const u8 = bench_config.zx_corpus_dir;
    var only_csv = false;
    var only_roaring = false;
    var only_deflate = false;
    var only_regex = false;
    var only_mem = false;
    var args_it = try init.minimal.args.iterateAllocator(gpa);

    defer args_it.deinit();

    _ = args_it.next();

    while (args_it.next()) |arg| {
        if (std.mem.eql(u8, arg, "--examples-dir")) {
            if (args_it.next()) |val| examples_dir = val;
        } else if (std.mem.eql(u8, arg, "--zx-corpus")) {
            if (args_it.next()) |val| zx_corpus_dir = val;
        } else if (std.mem.eql(u8, arg, "--only-csv")) {
            only_csv = true;
        } else if (std.mem.eql(u8, arg, "--only-roaring")) {
            only_roaring = true;
        } else if (std.mem.eql(u8, arg, "--only-deflate")) {
            only_deflate = true;
        } else if (std.mem.eql(u8, arg, "--only-regex")) {
            only_regex = true;
        } else if (std.mem.eql(u8, arg, "--only-mem")) {
            only_mem = true;
        }
    }

    const feat = cpu.detectRuntime();

    std.debug.print("zsimd CPU runtime: arch={s} tier={s} neon={} pclmul={}\n", .{
        @tagName(feat.arch),
        feat.bestTier().name(),
        feat.neon,
        feat.pclmulqdq,
    });

    if (!only_csv and !only_roaring and !only_deflate and !only_regex and !only_mem) {
    const tw_path = try std.fmt.allocPrint(gpa, "{s}/twitter.json", .{examples_dir});

    defer gpa.free(tw_path);

    const can_path = try std.fmt.allocPrint(gpa, "{s}/canada.json", .{examples_dir});

    defer gpa.free(can_path);

    const gsoc_path = try std.fmt.allocPrint(gpa, "{s}/gsoc-2018.json", .{examples_dir});

    defer gpa.free(gsoc_path);

    const tw = try std.Io.Dir.cwd().readFileAlloc(io, tw_path, gpa, .limited(32 * 1024 * 1024));

    defer gpa.free(tw);

    const can = try std.Io.Dir.cwd().readFileAlloc(io, can_path, gpa, .limited(32 * 1024 * 1024));

    defer gpa.free(can);

    const gsoc = try std.Io.Dir.cwd().readFileAlloc(io, gsoc_path, gpa, .limited(32 * 1024 * 1024));

    defer gpa.free(gsoc);

    var cjk_list: std.ArrayList(u8) = .empty;

    defer cjk_list.deinit(gpa);

    const cjk_chunk = "编译原理与数据流优化_Compiler_🚀_1234567890_αβγδ_日本語テスト\n";

    while (cjk_list.items.len < 1024 * 1024) try cjk_list.appendSlice(gpa, cjk_chunk);

    const cjk = cjk_list.items;
    const SliceCtx = struct { s: []const u8 };
    const CopyCtx = struct { src: []const u8, dst: []u8 };
    const U16Ctx = struct { src: []const u8, dst: []u16 };
    const U16ToU8Ctx = struct { src: []const u16, dst: []u8 };
    const U32Ctx = struct { src: []const u8, dst: []u32 };

    std.debug.print("\n--- Pure Zig SIMD: UTF & Base64 / Hex ---\n", .{});

    printRow("zsimd_utf", "validate_ascii_canada", can.len, try runBench(io, can.len, SliceCtx{ .s = can }, struct {
        fn f(c: SliceCtx) !u64 {
            return if (Utf.validateAscii(blackBoxSlice(c.s))) 1 else 0;
        }
    }.f), "");

    printRow("zsimd_utf", "validate_utf8_canada", can.len, try runBench(io, can.len, SliceCtx{ .s = can }, struct {
        fn f(c: SliceCtx) !u64 {
            return if (Utf.validateUtf8(blackBoxSlice(c.s))) 1 else 0;
        }
    }.f), "");

    printRow("zsimd_utf", "validate_utf8_twitter", tw.len, try runBench(io, tw.len, SliceCtx{ .s = tw }, struct {
        fn f(c: SliceCtx) !u64 {
            return if (Utf.validateUtf8(blackBoxSlice(c.s))) 1 else 0;
        }
    }.f), "");

    printRow("zsimd_utf", "validate_utf8_cjk_1mb", cjk.len, try runBench(io, cjk.len, SliceCtx{ .s = cjk }, struct {
        fn f(c: SliceCtx) !u64 {
            return if (Utf.validateUtf8(blackBoxSlice(c.s))) 1 else 0;
        }
    }.f), "");

    printRow("stdlib_utf", "validate_utf8_twitter", tw.len, try runBench(io, tw.len, SliceCtx{ .s = tw }, struct {
        fn f(c: SliceCtx) !u64 {
            return if (std.unicode.utf8ValidateSlice(blackBoxSlice(c.s))) 1 else 0;
        }
    }.f), "");

    printRow("stdlib_utf", "validate_utf8_cjk_1mb", cjk.len, try runBench(io, cjk.len, SliceCtx{ .s = cjk }, struct {
        fn f(c: SliceCtx) !u64 {
            return if (std.unicode.utf8ValidateSlice(blackBoxSlice(c.s))) 1 else 0;
        }
    }.f), "");

    printRow("zsimd_utf", "count_utf8_twitter", tw.len, try runBench(io, tw.len, SliceCtx{ .s = tw }, struct {
        fn f(c: SliceCtx) !u64 {
            return Utf.countUtf8(blackBoxSlice(c.s));
        }
    }.f), "");

    printRow("zsimd_utf", "count_utf16_twitter", tw.len, try runBench(io, tw.len, SliceCtx{ .s = tw }, struct {
        fn f(c: SliceCtx) !u64 {
            return Utf.countUtf16FromUtf8(blackBoxSlice(c.s));
        }
    }.f), "");

    {
        const out_can = try gpa.alloc(u16, can.len + 16);

        defer gpa.free(out_can);

        printRow("zsimd_utf", "utf8_to_utf16_canada", can.len, try runBench(io, can.len, U16Ctx{ .src = can, .dst = out_can }, struct {
            fn f(c: U16Ctx) !u64 {
                return try Utf.utf8ToUtf16Le(blackBoxSlice(c.src), c.dst);
            }
        }.f), "");

        const out_cjk = try gpa.alloc(u16, cjk.len + 16);

        defer gpa.free(out_cjk);

        const w16 = try Utf.utf8ToUtf16Le(cjk, out_cjk);

        printRow("zsimd_utf", "utf8_to_utf16_cjk", cjk.len, try runBench(io, cjk.len, U16Ctx{ .src = cjk, .dst = out_cjk }, struct {
            fn f(c: U16Ctx) !u64 {
                return try Utf.utf8ToUtf16Le(blackBoxSlice(c.src), c.dst);
            }
        }.f), "");

        const back_cjk = try gpa.alloc(u8, w16 * 3 + 16);

        defer gpa.free(back_cjk);

        printRow("zsimd_utf", "utf16_to_utf8_cjk", w16 * 2, try runBench(io, w16 * 2, U16ToU8Ctx{ .src = out_cjk[0..w16], .dst = back_cjk }, struct {
            fn f(c: U16ToU8Ctx) !u64 {
                return try Utf.utf16LeToUtf8(c.src, blackBoxMutSlice(c.dst));
            }
        }.f), "");

        const out32 = try gpa.alloc(u32, can.len + 16);

        defer gpa.free(out32);

        printRow("zsimd_utf", "utf8_to_utf32_canada", can.len, try runBench(io, can.len, U32Ctx{ .src = can, .dst = out32 }, struct {
            fn f(c: U32Ctx) !u64 {
                return try Utf.utf8ToUtf32(blackBoxSlice(c.src), c.dst);
            }
        }.f), "");
    }

    {
        const bin = try gpa.alloc(u8, 1024 * 1024);

        defer gpa.free(bin);

        var rng: u64 = 0x1122334455667788;
        var i: usize = 0;

        while (i < bin.len) : (i += 8) {
            const v = splitmix64(&rng);

            @memcpy(bin[i..][0..8], std.mem.asBytes(&v));
        }

        const b64_buf = try gpa.alloc(u8, zsimd.encoding.base64EncodeLen(bin.len) + 64);

        defer gpa.free(b64_buf);

        const enc = try Enc.base64Encode(bin, b64_buf, false);
        const dec_buf = try gpa.alloc(u8, bin.len + 64);

        defer gpa.free(dec_buf);

        printRow("zsimd_b64", "encode_1mb", bin.len, try runBench(io, bin.len, CopyCtx{ .src = bin, .dst = b64_buf }, struct {
            fn f(c: CopyCtx) !u64 {
                return (try Enc.base64Encode(blackBoxSlice(c.src), c.dst, false)).len;
            }
        }.f), "");

        printRow("stdlib_b64", "encode_1mb", bin.len, try runBench(io, bin.len, CopyCtx{ .src = bin, .dst = b64_buf }, struct {
            fn f(c: CopyCtx) !u64 {
                return std.base64.standard.Encoder.encode(c.dst, blackBoxSlice(c.src)).len;
            }
        }.f), "");

        printRow("zsimd_b64", "decode_1mb", enc.len, try runBench(io, enc.len, CopyCtx{ .src = enc, .dst = dec_buf }, struct {
            fn f(c: CopyCtx) !u64 {
                return (try Enc.base64Decode(blackBoxSlice(c.src), c.dst, false)).len;
            }
        }.f), "");

        printRow("stdlib_b64", "decode_1mb", enc.len, try runBench(io, enc.len, CopyCtx{ .src = enc, .dst = dec_buf }, struct {
            fn f(c: CopyCtx) !u64 {
                const s = blackBoxSlice(c.src);
                const len = try std.base64.standard.Decoder.calcSizeForSlice(s);

                try std.base64.standard.Decoder.decode(c.dst[0..len], s);

                return len;
            }
        }.f), "");

        const hex_buf = try gpa.alloc(u8, bin.len * 2 + 16);

        defer gpa.free(hex_buf);

        const hex_s = try Enc.hexEncode(bin, hex_buf, false);

        printRow("zsimd_hex", "hex_encode_1mb", bin.len, try runBench(io, bin.len, CopyCtx{ .src = bin, .dst = hex_buf }, struct {
            fn f(c: CopyCtx) !u64 {
                return (try Enc.hexEncode(blackBoxSlice(c.src), c.dst, false)).len;
            }
        }.f), "");

        printRow("zsimd_hex", "hex_decode_2mb", hex_s.len, try runBench(io, hex_s.len, CopyCtx{ .src = hex_s, .dst = dec_buf }, struct {
            fn f(c: CopyCtx) !u64 {
                return (try Enc.hexDecode(blackBoxSlice(c.src), c.dst)).len;
            }
        }.f), "");
    }

    std.debug.print("\n--- Pure Zig SIMD: StringZilla Primitives ---\n", .{});
    {
        printRow("zsimd_bytes", "count_newlines_gsoc", gsoc.len, try runBench(io, gsoc.len, SliceCtx{ .s = gsoc }, struct {
            fn f(c: SliceCtx) !u64 {
                return Bytes.countScalar(blackBoxSlice(c.s), '\n');
            }
        }.f), "");

        const line_offsets = try gpa.alloc(u32, 200_000);

        defer gpa.free(line_offsets);

        const LineCtx = struct { s: []const u8, out: []u32 };

        printRow("zsimd_bytes", "build_line_offsets_gsoc", gsoc.len, try runBench(io, gsoc.len, LineCtx{ .s = gsoc, .out = line_offsets }, struct {
            fn f(c: LineCtx) !u64 {
                return Bytes.buildLineOffsets(blackBoxSlice(c.s), '\n', c.out);
            }
        }.f), "");

        const FindSubCtx = struct { s: []const u8, n: []const u8 };

        printRow("zsimd_bytes", "find_substr_gsoc_miss", gsoc.len, try runBench(io, gsoc.len, FindSubCtx{ .s = gsoc, .n = "\x01\x02zxc_never_exists" }, struct {
            fn f(c: FindSubCtx) !u64 {
                return Bytes.indexOf(blackBoxSlice(c.s), 0, c.n) orelse 0;
            }
        }.f), "");

        printRow("stdlib_mem", "find_substr_gsoc_miss", gsoc.len, try runBench(io, gsoc.len, FindSubCtx{ .s = gsoc, .n = "\x01\x02zxc_never_exists" }, struct {
            fn f(c: FindSubCtx) !u64 {
                return std.mem.indexOf(u8, blackBoxSlice(c.s), c.n) orelse 0;
            }
        }.f), "");

        const tw_needle = "\"is_translator\"";

        printRow("zsimd_bytes", "find_substr_twitter_all", tw.len, try runBench(io, tw.len, FindSubCtx{ .s = tw, .n = tw_needle }, struct {
            fn f(c: FindSubCtx) !u64 {
                const hay = blackBoxSlice(c.s);
                var pos: usize = 0;
                var cnt: u64 = 0;

                while (Bytes.indexOf(hay, pos, c.n)) |idx| {
                    cnt += 1;
                    pos = idx + c.n.len;
                }

                return cnt;
            }
        }.f), "");

        printRow("stdlib_mem", "find_substr_twitter_all", tw.len, try runBench(io, tw.len, FindSubCtx{ .s = tw, .n = tw_needle }, struct {
            fn f(c: FindSubCtx) !u64 {
                const hay = blackBoxSlice(c.s);
                var pos: usize = 0;
                var cnt: u64 = 0;

                while (std.mem.indexOfPos(u8, hay, pos, c.n)) |idx| {
                    cnt += 1;
                    pos = idx + c.n.len;
                }

                return cnt;
            }
        }.f), "");

        const bset = zsimd.bytes.ByteSet.init("{}[]:,");
        const BSetCtx = struct { s: []const u8, set: *const zsimd.bytes.ByteSet };

        printRow("zsimd_bytes", "find_byteset_twitter", tw.len, try runBench(io, tw.len, BSetCtx{ .s = tw, .set = &bset }, struct {
            fn f(c: BSetCtx) !u64 {
                const hay = blackBoxSlice(c.s);
                var pos: usize = 0;
                var cnt: u64 = 0;

                while (Bytes.findAnyBitset(hay, pos, c.set)) |idx| {
                    cnt += 1;
                    pos = idx + 1;
                }

                return cnt;
            }
        }.f), "");

        const lower_dst = try gpa.alloc(u8, tw.len);

        defer gpa.free(lower_dst);

        printRow("zsimd_bytes", "to_lower_ascii_twitter", tw.len, try runBench(io, tw.len, CopyCtx{ .src = tw, .dst = lower_dst }, struct {
            fn f(c: CopyCtx) !u64 {
                return Bytes.toLowerAscii(blackBoxSlice(c.src), c.dst).len;
            }
        }.f), "");
    }

    std.debug.print("\n--- Pure Zig SIMD: rapidhash & SWAR Keywords ---\n", .{});
    {
        const hbuf = try gpa.alloc(u8, 1024 * 1024);

        defer gpa.free(hbuf);

        var rng: u64 = 0xabcdef0123456789;
        var i: usize = 0;

        while (i < hbuf.len) : (i += 8) {
            const v = splitmix64(&rng);

            @memcpy(hbuf[i..][0..8], std.mem.asBytes(&v));
        }

        const HashCtx = struct { s: []const u8, klen: usize };

        for ([_]usize{ 8, 16, 32 }) |klen| {
            const label = switch (klen) {
                8 => "short_8B",
                16 => "short_16B",
                else => "short_32B",
            };

            printRow("zsimd_hash", label, 65536, try runBench(io, 65536, HashCtx{ .s = hbuf, .klen = klen }, struct {
                fn f(c: HashCtx) !u64 {
                    const ptr = blackBoxPtr([*]const u8, c.s.ptr);
                    const count = 65536 / c.klen;
                    var acc: u64 = 0;

                    for (0..count) |idx| {
                        const h = hash.rapidhash(ptr[idx * c.klen ..][0..c.klen]);

                        std.mem.doNotOptimizeAway(&h);

                        acc ^= h;
                    }

                    return acc;
                }
            }.f), "");
        }

        printRow("stdlib_wyhash", "short_16B", 65536, try runBench(io, 65536, SliceCtx{ .s = hbuf }, struct {
            fn f(c: SliceCtx) !u64 {
                const ptr = blackBoxPtr([*]const u8, c.s.ptr);
                const count = 65536 / 16;
                var acc: u64 = 0;

                for (0..count) |idx| {
                    const h = std.hash.Wyhash.hash(0, ptr[idx * 16 ..][0..16]);

                    std.mem.doNotOptimizeAway(&h);

                    acc ^= h;
                }

                return acc;
            }
        }.f), "");

        printRow("zsimd_hash", "bulk_64kb", 65536, try runBench(io, 65536, SliceCtx{ .s = hbuf[0..65536] }, struct {
            fn f(c: SliceCtx) !u64 {
                return hash.rapidhash(blackBoxSlice(c.s));
            }
        }.f), "");

        printRow("zsimd_hash", "bulk_1mb", hbuf.len, try runBench(io, hbuf.len, SliceCtx{ .s = hbuf }, struct {
            fn f(c: SliceCtx) !u64 {
                return hash.rapidhash(blackBoxSlice(c.s));
            }
        }.f), "");

        printRow("stdlib_wyhash", "bulk_1mb", hbuf.len, try runBench(io, hbuf.len, SliceCtx{ .s = hbuf }, struct {
            fn f(c: SliceCtx) !u64 {
                return std.hash.Wyhash.hash(0, blackBoxSlice(c.s));
            }
        }.f), "");

        // SWAR keywords benchmark (65,536 mixed tokens in flat 16B padded arena)
        const kw_samples = [_][]const u8{
            "const",    "fn",       "return",   "struct",   "switch",   "if",
            "else",     "comptime", "myIdent1", "fooBar",   "varName",  "import",
            "export",   "inline",   "while",    "continue",
        };

        const num_toks: usize = 4096;
        const tok_buf = try gpa.alloc(u8, num_toks * 16);

        defer gpa.free(tok_buf);

        var tok_lens = try gpa.alloc(u8, num_toks);

        defer gpa.free(tok_lens);

        var tot_kw_bytes: usize = 0;

        for (0..num_toks) |idx| {
            const w = kw_samples[(idx * 7 + 3) % kw_samples.len];

            @memset(tok_buf[idx * 16 ..][0..16], 0);
            @memcpy(tok_buf[idx * 16 ..][0..w.len], w);

            tok_lens[idx] = @intCast(w.len);
            tot_kw_bytes += w.len;
        }

        const KwCtx = struct { buf: []const u8, lens: []const u8 };

        printRow("zsimd_kw", "swar_keywords_4k", tot_kw_bytes, try runBench(io, tot_kw_bytes, KwCtx{ .buf = tok_buf, .lens = tok_lens }, struct {
            fn f(c: KwCtx) !u64 {
                const base = blackBoxPtr([*]const u8, c.buf.ptr);
                var acc: u64 = 0;

                for (0..c.lens.len) |idx| {
                    if (keywords.matchKeywordFast8(base + idx * 16, c.lens[idx])) |kw| {
                        acc +%= @intFromEnum(kw);
                    }
                }

                return acc;
            }
        }.f), "");

        printRow("zsimd_kw", "baseline_keywords_4k", tot_kw_bytes, try runBench(io, tot_kw_bytes, KwCtx{ .buf = tok_buf, .lens = tok_lens }, struct {
            fn f(c: KwCtx) !u64 {
                const base = blackBoxPtr([*]const u8, c.buf.ptr);
                var acc: u64 = 0;

                for (0..c.lens.len) |idx| {
                    if (keywords.matchKeywordBaseline((base + idx * 16)[0..c.lens[idx]])) |kw| {
                        acc +%= @intFromEnum(kw);
                    }
                }

                return acc;
            }
        }.f), "");
    }

    std.debug.print("\n--- Pure Zig SIMD: fast_float & Dragonbox ---\n", .{});
    {
        var toks: std.ArrayList([]const u8) = .empty;

        defer toks.deinit(gpa);

        var tok_bytes: usize = 0;
        var pos: usize = 0;

        while (pos < can.len) {
            const c = can[pos];

            if (c == '-' or (c >= '0' and c <= '9')) {
                const s = pos;

                while (pos < can.len) {
                    const ch = can[pos];

                    if ((ch >= '0' and ch <= '9') or ch == '-' or ch == '+' or ch == '.' or ch == 'e' or ch == 'E') {
                        pos += 1;
                    } else break;
                }

                try toks.append(gpa, can[s..pos]);

                tok_bytes += (pos - s);
            } else {
                pos += 1;
            }
        }

        const floats = try gpa.alloc(f64, toks.items.len);

        defer gpa.free(floats);

        for (toks.items, 0..) |t, idx| {
            floats[idx] = try float_parse.parseF64(t);
        }

        const ToksCtx = struct { items: []const []const u8 };
        const FloatsCtx = struct { items: []const f64 };
        const note_buf = try std.fmt.allocPrint(gpa, "n={d}", .{toks.items.len});

        defer gpa.free(note_buf);

        printRow("zsimd_float", "parse_canada_floats", tok_bytes, try runBench(io, tok_bytes, ToksCtx{ .items = toks.items }, struct {
            fn f(c: ToksCtx) !u64 {
                var acc: u64 = 0;

                for (c.items) |t| {
                    const v = try float_parse.parseF64(blackBoxSlice(t));

                    acc ^= @as(u64, @bitCast(v));
                }

                return acc;
            }
        }.f), note_buf);

        printRow("stdlib_float", "parse_canada_floats", tok_bytes, try runBench(io, tok_bytes, ToksCtx{ .items = toks.items }, struct {
            fn f(c: ToksCtx) !u64 {
                var acc: u64 = 0;

                for (c.items) |t| {
                    const v = try std.fmt.parseFloat(f64, blackBoxSlice(t));
                    acc ^= @as(u64, @bitCast(v));
                }

                return acc;
            }
        }.f), note_buf);

        printRow("zsimd_dbox", "format_canada_floats", tok_bytes, try runBench(io, tok_bytes, FloatsCtx{ .items = floats }, struct {
            fn f(c: FloatsCtx) !u64 {
                var out: [64]u8 = undefined;
                var total: u64 = 0;

                for (c.items) |v| {
                    total += dragonbox.f64ToChars(blackBoxPtr(f64, v), &out).len;
                }

                return total;
            }
        }.f), note_buf);

        printRow("stdlib_fmt", "format_canada_floats", tok_bytes, try runBench(io, tok_bytes, FloatsCtx{ .items = floats }, struct {
            fn f(c: FloatsCtx) !u64 {
                var out: [64]u8 = undefined;
                var total: u64 = 0;

                for (c.items) |v| {
                    const s = try std.fmt.bufPrint(&out, "{d}", .{blackBoxPtr(f64, v)});
                    total += s.len;
                }

                return total;
            }
        }.f), note_buf);
    }

    std.debug.print("\n--- Pure Zig SIMD: Vectorized PRNG (Xoshiro256++) ---\n", .{});

    {
        const rand_buf = try gpa.alloc(u8, 1024 * 1024);

        defer gpa.free(rand_buf);

        const Rng4Ctx = struct { gen: *prng.Xoshiro256PlusPlus4, buf: []u8 };
        const Rng8Ctx = struct { gen: *prng.Xoshiro256PlusPlus8, buf: []u8 };
        const RngStdCtx = struct { gen: *std.Random.Xoshiro256, buf: []u8 };
        var rng4 = prng.Xoshiro256PlusPlus4.init(0xdeadbeefcafebabe);
        var rng8 = prng.Xoshiro256PlusPlus8.init(0xdeadbeefcafebabe);
        var rng_std = std.Random.Xoshiro256.init(0xdeadbeefcafebabe);

        printRow("zsimd_prng", "xoshiro4x_fill_1mb", rand_buf.len, try runBench(io, rand_buf.len, Rng4Ctx{ .gen = &rng4, .buf = rand_buf }, struct {
            fn f(c: Rng4Ctx) !u64 {
                const dst = blackBoxMutSlice(c.buf);

                c.gen.fillBytes(dst);

                return dst[0] ^ dst[dst.len - 1];
            }
        }.f), "");

        printRow("zsimd_prng", "xoshiro8x_fill_1mb", rand_buf.len, try runBench(io, rand_buf.len, Rng8Ctx{ .gen = &rng8, .buf = rand_buf }, struct {
            fn f(c: Rng8Ctx) !u64 {
                const dst = blackBoxMutSlice(c.buf);

                c.gen.fillBytes(dst);

                return dst[0] ^ dst[dst.len - 1];
            }
        }.f), "");

        printRow("stdlib_prng", "xoshiro1x_fill_1mb", rand_buf.len, try runBench(io, rand_buf.len, RngStdCtx{ .gen = &rng_std, .buf = rand_buf }, struct {
            fn f(c: RngStdCtx) !u64 {
                const dst = blackBoxMutSlice(c.buf);

                c.gen.fill(dst);

                return dst[0] ^ dst[dst.len - 1];
            }
        }.f), "");
    }

    std.debug.print("\n--- Pure Zig SIMD: Compaction Lexer ---\n", .{});

    {
        const zx_src = try buildZxBenchBuffer(gpa, io, zx_corpus_dir);

        defer gpa.free(zx_src);

        var tokens: std.ArrayList(zsimd.lexer.Token) = try .initCapacity(gpa, zx_src.len / 4 + 16);

        defer tokens.deinit(gpa);

        var comments: std.ArrayList(zsimd.lexer.Span) = try .initCapacity(gpa, 16);

        defer comments.deinit(gpa);

        const parityCheck = struct {
            fn run(
                alloc: std.mem.Allocator,
                src: []const u8,
                toks: *std.ArrayList(zsimd.lexer.Token),
                cmts: *std.ArrayList(zsimd.lexer.Span),
                comptime use_simd: bool,
            ) !struct { diag: zsimd.lexer.Diagnostic, tokens_len: usize, comments_len: usize, checksum: u64 } {
                toks.clearRetainingCapacity();
                cmts.clearRetainingCapacity();

                const diag = if (use_simd)
                    try zsimd.lexer.lexSimdInto(alloc, src, toks, cmts)
                else
                    try zsimd.lexer.lexScalarInto(alloc, src, toks, cmts);

                return .{
                    .diag = diag,
                    .tokens_len = toks.items.len,
                    .comments_len = cmts.items.len,
                    .checksum = checksumLexResult(.{
                        .tokens = toks.items,
                        .comments = cmts.items,
                        .diagnostic = diag,
                    }),
                };
            }
        }.run;

        const simd_check = try parityCheck(gpa, zx_src, &tokens, &comments, true);
        const scalar_check = try parityCheck(gpa, zx_src, &tokens, &comments, false);

        if (simd_check.diag.kind != .none or
            scalar_check.diag.kind != .none or
            simd_check.tokens_len != scalar_check.tokens_len or
            simd_check.comments_len != scalar_check.comments_len or
            simd_check.checksum != scalar_check.checksum)
        {
            return error.LexerParityMismatch;
        }

        const lex_note = try std.fmt.allocPrint(gpa, "tok={d}", .{simd_check.tokens_len});

        defer gpa.free(lex_note);

        const LexCtx = struct {
            gpa: std.mem.Allocator,
            src: []const u8,
            tokens: *std.ArrayList(zsimd.lexer.Token),
            comments: *std.ArrayList(zsimd.lexer.Span),
        };

        const lex_ctx = LexCtx{
            .gpa = gpa,
            .src = zx_src,
            .tokens = &tokens,
            .comments = &comments,
        };

        const lexStep = struct {
            fn run(comptime use_simd: bool, c: LexCtx) !u64 {
                c.tokens.clearRetainingCapacity();
                c.comments.clearRetainingCapacity();

                const diag = if (use_simd)
                    try zsimd.lexer.lexSimdInto(c.gpa, blackBoxSlice(c.src), c.tokens, c.comments)
                else
                    try zsimd.lexer.lexScalarInto(c.gpa, blackBoxSlice(c.src), c.tokens, c.comments);

                if (diag.kind != .none) return error.UnexpectedLexerDiagnostic;

                return @as(u64, c.tokens.items.len) ^ (@as(u64, c.comments.items.len) << 32) ^ c.tokens.items[c.tokens.items.len - 1].span.start;
            }
        }.run;

        printRow("zsimd_lex", "compaction_zx_1mb", zx_src.len, try runBench(io, zx_src.len, lex_ctx, struct {
            fn f(c: LexCtx) !u64 {
                return lexStep(true, c);
            }
        }.f), lex_note);

        printRow("scalar_lex", "compaction_zx_1mb", zx_src.len, try runBench(io, zx_src.len, lex_ctx, struct {
            fn f(c: LexCtx) !u64 {
                return lexStep(false, c);
            }
        }.f), lex_note);
    }
    }

    if ((!only_roaring or only_csv) and !only_deflate and !only_regex and !only_mem) {
    std.debug.print("\n--- Pure Zig SIMD: RFC 4180 CSV (simdcsv) ---\n", .{});

    {
        const csv = zsimd.csv;
        const ScratchType = std.ArrayList(u32);
        const DocType = csv.CsvDocument;
        const csv_numeric = try buildCsvNumeric1Mb(gpa);

        defer gpa.free(csv_numeric);

        const csv_quoted = try buildCsvQuoted1Mb(gpa);

        defer gpa.free(csv_quoted);

        const csv_wide = try buildCsvWide1Mb(gpa);

        defer gpa.free(csv_wide);

        const Corpus = struct {
            name: []const u8,
            data: []const u8,
        };

        const corpora = [_]Corpus{
            .{ .name = "csv_numeric_1mb", .data = csv_numeric },
            .{ .name = "csv_quoted_1mb", .data = csv_quoted },
            .{ .name = "csv_wide_1mb", .data = csv_wide },
        };

        var simd_idx: std.ArrayList(u32) = try .initCapacity(gpa, 256 * 1024);

        defer simd_idx.deinit(gpa);

        var scalar_idx: std.ArrayList(u32) = try .initCapacity(gpa, 256 * 1024);

        defer scalar_idx.deinit(gpa);

        var scratch = csvInitValue(ScratchType, gpa);

        defer csvDeinitValue(gpa, &scratch);

        var simd_doc = csvInitValue(DocType, gpa);

        defer csvDeinitValue(gpa, &simd_doc);

        var scalar_doc = csvInitValue(DocType, gpa);

        defer csvDeinitValue(gpa, &scalar_doc);

        const IdxCtx = struct {
            gpa: std.mem.Allocator,
            src: []const u8,
            idx: *std.ArrayList(u32),
        };

        const ParseCtx = struct {
            gpa: std.mem.Allocator,
            src: []const u8,
            scratch: *ScratchType,
            doc: *DocType,
        };

        for (corpora) |corpus| {
            const opts: csv.Options = .{};

            simd_idx.clearRetainingCapacity();

            scalar_idx.clearRetainingCapacity();

            const simd_sum = try csv.indexCsvInto(gpa, corpus.data, opts, &simd_idx);
            const scalar_sum = try csv.indexCsvScalarInto(gpa, corpus.data, opts, &scalar_idx);

            if (simd_sum.count != scalar_sum.count or
                simd_sum.row_count != scalar_sum.row_count or
                simd_sum.has_quotes != scalar_sum.has_quotes or
                !std.mem.eql(u32, simd_idx.items, scalar_idx.items))
            {
                return error.CsvIndexParityMismatch;
            }

            csvClearValue(&scratch);
            csvClearValue(&simd_doc);
            csvClearValue(&scalar_doc);

            try csv.parseCsvInto(gpa, corpus.data, opts, &scratch, &simd_doc);
            try csv.parseCsvScalarInto(gpa, corpus.data, opts, &scalar_doc);

            if (simd_doc.rowCount() != scalar_doc.rowCount()) {
                return error.CsvRowCountMismatch;
            }

            for (0..simd_doc.rowCount()) |r| {
                const z_fields = simd_doc.rowFields(r);
                const s_fields = scalar_doc.rowFields(r);

                if (z_fields.len != s_fields.len) return error.CsvFieldCountMismatch;

                for (z_fields, s_fields) |z_ref, s_ref| {
                    if (!std.mem.eql(u8, simd_doc.fieldBytes(corpus.data, z_ref), scalar_doc.fieldBytes(corpus.data, s_ref))) {
                        return error.CsvFieldBytesMismatch;
                    }
                }
            }

            if (checksumCsvDoc(corpus.data, simd_doc) != checksumCsvDoc(corpus.data, scalar_doc)) {
                return error.CsvChecksumMismatch;
            }

            const note = try std.fmt.allocPrint(gpa, "rows={d}", .{simd_doc.rowCount()});

            defer gpa.free(note);

            const simd_idx_ctx = IdxCtx{ .gpa = gpa, .src = corpus.data, .idx = &simd_idx };
            const scalar_idx_ctx = IdxCtx{ .gpa = gpa, .src = corpus.data, .idx = &scalar_idx };

            const simd_idx_res = try runBench(io, corpus.data.len, simd_idx_ctx, struct {
                fn f(c: IdxCtx) !u64 {
                    c.idx.clearRetainingCapacity();

                    const sum = try zsimd.csv.indexCsvInto(c.gpa, blackBoxSlice(c.src), .{}, c.idx);
                    const tail: u64 = if (c.idx.items.len > 0) c.idx.items[c.idx.items.len - 1] else 0;

                    return @as(u64, sum.count) ^ (@as(u64, sum.row_count) << 32) ^ tail;
                }
            }.f);

            printRow("zsimd_csv_idx", corpus.name, corpus.data.len, simd_idx_res, note);

            const scalar_idx_res = try runBench(io, corpus.data.len, scalar_idx_ctx, struct {
                fn f(c: IdxCtx) !u64 {
                    c.idx.clearRetainingCapacity();

                    const sum = try zsimd.csv.indexCsvScalarInto(c.gpa, blackBoxSlice(c.src), .{}, c.idx);
                    const tail: u64 = if (c.idx.items.len > 0) c.idx.items[c.idx.items.len - 1] else 0;

                    return @as(u64, sum.count) ^ (@as(u64, sum.row_count) << 32) ^ tail;
                }
            }.f);

            printRow("scalar_csv_idx", corpus.name, corpus.data.len, scalar_idx_res, note);

            const simd_parse_ctx = ParseCtx{ .gpa = gpa, .src = corpus.data, .scratch = &scratch, .doc = &simd_doc };
            const scalar_parse_ctx = ParseCtx{ .gpa = gpa, .src = corpus.data, .scratch = &scratch, .doc = &scalar_doc };

            const simd_parse_res = try runBench(io, corpus.data.len, simd_parse_ctx, struct {
                fn f(c: ParseCtx) !u64 {
                    csvClearValue(c.scratch);
                    csvClearValue(c.doc);

                    const src = blackBoxSlice(c.src);

                    try zsimd.csv.parseCsvInto(c.gpa, src, .{}, c.scratch, c.doc);

                    const rows = c.doc.rowCount();
                    const first_cols: u64 = if (rows > 0) c.doc.rowFields(0).len else 0;

                    return @as(u64, rows) ^ (first_cols << 32);
                }
            }.f);

            printRow("zsimd_csv_parse", corpus.name, corpus.data.len, simd_parse_res, note);

            const scalar_parse_res = try runBench(io, corpus.data.len, scalar_parse_ctx, struct {
                fn f(c: ParseCtx) !u64 {
                    csvClearValue(c.doc);

                    const src = blackBoxSlice(c.src);

                    try zsimd.csv.parseCsvScalarInto(c.gpa, src, .{}, c.doc);

                    const rows = c.doc.rowCount();
                    const first_cols: u64 = if (rows > 0) c.doc.rowFields(0).len else 0;

                    return @as(u64, rows) ^ (first_cols << 32);
                }
            }.f);

            printRow("scalar_csv_parse", corpus.name, corpus.data.len, scalar_parse_res, note);

            std.debug.print("SUMMARY {s}: idx={d:.2}x  parse={d:.2}x\n", .{
                corpus.name,
                if (scalar_idx_res.median_gbps > 0) simd_idx_res.median_gbps / scalar_idx_res.median_gbps else 0,
                if (scalar_parse_res.median_gbps > 0) simd_parse_res.median_gbps / scalar_parse_res.median_gbps else 0,
            });
        }
    }
    }

    if ((!only_csv or only_roaring) and !only_deflate and !only_regex and !only_mem) {
        std.debug.print("\n--- Pure Zig SIMD: Roaring Bitmap ---\n", .{});

        const roaring = zsimd.roaring;
        const chunks: usize = 32;
        const universe_bytes: usize = chunks * 65536 / 8;
        var dense_a = roaringInitValue(roaring.RoaringBitmap);

        defer dense_a.deinit(gpa);

        var dense_b = roaringInitValue(roaring.RoaringBitmap);

        defer dense_b.deinit(gpa);

        var s_dense_a = roaringInitValue(roaring.ScalarBitSet);

        defer s_dense_a.deinit(gpa);

        var s_dense_b = roaringInitValue(roaring.ScalarBitSet);

        defer s_dense_b.deinit(gpa);

        var sparse_a = roaringInitValue(roaring.RoaringBitmap);

        defer sparse_a.deinit(gpa);

        var sparse_b = roaringInitValue(roaring.RoaringBitmap);

        defer sparse_b.deinit(gpa);

        var s_sparse_a = roaringInitValue(roaring.ScalarBitSet);

        defer s_sparse_a.deinit(gpa);

        var s_sparse_b = roaringInitValue(roaring.ScalarBitSet);

        defer s_sparse_b.deinit(gpa);

        var runs_a = roaringInitValue(roaring.RoaringBitmap);

        defer runs_a.deinit(gpa);

        var runs_b = roaringInitValue(roaring.RoaringBitmap);

        defer runs_b.deinit(gpa);

        var s_runs_a = roaringInitValue(roaring.ScalarBitSet);

        defer s_runs_a.deinit(gpa);

        var s_runs_b = roaringInitValue(roaring.ScalarBitSet);

        defer s_runs_b.deinit(gpa);

        var rng_a: u64 = 0x1234_5678_9abc_def0;
        var rng_b: u64 = 0xfedc_ba98_7654_3210;

        for (0..chunks) |k| {
            const base: u32 = @intCast(k * 65536);
            // 1. Dense (~50% density, non-run-compressible)
            var off_a: u32 = 0;

            while (off_a < 65536) {
                try roaringCallMut(dense_a.add(gpa, base + off_a));
                try roaringCallMut(s_dense_a.add(gpa, base + off_a));

                off_a += if ((splitmix64(&rng_a) & 1) == 0) 1 else 3;
            }

            var off_b: u32 = 1;

            while (off_b < 65536) {
                try roaringCallMut(dense_b.add(gpa, base + off_b));
                try roaringCallMut(s_dense_b.add(gpa, base + off_b));

                off_b += if ((splitmix64(&rng_b) & 1) == 0) 1 else 3;
            }

            // 2. Sparse (~128 elements per container, 50% overlap)
            for (0..128) |i| {
                const va = base + @as(u32, @intCast(i * 503 + 7));
                const vb = base + @as(u32, @intCast(if ((i & 1) == 0) i * 503 + 7 else i * 503 + 251));

                try roaringCallMut(sparse_a.add(gpa, va));
                try roaringCallMut(s_sparse_a.add(gpa, va));
                try roaringCallMut(sparse_b.add(gpa, vb));
                try roaringCallMut(s_sparse_b.add(gpa, vb));
            }

            // 3. Long contiguous runs across 32 containers
            try roaringCallMut(runs_a.addRange(gpa, base + 2000, base + 12000));
            try roaringCallMut(runs_a.addRange(gpa, base + 16000, base + 30000));
            try roaringCallMut(runs_a.addRange(gpa, base + 35000, base + 48000));
            try roaringCallMut(runs_a.addRange(gpa, base + 52000, base + 62000));
            try roaringCallMut(s_runs_a.addRange(gpa, base + 2000, base + 12000));
            try roaringCallMut(s_runs_a.addRange(gpa, base + 16000, base + 30000));
            try roaringCallMut(s_runs_a.addRange(gpa, base + 35000, base + 48000));
            try roaringCallMut(s_runs_a.addRange(gpa, base + 52000, base + 62000));
            try roaringCallMut(runs_b.addRange(gpa, base + 4000, base + 18000));
            try roaringCallMut(runs_b.addRange(gpa, base + 22000, base + 38000));
            try roaringCallMut(runs_b.addRange(gpa, base + 42000, base + 56000));
            try roaringCallMut(runs_b.addRange(gpa, base + 58000, base + 64000));
            try roaringCallMut(s_runs_b.addRange(gpa, base + 4000, base + 18000));
            try roaringCallMut(s_runs_b.addRange(gpa, base + 22000, base + 38000));
            try roaringCallMut(s_runs_b.addRange(gpa, base + 42000, base + 56000));
            try roaringCallMut(s_runs_b.addRange(gpa, base + 58000, base + 64000));
        }

        _ = try runs_a.runOptimize(gpa);
        _ = try runs_b.runOptimize(gpa);

        if (dense_a.containerKindForKey(0) != .bitmap or
            dense_b.containerKindForKey(0) != .bitmap or
            sparse_a.containerKindForKey(0) != .array or
            sparse_b.containerKindForKey(0) != .array or
            runs_a.containerKindForKey(0) != .run or
            runs_b.containerKindForKey(0) != .run)
        {
            return error.RoaringUnexpectedContainerKind;
        }

        try verifyRoaringPairParity(gpa, &dense_a, &dense_b, &s_dense_a, &s_dense_b);
        try verifyRoaringPairParity(gpa, &sparse_a, &sparse_b, &s_sparse_a, &s_sparse_b);
        try verifyRoaringPairParity(gpa, &sparse_a, &dense_b, &s_sparse_a, &s_dense_b);
        try verifyRoaringPairParity(gpa, &runs_a, &runs_b, &s_runs_a, &s_runs_b);
        try verifyRoaringPairParity(gpa, &runs_a, &dense_b, &s_runs_a, &s_dense_b);

        const dense_bytes_f: f64 = @floatFromInt(universe_bytes);
        const dense_used = dense_a.stats().bytes_used;
        const sparse_used = sparse_a.stats().bytes_used;
        const runs_used = runs_a.stats().bytes_used;

        std.debug.print(
            "Roaring footprint (universe=2097152 bits, dense_bitset={d} B): dense={d} B ({d:.2}x)  sparse={d} B ({d:.2}x)  runs={d} B ({d:.2}x)\n",
            .{
                universe_bytes,
                dense_used,
                dense_bytes_f / @as(f64, @floatFromInt(@max(dense_used, 1))),
                sparse_used,
                dense_bytes_f / @as(f64, @floatFromInt(@max(sparse_used, 1))),
                runs_used,
                dense_bytes_f / @as(f64, @floatFromInt(@max(runs_used, 1))),
            },
        );

        const PairCtx = struct {
            gpa: std.mem.Allocator,
            ra: *const roaring.RoaringBitmap,
            rb: *const roaring.RoaringBitmap,
            sa: *const roaring.ScalarBitSet,
            sb: *const roaring.ScalarBitSet,
        };

        const OpKind = enum { union_op, intersect_op };

        const Workload = struct {
            roaring_name: []const u8,
            scalar_name: []const u8,
            op: OpKind,
            ctx: PairCtx,
            extra_note: []const u8,
        };

        const runs_note = try std.fmt.allocPrint(gpa, "bytes={d}B ({d:.1}x vs 256KB)", .{
            runs_used,
            dense_bytes_f / @as(f64, @floatFromInt(@max(runs_used, 1))),
        });

        defer gpa.free(runs_note);

        const workloads = [_]Workload{
            .{
                .roaring_name = "roaring_dense_or",
                .scalar_name = "scalar_dense_or",
                .op = .union_op,
                .ctx = .{ .gpa = gpa, .ra = &dense_a, .rb = &dense_b, .sa = &s_dense_a, .sb = &s_dense_b },
                .extra_note = "",
            },
            .{
                .roaring_name = "roaring_dense_and",
                .scalar_name = "scalar_dense_and",
                .op = .intersect_op,
                .ctx = .{ .gpa = gpa, .ra = &dense_a, .rb = &dense_b, .sa = &s_dense_a, .sb = &s_dense_b },
                .extra_note = "",
            },
            .{
                .roaring_name = "roaring_sparse_and",
                .scalar_name = "scalar_sparse_and",
                .op = .intersect_op,
                .ctx = .{ .gpa = gpa, .ra = &sparse_a, .rb = &sparse_b, .sa = &s_sparse_a, .sb = &s_sparse_b },
                .extra_note = "",
            },
            .{
                .roaring_name = "roaring_sparse_or",
                .scalar_name = "scalar_sparse_or",
                .op = .union_op,
                .ctx = .{ .gpa = gpa, .ra = &sparse_a, .rb = &sparse_b, .sa = &s_sparse_a, .sb = &s_sparse_b },
                .extra_note = "",
            },
            .{
                .roaring_name = "roaring_sparse_dense_and",
                .scalar_name = "scalar_sparse_dense_and",
                .op = .intersect_op,
                .ctx = .{ .gpa = gpa, .ra = &sparse_a, .rb = &dense_b, .sa = &s_sparse_a, .sb = &s_dense_b },
                .extra_note = "",
            },
            .{
                .roaring_name = "roaring_sparse_dense_or",
                .scalar_name = "scalar_sparse_dense_or",
                .op = .union_op,
                .ctx = .{ .gpa = gpa, .ra = &sparse_a, .rb = &dense_b, .sa = &s_sparse_a, .sb = &s_dense_b },
                .extra_note = "",
            },
            .{
                .roaring_name = "roaring_runs_or",
                .scalar_name = "scalar_runs_or",
                .op = .union_op,
                .ctx = .{ .gpa = gpa, .ra = &runs_a, .rb = &runs_b, .sa = &s_runs_a, .sb = &s_runs_b },
                .extra_note = runs_note,
            },
            .{
                .roaring_name = "roaring_runs_and",
                .scalar_name = "scalar_runs_and",
                .op = .intersect_op,
                .ctx = .{ .gpa = gpa, .ra = &runs_a, .rb = &runs_b, .sa = &s_runs_a, .sb = &s_runs_b },
                .extra_note = runs_note,
            },
            .{
                .roaring_name = "roaring_runs_dense_or",
                .scalar_name = "scalar_runs_dense_or",
                .op = .union_op,
                .ctx = .{ .gpa = gpa, .ra = &runs_a, .rb = &dense_b, .sa = &s_runs_a, .sb = &s_dense_b },
                .extra_note = "",
            },
            .{
                .roaring_name = "roaring_runs_dense_and",
                .scalar_name = "scalar_runs_dense_and",
                .op = .intersect_op,
                .ctx = .{ .gpa = gpa, .ra = &runs_a, .rb = &dense_b, .sa = &s_runs_a, .sb = &s_dense_b },
                .extra_note = "",
            },
        };

        for (workloads) |w| {
            const r_res = switch (w.op) {
                .union_op => try runBench(io, universe_bytes, w.ctx, struct {
                    fn f(c: PairCtx) !u64 {
                        var out = try roaring.RoaringBitmap.unionOf(
                            c.gpa,
                            blackBoxPtr(*const roaring.RoaringBitmap, c.ra),
                            blackBoxPtr(*const roaring.RoaringBitmap, c.rb),
                        );

                        defer out.deinit(c.gpa);

                        return @intCast(out.cardinality());
                    }
                }.f),
                .intersect_op => try runBench(io, universe_bytes, w.ctx, struct {
                    fn f(c: PairCtx) !u64 {
                        var out = try roaring.RoaringBitmap.intersectOf(
                            c.gpa,
                            blackBoxPtr(*const roaring.RoaringBitmap, c.ra),
                            blackBoxPtr(*const roaring.RoaringBitmap, c.rb),
                        );

                        defer out.deinit(c.gpa);

                        return @intCast(out.cardinality());
                    }
                }.f),
            };

            const s_res = switch (w.op) {
                .union_op => try runBench(io, universe_bytes, w.ctx, struct {
                    fn f(c: PairCtx) !u64 {
                        var out = try roaring.ScalarBitSet.unionOf(
                            c.gpa,
                            blackBoxPtr(*const roaring.ScalarBitSet, c.sa),
                            blackBoxPtr(*const roaring.ScalarBitSet, c.sb),
                        );

                        defer out.deinit(c.gpa);

                        return @intCast(out.cardinality());
                    }
                }.f),
                .intersect_op => try runBench(io, universe_bytes, w.ctx, struct {
                    fn f(c: PairCtx) !u64 {
                        var out = try roaring.ScalarBitSet.intersectOf(
                            c.gpa,
                            blackBoxPtr(*const roaring.ScalarBitSet, c.sa),
                            blackBoxPtr(*const roaring.ScalarBitSet, c.sb),
                        );

                        defer out.deinit(c.gpa);

                        return @intCast(out.cardinality());
                    }
                }.f),
            };

            const ratio = if (s_res.median_gbps > 0) r_res.median_gbps / s_res.median_gbps else 0;

            const note = if (w.extra_note.len > 0)
                try std.fmt.allocPrint(gpa, "ratio={d:.2}x  {s}", .{ ratio, w.extra_note })
            else
                try std.fmt.allocPrint(gpa, "ratio={d:.2}x", .{ratio});

            defer gpa.free(note);
            printRow("zsimd_roaring", w.roaring_name, universe_bytes, r_res, note);
            printRow("scalar_bitset", w.scalar_name, universe_bytes, s_res, "");
        }

        const MixedCtx = struct {
            r_pairs: [5][2]*const roaring.RoaringBitmap,
            s_pairs: [5][2]*const roaring.ScalarBitSet,
        };

        const mixed_ctx = MixedCtx{
            .r_pairs = .{
                .{ &dense_a, &dense_b },
                .{ &sparse_a, &sparse_b },
                .{ &runs_a, &runs_b },
                .{ &sparse_a, &dense_b },
                .{ &runs_a, &dense_b },
            },
            .s_pairs = .{
                .{ &s_dense_a, &s_dense_b },
                .{ &s_sparse_a, &s_sparse_b },
                .{ &s_runs_a, &s_runs_b },
                .{ &s_sparse_a, &s_dense_b },
                .{ &s_runs_a, &s_dense_b },
            },
        };

        const mixed_bytes = universe_bytes * mixed_ctx.r_pairs.len;

        const r_card_res = try runBench(io, mixed_bytes, mixed_ctx, struct {
            fn f(c: MixedCtx) !u64 {
                var sum: u64 = 0;

                for (c.r_pairs) |pair| {
                    sum +%= roaring.RoaringBitmap.andCardinality(
                        blackBoxPtr(*const roaring.RoaringBitmap, pair[0]),
                        blackBoxPtr(*const roaring.RoaringBitmap, pair[1]),
                    );
                }

                return sum;
            }
        }.f);

        const s_card_res = try runBench(io, mixed_bytes, mixed_ctx, struct {
            fn f(c: MixedCtx) !u64 {
                var sum: u64 = 0;

                for (c.s_pairs) |pair| {
                    sum +%= @intCast(roaring.ScalarBitSet.andCardinality(
                        blackBoxPtr(*const roaring.ScalarBitSet, pair[0]),
                        blackBoxPtr(*const roaring.ScalarBitSet, pair[1]),
                    ));
                }

                return sum;
            }
        }.f);

        const card_ratio = if (s_card_res.median_gbps > 0) r_card_res.median_gbps / s_card_res.median_gbps else 0;
        const card_note = try std.fmt.allocPrint(gpa, "ratio={d:.2}x", .{card_ratio});

        defer gpa.free(card_note);
        printRow("zsimd_roaring", "roaring_and_card", mixed_bytes, r_card_res, card_note);
        printRow("scalar_bitset", "scalar_and_card", mixed_bytes, s_card_res, "");
    }

    if ((!only_csv and !only_roaring and !only_regex and !only_mem) or only_deflate) {
        std.debug.print("\n--- Pure Zig SIMD: DEFLATE / Zlib / Gzip (libdeflate-style) ---\n", .{});

        const mixed_corpus = try buildDeflateMixed1Mb(gpa);

        defer gpa.free(mixed_corpus);

        try benchDeflateCorpus(gpa, io, "", mixed_corpus);

        const can_path = try std.fmt.allocPrint(gpa, "{s}/canada.json", .{examples_dir});

        defer gpa.free(can_path);

        if (std.Io.Dir.cwd().readFileAlloc(io, can_path, gpa, .limited(32 * 1024 * 1024)) catch null) |can_buf| {
            defer gpa.free(can_buf);

            try benchDeflateCorpus(gpa, io, "_canada", can_buf);
        }

        std.debug.print("DEFLATE_ALL_PARITY_PASS=true\n", .{});
    }

    if ((!only_csv and !only_roaring and !only_deflate and !only_mem) or only_regex) {
        std.debug.print("\n--- Pure Zig SIMD: Vectorscan Shift-Mask Regex & Anti-ReDoS ---\n", .{});

        const log_corpus = try buildRegexLogCorpus(gpa, 1024 * 1024);

        defer gpa.free(log_corpus);

        const corpus_hash = fnv1a64(log_corpus);

        std.debug.print("regex_log_corpus bytes={d} fnv1a=0x{x:0>16}\n", .{ log_corpus.len, corpus_hash });

        const can_path = try std.fmt.allocPrint(gpa, "{s}/canada.json", .{examples_dir});

        defer gpa.free(can_path);

        const can_buf = std.Io.Dir.cwd().readFileAlloc(io, can_path, gpa, .limited(32 * 1024 * 1024)) catch null;

        defer if (can_buf) |b| gpa.free(b);

        const WorkSpec = struct {
            name: []const u8,
            pattern: []const u8,
            use_canada: bool = false,
        };

        const specs = [_]WorkSpec{
            .{ .name = "literal_rare_log", .pattern = "HTTP/1\\.1 503" },
            .{ .name = "literal_miss_log", .pattern = "NONEXISTENT_NEEDLE_XYZ_999" },
            .{ .name = "literal_canada", .pattern = "coordinates", .use_canada = true },
            .{ .name = "date_class_log", .pattern = "[0-9]{4}-[0-9]{2}-[0-9]{2}" },
            .{ .name = "email_extract_log", .pattern = "[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\\.[a-zA-Z]{2,}" },
            .{ .name = "ipv4_extract_log", .pattern = "(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\\.(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\\.(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\\.(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)" },
            .{ .name = "http_req_shift_mask", .pattern = "(?:GET|POST|PUT|DELETE) /[a-z0-9/_-]+ HTTP/1\\.[01]" },
            .{ .name = "multi_literal_8_log", .pattern = "(?:ERROR|FATAL|CRITICAL|PANIC|TIMEOUT|REFUSED|CORRUPT|OVERFLOW)" },
            .{ .name = "case_insensitive_sql", .pattern = "(?i)(?:select|insert|update|delete)\\s+[a-z_]+" },
        };

        const RegexCtx = struct {
            re: *const regex.Regex,
            hay: []const u8,
        };

        for (specs) |spec| {
            const hay = if (spec.use_canada) (can_buf orelse log_corpus) else log_corpus;
            var compiled = try regex.Regex.compile(gpa, spec.pattern, .{});

            defer compiled.deinit();

            const match_count = compiled.countMatches(hay);

            const res = try runBench(io, hay.len, RegexCtx{ .re = &compiled, .hay = hay }, struct {
                fn f(c: RegexCtx) !u64 {
                    return @intCast(c.re.countMatches(blackBoxSlice(c.hay)));
                }
            }.f);

            const note = try std.fmt.allocPrint(gpa, "matches={d} engine={s}", .{ match_count, @tagName(compiled.engineKind()) });

            defer gpa.free(note);
            printRow("zsimd_regex", spec.name, hay.len, res, note);
        }

        // Streaming Teddy8 / LimEx multi-pattern scan benchmark (8 alert keywords in 4 KiB chunks).
        const alert_pats = [_][]const u8{
            "ERROR",
            "FATAL",
            "CRITICAL",
            "PANIC",
            "TIMEOUT",
            "REFUSED",
            "CORRUPT",
            "OVERFLOW",
        };

        var alert_set = try regex.RegexSet.compile(gpa, &alert_pats, .{});

        defer alert_set.deinit();

        const set_hits = try gpa.alloc(regex.SetMatch, 65536);

        defer gpa.free(set_hits);

        const SetCtx = struct {
            set: *const regex.RegexSet,
            hay: []const u8,
            out: []regex.SetMatch,
        };

        const stream_count = blk: {
            var st = alert_set.initStream();
            var off: usize = 0;
            var total: usize = 0;

            while (off < log_corpus.len) {
                const end = @min(log_corpus.len, off + 4096);
                total += alert_set.scanStream(&st, log_corpus[off..end], set_hits);
                off = end;
            }

            total += alert_set.finishStream(&st, set_hits);

            break :blk total;
        };

        const stream_res = try runBench(io, log_corpus.len, SetCtx{ .set = &alert_set, .hay = log_corpus, .out = set_hits }, struct {
            fn f(c: SetCtx) !u64 {
                var st = c.set.initStream();
                var off: usize = 0;
                var total: usize = 0;
                const hay = blackBoxSlice(c.hay);

                while (off < hay.len) {
                    const end = @min(hay.len, off + 4096);

                    total += c.set.scanStream(&st, hay[off..end], c.out);
                    off = end;
                }

                total += c.set.finishStream(&st, c.out);

                return @intCast(total);
            }
        }.f);

        const stream_note = try std.fmt.allocPrint(gpa, "matches={d} chunk=4KiB", .{stream_count});

        defer gpa.free(stream_note);
        printRow("zsimd_regex", "stream_set_8kw_4k", log_corpus.len, stream_res, stream_note);

        // Anti-ReDoS O(N) verification benchmark on adversarial "^(a+)+$" against "a" x 26 + "!".
        var evil: [27]u8 = undefined;

        @memset(evil[0..26], 'a');

        evil[26] = '!';

        var redos_re = try regex.Regex.compile(gpa, "^(a+)+$", .{});

        defer redos_re.deinit();

        const redos_res = try runBench(io, evil.len, RegexCtx{ .re = &redos_re, .hay = &evil }, struct {
            fn f(c: RegexCtx) !u64 {
                return if (c.re.isMatch(blackBoxSlice(c.hay))) 1 else 0;
            }
        }.f);

        const redos_note = try std.fmt.allocPrint(gpa, "matches=0 engine={s} (anti-ReDoS)", .{@tagName(redos_re.engineKind())});

        defer gpa.free(redos_note);
        printRow("zsimd_regex", "redos_pathological", evil.len, redos_res, redos_note);
    }

    if ((!only_csv and !only_roaring and !only_deflate and !only_regex) or only_mem) {
        try mem_bench.run(gpa, io);
    }
}

fn fnv1a64(data: []const u8) u64 {
    var h: u64 = 14695981039346656037;

    for (data) |b| {
        h = (h ^ b) *% 1099511628211;
    }

    return h;
}

fn appendTwoDigits(out: *std.ArrayList(u8), gpa: std.mem.Allocator, val: u64) !void {
    try out.append(gpa, @intCast('0' + (val / 10) % 10));
    try out.append(gpa, @intCast('0' + val % 10));
}

fn appendTs(out: *std.ArrayList(u8), gpa: std.mem.Allocator, v1: u64) !void {
    try out.appendSlice(gpa, "2026-");
    try appendTwoDigits(out, gpa, 1 + (v1 % 12));
    try out.append(gpa, '-');
    try appendTwoDigits(out, gpa, 1 + ((v1 >> 8) % 28));
    try out.append(gpa, ' ');
    try appendTwoDigits(out, gpa, (v1 >> 16) % 24);
    try out.append(gpa, ':');
    try appendTwoDigits(out, gpa, (v1 >> 24) % 60);
    try out.append(gpa, ':');
    try appendTwoDigits(out, gpa, (v1 >> 32) % 60);
}

fn appendIp(out: *std.ArrayList(u8), gpa: std.mem.Allocator, sel: u64, v3: u64) !void {
    const prefixes = [_][]const u8{ "10.0.", "192.168.", "172.16." };

    try out.appendSlice(gpa, prefixes[sel % 3]);
    try out.print(gpa, "{d}.{d}", .{ v3 % 256, (v3 >> 8) % 256 });
}

fn buildRegexLogCorpus(gpa: std.mem.Allocator, target_bytes: usize) ![]u8 {
    const normal_levels = [_][]const u8{ "INFO", "DEBUG", "WARN" };

    const alert_levels = [_][]const u8{
        "ERROR", "FATAL", "CRITICAL", "PANIC", "TIMEOUT", "REFUSED", "CORRUPT", "OVERFLOW",
    };

    const http_targets = [_][]const u8{
        "GET /api/v1/users/",
        "POST /auth/token/",
        "PUT /items/item_",
        "DELETE /cache/key_",
    };

    const http_tails = [_][]const u8{
        " HTTP/1.1 200 ok_cached",
        " HTTP/1.0 201 token_issued",
        " HTTP/1.1 204 updated_ok",
        " HTTP/1.1 200 key_evicted",
    };

    var out: std.ArrayList(u8) = .empty;

    errdefer out.deinit(gpa);

    try out.ensureTotalCapacity(gpa, target_bytes + 256);

    var rng: u64 = 0x51a7c0de20260011;

    while (out.items.len < target_bytes) {
        const r = splitmix64(&rng) % 100;
        const v1 = splitmix64(&rng);
        const v2 = splitmix64(&rng);
        const v3 = splitmix64(&rng);

        if (r < 55) {
            try out.print(
                gpa,
                "trace worker=pool_alpha shard={d} seq={d} bytes={d} status=ok latency_us={d} msg=heartbeat_checkpoint_ok\n",
                .{ v1 % 64, v2 % 100000, 256 + (v3 % 4096), 10 + (v1 % 900) },
            );
        } else if (r < 70) {
            try appendTs(&out, gpa, v1);
            try out.print(gpa, " [{s}] client=", .{normal_levels[v2 % 3]});
            try appendIp(&out, gpa, v2 >> 8, v3);
            try out.appendSlice(gpa, " msg=packet_dispatched_to_upstream_node\n");
        } else if (r < 75) {
            try appendTs(&out, gpa, v1);

            try out.print(
                gpa,
                " [{s}] service=core_router code=500 reason=upstream_node_check_failed\n",
                .{alert_levels[v2 % 8]},
            );
        } else if (r < 77) {
            try appendTs(&out, gpa, v1);

            try out.print(
                gpa,
                " [WARN] {s}{d} HTTP/1.1 503 upstream_unavailable_retry\n",
                .{ http_targets[v2 % 4], v3 % 1000 },
            );
        } else if (r < 85) {
            try appendTs(&out, gpa, v1);

            try out.print(
                gpa,
                " [INFO] {s}{d}{s}\n",
                .{ http_targets[v2 % 4], v3 % 1000, http_tails[v2 % 4] },
            );
        } else if (r < 92) {
            try appendTs(&out, gpa, v1);
            try out.appendSlice(gpa, " [INFO] actor=");

            switch (v2 % 4) {
                0 => try out.print(gpa, "alice_{d}@corp-mail.example.com", .{v3 % 100}),
                1 => try out.print(gpa, "dev+ops{d}@matrix.org", .{v3 % 50}),
                2 => try out.print(gpa, "bob.smith{d}@eng-team.internal.net", .{v3 % 90}),
                else => try out.print(gpa, "svc.alerts-{d}@telemetry.zray.io", .{v3 % 30}),
            }

            try out.appendSlice(gpa, " action=profile_sync ip=");
            try appendIp(&out, gpa, v2 >> 8, v3);
            try out.appendSlice(gpa, " verified=true\n");
        } else {
            try out.print(gpa, "sql_exec shard={d} query=\"", .{v3 % 16});

            switch (v2 % 4) {
                0 => try out.print(gpa, "SELECT user_name FROM accounts WHERE id = {d};", .{v1 % 1000}),
                1 => try out.print(gpa, "insert into audit_log values ({d});", .{v1 % 1000}),
                2 => try out.print(gpa, "UPDATE session_state SET ok = 1 WHERE uid = {d};", .{v1 % 1000}),
                else => try out.print(gpa, "delete from stale_cache where ttl < {d};", .{v1 % 1000}),
            }

            try out.appendSlice(gpa, "\"\n");
        }
    }

    if (out.items.len > target_bytes) {
        out.shrinkRetainingCapacity(target_bytes);
    }

    if (out.items.len > 0) {
        out.items[out.items.len - 1] = '\n';
    }

    return out.toOwnedSlice(gpa);
}
