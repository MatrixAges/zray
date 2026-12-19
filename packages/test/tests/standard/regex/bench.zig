const std = @import("std");
const bench_entry = @import("bench_entry");
const zsimd = @import("zsimd");
const regex = zsimd.regex;
var g_sink_u64: u64 = 0;
const EXPECTED_CORPUS_FNV1A: u64 = 0x2c3ea95e50018850;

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

fn loadCanadaCorpus(gpa: std.mem.Allocator, io: std.Io) ![]u8 {
    const candidates = [_][]const u8{
        "skills/simd-json-benchmark/data/canada.json",
        "../../skills/simd-json-benchmark/data/canada.json",
        "skills/simd-toolchain-benchmark/data/canada.json",
        "../../skills/simd-toolchain-benchmark/data/canada.json",
        "tmp/simdjson-lab/upstream/simdjson-data/jsonexamples/canada.json",
        "../../tmp/simdjson-lab/upstream/simdjson-data/jsonexamples/canada.json",
    };

    for (candidates) |p| {
        if (std.Io.Dir.cwd().readFileAlloc(io, p, gpa, .limited(32 * 1024 * 1024)) catch null) |buf| {
            return buf;
        }
    }

    std.debug.print("ERROR: canada.json missing in all candidate paths.\n", .{});

    return error.CanadaJsonNotFound;
}

const BenchOutput = blk: {
    const ret = @typeInfo(@TypeOf(bench_entry.execute)).@"fn".return_type.?;
    const payload = @typeInfo(ret).error_union.payload;

    break :blk if (@typeInfo(payload) == .pointer) @typeInfo(payload).pointer.child else payload;
};

const CompiledRegexType = @FieldType(BenchOutput, "Compiled");
const CompiledSetType = @FieldType(BenchOutput, "CompiledSet");

fn compileZraySingle(arena: *std.heap.ArenaAllocator, pattern: []const u8) !CompiledRegexType {
    const raw = unwrapResult(try bench_entry.execute(arena, .{
        .CompileSingle = .{
            .pattern = pattern,
            .case_insensitive = false,
            .multi_line = false,
            .dot_all = false,
        },
    }));

    return switch (raw) {
        .Compiled => |c| c,
        else => error.UnexpectedBenchOutput,
    };
}

fn compileZraySet(arena: *std.heap.ArenaAllocator, patterns: []const []const u8) !CompiledSetType {
    const raw = unwrapResult(try bench_entry.execute(arena, .{
        .CompileSet = .{
            .patterns = patterns,
            .case_insensitive = false,
            .multi_line = false,
            .dot_all = false,
        },
    }));

    return switch (raw) {
        .CompiledSet => |c| c,
        else => error.UnexpectedBenchOutput,
    };
}

fn zrayCountMatches(arena: *std.heap.ArenaAllocator, compiled: CompiledRegexType, text: []const u8) !u64 {
    _ = arena.reset(.retain_capacity);

    const raw = unwrapResult(try bench_entry.execute(arena, .{
        .CountMatches = .{
            .compiled = compiled,
            .text = text,
        },
    }));

    return switch (raw) {
        .Count => |n| n,
        else => error.UnexpectedBenchOutput,
    };
}

fn zrayIsMatch(arena: *std.heap.ArenaAllocator, compiled: CompiledRegexType, text: []const u8) !u64 {
    _ = arena.reset(.retain_capacity);

    const raw = unwrapResult(try bench_entry.execute(arena, .{
        .IsMatch = .{
            .compiled = compiled,
            .text = text,
        },
    }));

    return switch (raw) {
        .Bool => |b| if (b) 1 else 0,
        else => error.UnexpectedBenchOutput,
    };
}

fn zrayScanSet(arena: *std.heap.ArenaAllocator, compiled: CompiledSetType, text: []const u8) !u64 {
    _ = arena.reset(.retain_capacity);

    const raw = unwrapResult(try bench_entry.execute(arena, .{
        .ScanSet = .{
            .compiled = compiled,
            .text = text,
        },
    }));

    return switch (raw) {
        .Count => |n| n,
        else => error.UnexpectedBenchOutput,
    };
}

