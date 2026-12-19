const std = @import("std");
const bench_entry = @import("bench_entry");
const zsimd = @import("zsimd");
const deflate = zsimd.deflate;
const flate = std.compress.flate;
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
        var last_val: u64 = 0;

        for (0..iters) |_| {
            last_val = try func(ctx);
            acc ^= last_val;
        }

        const e = nowNs(io);

        std.mem.doNotOptimizeAway(&acc);

        g_sink_u64 ^= acc;
        last_sum = last_val;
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
    std.debug.print("{s:<16}{s:<28}{d:>10} B  med={d:>6.3} GB/s  best={d:>6.3} GB/s  ({d:>8.2} us){s}{s}\n", .{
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

fn unwrapResult(raw: anytype) if (@typeInfo(@TypeOf(raw)) == .pointer and @typeInfo(@TypeOf(raw)).pointer.size == .one) @typeInfo(@TypeOf(raw)).pointer.child else @TypeOf(raw) {
    return if (@typeInfo(@TypeOf(raw)) == .pointer and @typeInfo(@TypeOf(raw)).pointer.size == .one) raw.* else raw;
}

fn zrayChecksum(arena: *std.heap.ArenaAllocator, op: u8, data: []const u8) !u32 {
    _ = arena.reset(.retain_capacity);

    const raw = unwrapResult(try bench_entry.execute(arena, .{
        .op = op,
        .data = data,
        .level = 0,
    }));

    return switch (raw) {
        .Checksum => |c| c,
        else => return error.UnexpectedBenchOutput,
    };
}

fn zrayBytes(arena: *std.heap.ArenaAllocator, op: u8, data: []const u8, level: i32) ![]const u8 {
    _ = arena.reset(.retain_capacity);

    const raw = unwrapResult(try bench_entry.execute(arena, .{
        .op = op,
        .data = data,
        .level = level,
    }));

    return switch (raw) {
        .Bytes => |b| b,
        else => return error.UnexpectedBenchOutput,
    };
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

fn toStdFlateContainer(c: deflate.Container) flate.Container {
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
    container: flate.Container,
    opts: flate.Compress.Options,
) !usize {
    var out_w: std.Io.Writer = .fixed(dst);
    var comp = try flate.Compress.init(&out_w, window_buf, container, opts);

    try comp.writer.writeAll(src);
    try comp.finish();

    return out_w.end;
}

fn stdFlateDecompressFixed(
    src: []const u8,
    dst: []u8,
    container: flate.Container,
) !usize {
    var in_r: std.Io.Reader = .fixed(src);
    var out_w: std.Io.Writer = .fixed(dst);
    var dec = flate.Decompress.init(&in_r, container, &.{});

    return try dec.reader.streamRemaining(&out_w);
}

fn verifyDeflateRoundtripPair(
    corpus: []const u8,
    expected_crc: u32,
    expected_adler: u32,
    compressed: []const u8,
    container: deflate.Container,
    decomp_scratch: []u8,
) !void {
    const z_len = try deflate.decompressInto(compressed, decomp_scratch, container);

    if (z_len != corpus.len) return error.DeflateLengthMismatch;
    if (deflate.crc32(decomp_scratch[0..z_len]) != expected_crc) return error.DeflateChecksumMismatch;
    if (deflate.adler32(decomp_scratch[0..z_len]) != expected_adler) return error.DeflateChecksumMismatch;
    if (!std.mem.eql(u8, decomp_scratch[0..z_len], corpus)) return error.DeflatePayloadMismatch;

    const s_len = try stdFlateDecompressFixed(compressed, decomp_scratch, toStdFlateContainer(container));

    if (s_len != corpus.len) return error.DeflateStdLengthMismatch;
    if (std.hash.Crc32.hash(decomp_scratch[0..s_len]) != expected_crc) return error.DeflateStdChecksumMismatch;
    if (std.hash.Adler32.hash(decomp_scratch[0..s_len]) != expected_adler) return error.DeflateStdChecksumMismatch;
    if (!std.mem.eql(u8, decomp_scratch[0..s_len], corpus)) return error.DeflateStdPayloadMismatch;
}

fn benchDeflateCorpus(
    gpa: std.mem.Allocator,
    io: std.Io,
    op_arena: *std.heap.ArenaAllocator,
    suffix: []const u8,
    corpus: []const u8,
    min_parity_ratio: *f64,
) !void {
    const z_adler = deflate.adler32(corpus);
    const s_adler = std.hash.Adler32.hash(corpus);
    const r_adler = try zrayChecksum(op_arena, 0, corpus);

    if (z_adler != s_adler or r_adler != z_adler) {
        std.debug.print("FAIL: adler32 parity mismatch on {s}: zray={x} zsimd={x} std={x}\n", .{ suffix, r_adler, z_adler, s_adler });

        return error.Adler32ParityMismatch;
    }

    const z_crc = deflate.crc32(corpus);
    const s_crc = std.hash.Crc32.hash(corpus);
    const r_crc = try zrayChecksum(op_arena, 1, corpus);

    if (z_crc != s_crc or r_crc != z_crc) {
        std.debug.print("FAIL: crc32 parity mismatch on {s}: zray={x} zsimd={x} std={x}\n", .{ suffix, r_crc, z_crc, s_crc });

        return error.Crc32ParityMismatch;
    }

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

    const InflateSpec = struct {
        name: []const u8,
        zray_op: u8,
        container: deflate.Container,
        compressed: []const u8,
    };

    const inflate_specs = [_]InflateSpec{
        .{ .name = "inflate_raw", .zray_op = 2, .container = .raw, .compressed = raw_zsimd },
        .{ .name = "inflate_zlib", .zray_op = 3, .container = .zlib, .compressed = zlib_zsimd },
        .{ .name = "inflate_gzip", .zray_op = 4, .container = .gzip, .compressed = gzip_zsimd },
    };

    for (inflate_specs) |item| {
        try verifyDeflateRoundtripPair(corpus, z_crc, z_adler, item.compressed, item.container, decomp_buf);

        const r_dec = try zrayBytes(op_arena, item.zray_op, item.compressed, 0);

        if (r_dec.len != corpus.len or !std.mem.eql(u8, r_dec, corpus)) {
            std.debug.print("FAIL: {s}{s} decompression parity mismatch (got {d}B, expected {d}B)\n", .{
                item.name,
                suffix,
                r_dec.len,
                corpus.len,
            });

            return error.InflateParityMismatch;
        }
    }

    const CompSpec = struct {
        name: []const u8,
        zray_op: u8,
        container: deflate.Container,
        level: i32,
        std_opts: flate.Compress.Options,
    };

    const comp_specs = [_]CompSpec{
        .{ .name = "deflate_l1", .zray_op = 5, .container = .raw, .level = 1, .std_opts = .level_1 },
        .{ .name = "deflate_l6", .zray_op = 5, .container = .raw, .level = 6, .std_opts = .level_6 },
        .{ .name = "deflate_l9", .zray_op = 5, .container = .raw, .level = 9, .std_opts = .level_9 },
        .{ .name = "gzip_l6", .zray_op = 7, .container = .gzip, .level = 6, .std_opts = .level_6 },
    };

    for (comp_specs) |spec| {
        const z_len = try deflate.compressInto(corpus, comp_buf, spec.container, spec.level);

        try verifyDeflateRoundtripPair(corpus, z_crc, z_adler, comp_buf[0..z_len], spec.container, decomp_buf);

        const r_comp = try zrayBytes(op_arena, spec.zray_op, corpus, spec.level);

        try verifyDeflateRoundtripPair(corpus, z_crc, z_adler, r_comp, spec.container, decomp_buf);

        if (r_comp.len != z_len) {
            std.debug.print("FAIL: {s}{s} compressed size parity mismatch (zray={d}B vs zsimd={d}B)\n", .{
                spec.name,
                suffix,
                r_comp.len,
                z_len,
            });

            return error.DeflateSizeParityMismatch;
        }
    }

    const ChecksumCtx = struct {
        s: []const u8,
        arena: *std.heap.ArenaAllocator,
        op: u8,
    };

    // 1. adler32
    {
        const row_name = try std.fmt.allocPrint(gpa, "adler32{s}", .{suffix});

        defer gpa.free(row_name);

        const ctx = ChecksumCtx{ .s = corpus, .arena = op_arena, .op = 0 };

        const r_res = try runBench(io, corpus.len, ctx, struct {
            fn f(c: ChecksumCtx) !u64 {
                return try zrayChecksum(c.arena, c.op, blackBoxSlice(c.s));
            }
        }.f);

        const z_res = try runBench(io, corpus.len, ctx, struct {
            fn f(c: ChecksumCtx) !u64 {
                return deflate.adler32(blackBoxSlice(c.s));
            }
        }.f);

        const s_res = try runBench(io, corpus.len, ctx, struct {
            fn f(c: ChecksumCtx) !u64 {
                return std.hash.Adler32.hash(blackBoxSlice(c.s));
            }
        }.f);

        if (r_res.checksum != z_res.checksum or z_res.checksum != s_res.checksum) {
            std.debug.print("FAIL: {s} bench checksum mismatch\n", .{row_name});

            return error.Adler32BenchChecksumMismatch;
        }

        const parity = if (z_res.median_gbps > 0) r_res.median_gbps / z_res.median_gbps else 0;

        min_parity_ratio.* = @min(min_parity_ratio.*, parity);

        const note = try std.fmt.allocPrint(gpa, "PARITY_RATIO={d:.4}", .{parity});

        defer gpa.free(note);
        printRow("zray_compress", row_name, corpus.len, r_res, note);
        printRow("zsimd_deflate", row_name, corpus.len, z_res, "");
        printRow("std_adler32", row_name, corpus.len, s_res, "");
    }

    // 2. crc32
    {
        const row_name = try std.fmt.allocPrint(gpa, "crc32{s}", .{suffix});

        defer gpa.free(row_name);

        const ctx = ChecksumCtx{ .s = corpus, .arena = op_arena, .op = 1 };

        const r_res = try runBench(io, corpus.len, ctx, struct {
            fn f(c: ChecksumCtx) !u64 {
                return try zrayChecksum(c.arena, c.op, blackBoxSlice(c.s));
            }
        }.f);

        const z_res = try runBench(io, corpus.len, ctx, struct {
            fn f(c: ChecksumCtx) !u64 {
                return deflate.crc32(blackBoxSlice(c.s));
            }
        }.f);

        const s_res = try runBench(io, corpus.len, ctx, struct {
            fn f(c: ChecksumCtx) !u64 {
                return std.hash.Crc32.hash(blackBoxSlice(c.s));
            }
        }.f);

        if (r_res.checksum != z_res.checksum or z_res.checksum != s_res.checksum) {
            std.debug.print("FAIL: {s} bench checksum mismatch\n", .{row_name});

            return error.Crc32BenchChecksumMismatch;
        }

        const parity = if (z_res.median_gbps > 0) r_res.median_gbps / z_res.median_gbps else 0;

        min_parity_ratio.* = @min(min_parity_ratio.*, parity);

        const note = try std.fmt.allocPrint(gpa, "PARITY_RATIO={d:.4}", .{parity});

        defer gpa.free(note);
        printRow("zray_compress", row_name, corpus.len, r_res, note);
        printRow("zsimd_deflate", row_name, corpus.len, z_res, "");
        printRow("std_crc32", row_name, corpus.len, s_res, "");
    }

    // 3..5. inflate_raw, inflate_zlib, inflate_gzip
    const InflateCtx = struct {
        src: []const u8,
        dst: []u8,
        container: deflate.Container,
        arena: *std.heap.ArenaAllocator,
        zray_op: u8,
    };

    for (inflate_specs) |item| {
        const row_name = try std.fmt.allocPrint(gpa, "{s}{s}", .{ item.name, suffix });

        defer gpa.free(row_name);

        const ctx = InflateCtx{
            .src = item.compressed,
            .dst = decomp_buf,
            .container = item.container,
            .arena = op_arena,
            .zray_op = item.zray_op,
        };

        const r_res = try runBench(io, corpus.len, ctx, struct {
            fn f(c: InflateCtx) !u64 {
                const out = try zrayBytes(c.arena, c.zray_op, blackBoxSlice(c.src), 0);

                return out.len;
            }
        }.f);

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

        if (r_res.checksum != z_res.checksum or z_res.checksum != s_res.checksum) {
            std.debug.print("FAIL: {s} inflate length mismatch\n", .{row_name});

            return error.InflateBenchChecksumMismatch;
        }

        const parity = if (z_res.median_gbps > 0) r_res.median_gbps / z_res.median_gbps else 0;

        min_parity_ratio.* = @min(min_parity_ratio.*, parity);

        const note = try std.fmt.allocPrint(gpa, "PARITY_RATIO={d:.4}", .{parity});

        defer gpa.free(note);
        printRow("zray_compress", row_name, corpus.len, r_res, note);
        printRow("zsimd_deflate", row_name, corpus.len, z_res, "");
        printRow("std_flate", row_name, corpus.len, s_res, "");
    }

    // 6..9. deflate_l1, deflate_l6, deflate_l9, gzip_l6
    const DeflateCtx = struct {
        src: []const u8,
        dst: []u8,
        window: []u8,
        container: deflate.Container,
        level: i32,
        std_opts: flate.Compress.Options,
        arena: *std.heap.ArenaAllocator,
        zray_op: u8,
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
            .arena = op_arena,
            .zray_op = spec.zray_op,
        };

        const r_res = try runBench(io, corpus.len, ctx, struct {
            fn f(c: DeflateCtx) !u64 {
                const out = try zrayBytes(c.arena, c.zray_op, blackBoxSlice(c.src), c.level);

                return out.len;
            }
        }.f);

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

        if (r_res.checksum != z_res.checksum) {
            std.debug.print("FAIL: {s} bench compressed size mismatch\n", .{row_name});

            return error.DeflateBenchSizeMismatch;
        }

        const parity = if (z_res.median_gbps > 0) r_res.median_gbps / z_res.median_gbps else 0;

        min_parity_ratio.* = @min(min_parity_ratio.*, parity);

        const corpus_f: f64 = @floatFromInt(corpus.len);
        const z_pct: f64 = 100.0 * @as(f64, @floatFromInt(z_out_len)) / corpus_f;
        const s_pct: f64 = 100.0 * @as(f64, @floatFromInt(s_out_len)) / corpus_f;

        const note = try std.fmt.allocPrint(
            gpa,
            "PARITY_RATIO={d:.4} out={d}B ({d:.1}%) vs std={d}B ({d:.1}%)",
            .{ parity, z_out_len, z_pct, s_out_len, s_pct },
        );

        defer gpa.free(note);
        printRow("zray_compress", row_name, corpus.len, r_res, note);
        printRow("zsimd_deflate", row_name, corpus.len, z_res, "");
        printRow("std_flate", row_name, corpus.len, s_res, "");
    }
}

fn loadCanadaCorpus(gpa: std.mem.Allocator, io: std.Io) ![]u8 {
    const primary_paths = [_][]const u8{
        "../../skills/simd-toolchain-benchmark/data/canada.json",
        "skills/simd-toolchain-benchmark/data/canada.json",
    };

    for (primary_paths) |p| {
        if (std.Io.Dir.cwd().readFileAlloc(io, p, gpa, .limited(32 * 1024 * 1024)) catch null) |buf| {
            return buf;
        }
    }

    std.debug.print(
        "NOTE: canada.json not found at ../../skills/simd-toolchain-benchmark/data/canada.json or skills/simd-toolchain-benchmark/data/canada.json; checking fallback paths...\n",
        .{},
    );

    const fallback_paths = [_][]const u8{
        "../../tmp/simdjson-lab/upstream/simdjson-data/jsonexamples/canada.json",
        "tmp/simdjson-lab/upstream/simdjson-data/jsonexamples/canada.json",
    };

    for (fallback_paths) |p| {
        if (std.Io.Dir.cwd().readFileAlloc(io, p, gpa, .limited(32 * 1024 * 1024)) catch null) |buf| {
            return buf;
        }
    }

    std.debug.print("ERROR: canada.json missing in all candidate paths.\n", .{});

    return error.CanadaJsonNotFound;
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    var op_arena = std.heap.ArenaAllocator.init(gpa);

    defer op_arena.deinit();
    std.debug.print("\n--- ST-10b Compress Benchmark: Pure ZX/RX std:compress vs zsimd.deflate (info: std.compress.flate) ---\n", .{});

    var min_parity_ratio: f64 = std.math.inf(f64);
    const mixed_corpus = try buildDeflateMixed1Mb(gpa);

    defer gpa.free(mixed_corpus);

    try benchDeflateCorpus(gpa, io, &op_arena, "_1mb", mixed_corpus, &min_parity_ratio);

    const canada_corpus = try loadCanadaCorpus(gpa, io);

    defer gpa.free(canada_corpus);

    try benchDeflateCorpus(gpa, io, &op_arena, "_canada", canada_corpus, &min_parity_ratio);

    const all_pass = min_parity_ratio >= 0.9400;

    std.debug.print("MIN_PARITY_RATIO={d:.4}\n", .{min_parity_ratio});
    std.debug.print("ALL_PARITY_PASS={s}\n", .{if (all_pass) "true" else "false"});
}
