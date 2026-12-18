const std = @import("std");
const lexer_bench = @import("lexer_bench").lexer_bench;
const zsimd = @import("zsimd");
const lexer = zsimd.lexer;
var g_sink_u64: u64 = 0;

const BenchResult = struct {
    median_gbps: f64,
    best_gbps: f64,
    median_us: f64,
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

fn nowNs(io: std.Io) i128 {
    return std.Io.Timestamp.now(io, .awake).nanoseconds;
}

fn openCorpusDir(io: std.Io, primary: []const u8, fallback: []const u8) !std.Io.Dir {
    return std.Io.Dir.cwd().openDir(io, primary, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return std.Io.Dir.cwd().openDir(io, fallback, .{ .iterate = true }),
        else => return err,
    };
}

fn buildZxBenchBuffer(gpa: std.mem.Allocator, io: std.Io) ![]u8 {
    const target_bytes: usize = 1024 * 1024;
    var out: std.ArrayList(u8) = .empty;

    errdefer out.deinit(gpa);

    var dir = try openCorpusDir(io, "../compiler/src/zx/frontend/lexer", "packages/compiler/src/zx/frontend/lexer");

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

    return out.toOwnedSlice(gpa);
}

fn mixHash(acc: *u64, v: u64) void {
    acc.* ^= v;
    acc.* *%= 1099511628211;
}

fn checksumZsimd(tokens: []const lexer.Token, comments: []const lexer.Span, diag: lexer.Diagnostic) u64 {
    var h: u64 = 14695981039346656037;

    mixHash(&h, tokens.len);
    mixHash(&h, comments.len);
    mixHash(&h, @intFromEnum(diag.kind));
    mixHash(&h, diag.start);
    mixHash(&h, diag.end);

    for (tokens) |tok| {
        for (@tagName(tok.kind)) |c| mixHash(&h, c);
        for (@tagName(tok.word)) |c| mixHash(&h, c);
        for (@tagName(tok.symbol)) |c| mixHash(&h, c);

        mixHash(&h, tok.span.start);
        mixHash(&h, tok.span.end);
        mixHash(&h, @intFromBool(tok.line_break));
        mixHash(&h, @intFromBool(tok.dollar));
    }

    for (comments) |c| {
        mixHash(&h, c.start);
        mixHash(&h, c.end);
    }

    return h;
}

fn checksumZray(res: anytype) u64 {
    var h: u64 = 14695981039346656037;

    mixHash(&h, res.tokens.len);
    mixHash(&h, res.comments.len);
    mixHash(&h, @intFromEnum(lexer.DiagnosticKind.none));
    mixHash(&h, res.diagnostic.start);
    mixHash(&h, res.diagnostic.end);

    for (res.tokens) |tok| {
        for (@tagName(tok.kind)) |c| mixHash(&h, c);
        for (@tagName(tok.word)) |c| mixHash(&h, c);
        for (@tagName(tok.symbol)) |c| mixHash(&h, c);

        mixHash(&h, tok.span.start);
        mixHash(&h, tok.span.end);
        mixHash(&h, @intFromBool(tok.line_break));
        mixHash(&h, @intFromBool(tok.dollar));
    }

    for (res.comments) |c| {
        mixHash(&h, c.start);
        mixHash(&h, c.end);
    }

    return h;
}

fn verifyParity(
    gpa: std.mem.Allocator,
    src: []const u8,
    tokens: *std.ArrayList(lexer.Token),
    comments: *std.ArrayList(lexer.Span),
    arena: *std.heap.ArenaAllocator,
) !struct { tokens_len: usize, comments_len: usize, checksum: u64 } {
    tokens.clearRetainingCapacity();
    comments.clearRetainingCapacity();

    const simd_diag = try lexer.lexSimdInto(gpa, src, tokens, comments);

    if (simd_diag.kind != .none) return error.LexerParityMismatch;

    const simd_tokens_len = tokens.items.len;
    const simd_comments_len = comments.items.len;
    const simd_sum = checksumZsimd(tokens.items, comments.items, simd_diag);

    tokens.clearRetainingCapacity();
    comments.clearRetainingCapacity();

    const scalar_diag = try lexer.lexScalarInto(gpa, src, tokens, comments);

    if (scalar_diag.kind != .none) return error.LexerParityMismatch;

    const scalar_sum = checksumZsimd(tokens.items, comments.items, scalar_diag);

    if (tokens.items.len != simd_tokens_len or comments.items.len != simd_comments_len or scalar_sum != simd_sum) {
        return error.LexerParityMismatch;
    }

    _ = arena.reset(.retain_capacity);

    const zray_res = try lexer_bench.scan(arena.allocator(), src);

    if (zray_res.diagnostic.message.len != 0) return error.LexerParityMismatch;

    if (zray_res.tokens.len != simd_tokens_len or zray_res.comments.len != simd_comments_len) {
        return error.LexerParityMismatch;
    }

    const zray_sum = checksumZray(zray_res);

    if (zray_sum != simd_sum) return error.LexerParityMismatch;

    return .{
        .tokens_len = simd_tokens_len,
        .comments_len = simd_comments_len,
        .checksum = simd_sum,
    };
}

fn runBench(io: std.Io, bytes: usize, ctx: anytype, comptime func: fn (@TypeOf(ctx)) anyerror!u64) !BenchResult {
    const rounds = 7;
    const inner_batch = 16;

    for (0..8) |_| {
        g_sink_u64 ^= try func(ctx);
    }

    var durations_ns: [rounds]f64 = undefined;
    var last_sum: u64 = 0;

    for (0..rounds) |r| {
        const s = nowNs(io);
        var acc: u64 = 0;

        for (0..inner_batch) |_| {
            acc ^= try func(ctx);
        }

        const e = nowNs(io);

        std.mem.doNotOptimizeAway(&acc);

        g_sink_u64 ^= acc;
        last_sum = acc;
        const elapsed_ns: f64 = @floatFromInt(e - s);
        durations_ns[r] = elapsed_ns / @as(f64, @floatFromInt(inner_batch));
    }

    std.mem.sort(f64, &durations_ns, {}, comptime std.sort.asc(f64));

    const med_ns = durations_ns[rounds / 2];
    const best_ns = durations_ns[0];
    const b_f64: f64 = @floatFromInt(bytes);

    return .{
        .median_gbps = if (med_ns > 0) b_f64 / med_ns else 0,
        .best_gbps = if (best_ns > 0) b_f64 / best_ns else 0,
        .median_us = med_ns / 1000.0,
        .checksum = last_sum,
    };
}

fn printRow(cat: []const u8, name: []const u8, bytes: usize, r: BenchResult, note: []const u8) void {
    std.debug.print("{s:<14}{s:<22}{d:>10} B  med={d:>6.3} GB/s  best={d:>6.3} GB/s  ({d:>8.2} us){s}{s}\n", .{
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

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const zx_src = try buildZxBenchBuffer(gpa, io);

    defer gpa.free(zx_src);

    var tokens: std.ArrayList(lexer.Token) = try .initCapacity(gpa, zx_src.len / 4 + 16);

    defer tokens.deinit(gpa);

    var comments: std.ArrayList(lexer.Span) = try .initCapacity(gpa, 256);

    defer comments.deinit(gpa);

    var arena = std.heap.ArenaAllocator.init(gpa);

    defer arena.deinit();

    const parity = try verifyParity(gpa, zx_src, &tokens, &comments, &arena);
    const note = try std.fmt.allocPrint(gpa, "tok={d} cmt={d}", .{ parity.tokens_len, parity.comments_len });

    defer gpa.free(note);

    const ZrayCtx = struct {
        arena: *std.heap.ArenaAllocator,
        src: []const u8,
    };

    const ZsimdCtx = struct {
        gpa: std.mem.Allocator,
        src: []const u8,
        tokens: *std.ArrayList(lexer.Token),
        comments: *std.ArrayList(lexer.Span),
    };

    const zray_ctx = ZrayCtx{ .arena = &arena, .src = zx_src };
    const zsimd_ctx = ZsimdCtx{ .gpa = gpa, .src = zx_src, .tokens = &tokens, .comments = &comments };

    const zray_res = try runBench(io, zx_src.len, zray_ctx, struct {
        fn f(c: ZrayCtx) !u64 {
            _ = c.arena.reset(.retain_capacity);

            const res = try lexer_bench.scan(c.arena.allocator(), blackBoxSlice(c.src));

            if (res.diagnostic.message.len != 0) return error.UnexpectedLexerDiagnostic;

            return @as(u64, res.tokens.len) ^ (@as(u64, res.comments.len) << 32) ^ res.tokens[res.tokens.len - 1].span.start;
        }
    }.f);

    const zsimd_res = try runBench(io, zx_src.len, zsimd_ctx, struct {
        fn f(c: ZsimdCtx) !u64 {
            c.tokens.clearRetainingCapacity();
            c.comments.clearRetainingCapacity();

            const diag = try lexer.lexSimdInto(c.gpa, blackBoxSlice(c.src), c.tokens, c.comments);

            if (diag.kind != .none) return error.UnexpectedLexerDiagnostic;

            return @as(u64, c.tokens.items.len) ^ (@as(u64, c.comments.items.len) << 32) ^ c.tokens.items[c.tokens.items.len - 1].span.start;
        }
    }.f);

    const scalar_res = try runBench(io, zx_src.len, zsimd_ctx, struct {
        fn f(c: ZsimdCtx) !u64 {
            c.tokens.clearRetainingCapacity();
            c.comments.clearRetainingCapacity();

            const diag = try lexer.lexScalarInto(c.gpa, blackBoxSlice(c.src), c.tokens, c.comments);

            if (diag.kind != .none) return error.UnexpectedLexerDiagnostic;

            return @as(u64, c.tokens.items.len) ^ (@as(u64, c.comments.items.len) << 32) ^ c.tokens.items[c.tokens.items.len - 1].span.start;
        }
    }.f);

    const parity_ratio = if (zsimd_res.median_gbps > 0) zray_res.median_gbps / zsimd_res.median_gbps else 0;
    const scalar_speedup = if (scalar_res.median_gbps > 0) zray_res.median_gbps / scalar_res.median_gbps else 0;

    std.debug.print("\n--- Compaction Lexer Benchmark (corpus={d} B, tok={d}, cmt={d}, checksum=0x{x}) ---\n", .{
        zx_src.len,
        parity.tokens_len,
        parity.comments_len,
        parity.checksum,
    });

    printRow("zray_lex", "compaction_zx_1mb", zx_src.len, zray_res, note);
    printRow("zsimd_lex", "compaction_zx_1mb", zx_src.len, zsimd_res, note);
    printRow("scalar_lex", "compaction_zx_1mb", zx_src.len, scalar_res, note);

    std.debug.print("SUMMARY zray/zsimd={d:.2}% PARITY_RATIO={d:.4} zray/scalar={d:.2}x\n", .{
        parity_ratio * 100.0,
        parity_ratio,
        scalar_speedup,
    });
}