fn zrayStreamScan4k(arena: *std.heap.ArenaAllocator, compiled: CompiledSetType, text: []const u8) !u64 {
    _ = arena.reset(.retain_capacity);

    const raw = unwrapResult(try bench_entry.execute(arena, .{
        .StreamScan4k = .{
            .compiled = compiled,
            .text = text,
            .chunk_size = 4096,
        },
    }));

    return switch (raw) {
        .Count => |n| n,
        else => error.UnexpectedBenchOutput,
    };
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    var compile_arena = std.heap.ArenaAllocator.init(gpa);

    defer compile_arena.deinit();

    var op_arena = std.heap.ArenaAllocator.init(gpa);

    defer op_arena.deinit();
    std.debug.print("\n--- std:regex Parity Benchmark: Pure ZX/RX std:regex vs zsimd.regex ---\n", .{});

    const log_corpus = try buildRegexLogCorpus(gpa, 1024 * 1024);

    defer gpa.free(log_corpus);

    const corpus_hash = fnv1a64(log_corpus);

    std.debug.print("regex_log_corpus bytes={d} fnv1a=0x{x:0>16}\n", .{ log_corpus.len, corpus_hash });

    if (corpus_hash != EXPECTED_CORPUS_FNV1A) {
        std.debug.print("FAIL: expected corpus fnv1a=0x{x:0>16}, got 0x{x:0>16}\n", .{ EXPECTED_CORPUS_FNV1A, corpus_hash });

        return error.CorpusHashMismatch;
    }

    const can_buf = try loadCanadaCorpus(gpa, io);

    defer gpa.free(can_buf);

    var min_parity_ratio: f64 = std.math.inf(f64);

    // Workloads 1..9: single-pattern throughput parity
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

    const ZraySingleCtx = struct {
        compiled: CompiledRegexType,
        hay: []const u8,
        arena: *std.heap.ArenaAllocator,
    };

    const ZsimdSingleCtx = struct {
        re: *const regex.Regex,
        hay: []const u8,
    };

    for (specs) |spec| {
        const hay = if (spec.use_canada) can_buf else log_corpus;
        const zray_compiled = try compileZraySingle(&compile_arena, spec.pattern);
        var zsimd_compiled = try regex.Regex.compile(gpa, spec.pattern, .{});

        defer zsimd_compiled.deinit();

        const zray_count = try zrayCountMatches(&op_arena, zray_compiled, hay);
        const zsimd_count: u64 = @intCast(zsimd_compiled.countMatches(hay));

        if (zray_count != zsimd_count) {
            std.debug.print("FAIL: {s} count parity mismatch (zray={d} vs zsimd={d})\n", .{ spec.name, zray_count, zsimd_count });

            return error.RegexCountParityMismatch;
        }

        const r_res = try runBench(io, hay.len, ZraySingleCtx{
            .compiled = zray_compiled,
            .hay = hay,
            .arena = &op_arena,
        }, struct {
            fn f(c: ZraySingleCtx) !u64 {
                return try zrayCountMatches(c.arena, c.compiled, blackBoxSlice(c.hay));
            }
        }.f);

        const z_res = try runBench(io, hay.len, ZsimdSingleCtx{
            .re = &zsimd_compiled,
            .hay = hay,
        }, struct {
            fn f(c: ZsimdSingleCtx) !u64 {
                return @intCast(c.re.countMatches(blackBoxSlice(c.hay)));
            }
        }.f);

        if (r_res.checksum != z_res.checksum) {
            std.debug.print("FAIL: {s} bench count mismatch (zray={d} vs zsimd={d})\n", .{ spec.name, r_res.checksum, z_res.checksum });

            return error.RegexCountParityMismatch;
        }

        const ratio = if (z_res.median_gbps > 0) r_res.median_gbps / z_res.median_gbps else 0;

        min_parity_ratio = @min(min_parity_ratio, ratio);

        const note = try std.fmt.allocPrint(gpa, "PARITY_RATIO={d:.4} matches={d}", .{ ratio, zsimd_count });

        defer gpa.free(note);
        printRow("zray_regex", spec.name, hay.len, r_res, note);

        const z_note = try std.fmt.allocPrint(gpa, "matches={d} engine={s}", .{ zsimd_count, @tagName(zsimd_compiled.engineKind()) });

        defer gpa.free(z_note);
        printRow("zsimd_regex", spec.name, hay.len, z_res, z_note);
    }

    // Workload 10: Streaming Teddy8 multi-pattern scan (8 alert keywords in 4 KiB chunks)
    {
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

        const zray_set = try compileZraySet(&compile_arena, &alert_pats);
        var zsimd_set = try regex.RegexSet.compile(gpa, &alert_pats, .{});

        defer zsimd_set.deinit();

        const set_hits = try gpa.alloc(regex.SetMatch, 65536);

        defer gpa.free(set_hits);

        const zray_scan_count = try zrayScanSet(&op_arena, zray_set, log_corpus);
        const zray_stream_count = try zrayStreamScan4k(&op_arena, zray_set, log_corpus);

        const zsimd_stream_count: u64 = blk: {
            var st = zsimd_set.initStream();
            var off: usize = 0;
            var total: usize = 0;

            while (off < log_corpus.len) {
                const end = @min(log_corpus.len, off + 4096);
                total += zsimd_set.scanStream(&st, log_corpus[off..end], set_hits);
                off = end;
            }

            total += zsimd_set.finishStream(&st, set_hits);

            break :blk @intCast(total);
        };

        if (zray_stream_count != zsimd_stream_count or zray_scan_count != zsimd_stream_count) {
            std.debug.print(
                "FAIL: stream_set_8kw_4k count mismatch (zray_stream={d} zray_scan={d} zsimd={d})\n",
                .{ zray_stream_count, zray_scan_count, zsimd_stream_count },
            );

            return error.RegexCountParityMismatch;
        }

        const ZraySetCtx = struct {
            compiled: CompiledSetType,
            hay: []const u8,
            arena: *std.heap.ArenaAllocator,
        };

        const ZsimdSetCtx = struct {
            set: *const regex.RegexSet,
            hay: []const u8,
            out: []regex.SetMatch,
        };

        const r_res = try runBench(io, log_corpus.len, ZraySetCtx{
            .compiled = zray_set,
            .hay = log_corpus,
            .arena = &op_arena,
        }, struct {
            fn f(c: ZraySetCtx) !u64 {
                return try zrayStreamScan4k(c.arena, c.compiled, blackBoxSlice(c.hay));
            }
        }.f);

        const z_res = try runBench(io, log_corpus.len, ZsimdSetCtx{
            .set = &zsimd_set,
            .hay = log_corpus,
            .out = set_hits,
        }, struct {
            fn f(c: ZsimdSetCtx) !u64 {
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

        const ratio = if (z_res.median_gbps > 0) r_res.median_gbps / z_res.median_gbps else 0;

        min_parity_ratio = @min(min_parity_ratio, ratio);

        const note = try std.fmt.allocPrint(gpa, "PARITY_RATIO={d:.4} matches={d} chunk=4KiB", .{ ratio, zsimd_stream_count });

        defer gpa.free(note);
        printRow("zray_regex", "stream_set_8kw_4k", log_corpus.len, r_res, note);

        const z_note = try std.fmt.allocPrint(gpa, "matches={d} chunk=4KiB", .{zsimd_stream_count});

        defer gpa.free(z_note);
        printRow("zsimd_regex", "stream_set_8kw_4k", log_corpus.len, z_res, z_note);
    }
    // Workload 11: Anti-ReDoS O(N) latency parity check on "^(a+)+$" against "a" x 26 + "!"
    {
        var evil: [27]u8 = undefined;

        @memset(evil[0..26], 'a');

        evil[26] = '!';

        const zray_redos = try compileZraySingle(&compile_arena, "^(a+)+$");
        var zsimd_redos = try regex.Regex.compile(gpa, "^(a+)+$", .{});

        defer zsimd_redos.deinit();

        const zray_hit = try zrayIsMatch(&op_arena, zray_redos, &evil);
        const zsimd_hit: u64 = if (zsimd_redos.isMatch(&evil)) 1 else 0;

        if (zray_hit != 0 or zsimd_hit != 0) {
            std.debug.print("FAIL: redos_pathological matched unexpectedly (zray={d} zsimd={d})\n", .{ zray_hit, zsimd_hit });

            return error.RegexRedosParityMismatch;
        }

        const r_res = try runBench(io, evil.len, ZraySingleCtx{
            .compiled = zray_redos,
            .hay = &evil,
            .arena = &op_arena,
        }, struct {
            fn f(c: ZraySingleCtx) !u64 {
                return try zrayIsMatch(c.arena, c.compiled, blackBoxSlice(c.hay));
            }
        }.f);

        const z_res = try runBench(io, evil.len, ZsimdSingleCtx{
            .re = &zsimd_redos,
            .hay = &evil,
        }, struct {
            fn f(c: ZsimdSingleCtx) !u64 {
                return if (c.re.isMatch(blackBoxSlice(c.hay))) 1 else 0;
            }
        }.f);

        if (r_res.median_us >= 1000.0) {
            std.debug.print("FAIL: redos_pathological exceeded O(N) latency budget ({d:.2} us)\n", .{r_res.median_us});

            return error.RegexRedosLatencyExceeded;
        }

        const note = try std.fmt.allocPrint(gpa, "matches=0 (anti-ReDoS latency check)", .{});

        defer gpa.free(note);
        printRow("zray_regex", "redos_pathological", evil.len, r_res, note);

        const z_note = try std.fmt.allocPrint(gpa, "matches=0 engine={s}", .{@tagName(zsimd_redos.engineKind())});

        defer gpa.free(z_note);
        printRow("zsimd_regex", "redos_pathological", evil.len, z_res, z_note);
    }
    const all_pass = min_parity_ratio >= 0.9400;

    std.debug.print("MIN_PARITY_RATIO={d:.4}\n", .{min_parity_ratio});
    std.debug.print("ALL_PARITY_PASS={s}\n", .{if (all_pass) "true" else "false"});

    if (!all_pass) {
        return error.ParityRatioBelowThreshold;
    }
}
