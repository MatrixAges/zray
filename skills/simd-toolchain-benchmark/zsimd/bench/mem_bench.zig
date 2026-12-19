const std = @import("std");
const zsimd = @import("zsimd");
const MemSimd = zsimd.mem.Mem(false);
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

fn fnv1a64(data: []const u8) u64 {
    var h: u64 = 14695981039346656037;

    for (data) |b| {
        h = (h ^ b) *% 1099511628211;
    }

    return h;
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

fn printComparisonNote(gpa: std.mem.Allocator, cat: []const u8, name: []const u8, bytes: usize, z_res: BenchResult, base_res: BenchResult) !void {
    const speedup = if (base_res.median_gbps > 0) z_res.median_gbps / base_res.median_gbps else 0;
    const note = try std.fmt.allocPrint(gpa, "SPEEDUP={d:.2}x", .{speedup});

    defer gpa.free(note);
    printRow(cat, name, bytes, z_res, note);
}

fn checkChecksums(all_ok: *bool, label: []const u8, a: u64, b: u64) void {
    if (a != b) {
        std.debug.print("CHECKSUM MISMATCH [{s}]: zsimd=0x{x:0>16} std=0x{x:0>16}\n", .{ label, a, b });

        all_ok.* = false;
    }
}

const batch_count: usize = 4096;
const batch_stride: usize = 128;

fn benchBatchCopy(
    gpa: std.mem.Allocator,
    io: std.Io,
    comptime item_len: usize,
    name: []const u8,
    all_ok: *bool,
) !void {
    const total_bytes = batch_count * item_len;
    const arena_bytes = batch_count * batch_stride;
    const src_arena = try gpa.alloc(u8, arena_bytes);

    defer gpa.free(src_arena);

    const dst_arena = try gpa.alloc(u8, arena_bytes);

    defer gpa.free(dst_arena);

    var rng: u64 = 0x123456789ABCDEF0 +% item_len;

    for (src_arena, 0..) |*b, i| {
        b.* = @truncate(splitmix64(&rng) ^ i);
    }

    const srcs = try gpa.alloc([]const u8, batch_count);

    defer gpa.free(srcs);

    const dsts = try gpa.alloc([]u8, batch_count);

    defer gpa.free(dsts);

    for (0..batch_count) |i| {
        const base = i * batch_stride;
        const src_off: usize = @intCast(splitmix64(&rng) & 15);
        const dst_off: usize = @intCast(splitmix64(&rng) & 15);
        srcs[i] = src_arena[base + src_off .. base + src_off + item_len];
        dsts[i] = dst_arena[base + dst_off .. base + dst_off + item_len];
    }

    const Ctx = struct {
        srcs: []const []const u8,
        dsts: []const []u8,
    };

    const ctx = Ctx{ .srcs = srcs, .dsts = dsts };

    // Full-buffer deterministic verification before timing
    @memset(dst_arena, 0x55);

    for (0..batch_count) |i| {
        MemSimd.copyBytes(dsts[i], srcs[i]);
    }

    var z_full_hash: u64 = 14695981039346656037;

    for (dsts) |d| {
        z_full_hash ^= fnv1a64(d);
        z_full_hash *%= 1099511628211;
    }

    @memset(dst_arena, 0x55);

    for (0..batch_count) |i| {
        @memcpy(dsts[i], srcs[i]);
    }

    var s_full_hash: u64 = 14695981039346656037;

    for (dsts) |d| {
        s_full_hash ^= fnv1a64(d);
        s_full_hash *%= 1099511628211;
    }

    checkChecksums(all_ok, name, z_full_hash, s_full_hash);
    @memset(dst_arena, 0);

    const z_res = try runBench(io, total_bytes, ctx, struct {
        fn f(c: Ctx) !u64 {
            var acc: u64 = 0;

            for (0..batch_count) |i| {
                const s = blackBoxSlice(c.srcs[i]);
                const d = blackBoxMutSlice(c.dsts[i]);

                MemSimd.copyBytes(d, s);

                acc +%= @as(u64, d[0]) +% (@as(u64, d[d.len - 1]) << 8);
            }

            return acc;
        }
    }.f);

    @memset(dst_arena, 0);

    const s_res = try runBench(io, total_bytes, ctx, struct {
        fn f(c: Ctx) !u64 {
            var acc: u64 = 0;

            for (0..batch_count) |i| {
                const s = blackBoxSlice(c.srcs[i]);
                const d = blackBoxMutSlice(c.dsts[i]);

                @memcpy(d, s);

                acc +%= @as(u64, d[0]) +% (@as(u64, d[d.len - 1]) << 8);
            }

            return acc;
        }
    }.f);

    checkChecksums(all_ok, name, z_res.checksum, s_res.checksum);

    try printComparisonNote(gpa, "zsimd_mem", name, total_bytes, z_res, s_res);

    printRow("zig_memcpy", name, total_bytes, s_res, "");
}

fn benchFixedCopy32(gpa: std.mem.Allocator, io: std.Io, all_ok: *bool) !void {
    const N = 32;
    const total_bytes = batch_count * N;
    const arena_bytes = batch_count * batch_stride;
    const src_arena = try gpa.alloc(u8, arena_bytes);

    defer gpa.free(src_arena);

    const dst_arena = try gpa.alloc(u8, arena_bytes);

    defer gpa.free(dst_arena);

    var rng: u64 = 0xF1CED032F1CED032;

    for (src_arena, 0..) |*b, i| {
        b.* = @truncate(splitmix64(&rng) ^ (i *% 3));
    }

    const srcs = try gpa.alloc(*const [N]u8, batch_count);

    defer gpa.free(srcs);

    const dsts = try gpa.alloc(*[N]u8, batch_count);

    defer gpa.free(dsts);

    for (0..batch_count) |i| {
        const base = i * batch_stride;
        const src_off: usize = @intCast(splitmix64(&rng) & 15);
        const dst_off: usize = @intCast(splitmix64(&rng) & 15);
        srcs[i] = @ptrCast(src_arena[base + src_off ..].ptr);
        dsts[i] = @ptrCast(dst_arena[base + dst_off ..].ptr);
    }

    const Ctx = struct {
        srcs: []const *const [N]u8,
        dsts: []const *[N]u8,
    };

    const ctx = Ctx{ .srcs = srcs, .dsts = dsts };

    @memset(dst_arena, 0x55);

    for (0..batch_count) |i| {
        MemSimd.copyBytesFixed(N, dsts[i], srcs[i]);
    }

    var z_full_hash: u64 = 14695981039346656037;

    for (dsts) |d| {
        z_full_hash ^= fnv1a64(d[0..]);
        z_full_hash *%= 1099511628211;
    }

    @memset(dst_arena, 0x55);

    for (0..batch_count) |i| {
        @memcpy(dsts[i], srcs[i]);
    }

    var s_full_hash: u64 = 14695981039346656037;

    for (dsts) |d| {
        s_full_hash ^= fnv1a64(d[0..]);
        s_full_hash *%= 1099511628211;
    }

    checkChecksums(all_ok, "mem_copy_fixed_32B_full", z_full_hash, s_full_hash);
    @memset(dst_arena, 0);

    const z_res = try runBench(io, total_bytes, ctx, struct {
        fn f(c: Ctx) !u64 {
            var acc: u64 = 0;

            for (0..batch_count) |i| {
                const sp = blackBoxPtr(*const [N]u8, c.srcs[i]);
                const dp = blackBoxPtr(*[N]u8, c.dsts[i]);

                MemSimd.copyBytesFixed(N, dp, sp);

                acc +%= @as(u64, dp[0]) +% (@as(u64, dp[N - 1]) << 8);
            }

            return acc;
        }
    }.f);

    @memset(dst_arena, 0);

    const s_res = try runBench(io, total_bytes, ctx, struct {
        fn f(c: Ctx) !u64 {
            var acc: u64 = 0;

            for (0..batch_count) |i| {
                const sp = blackBoxPtr(*const [N]u8, c.srcs[i]);
                const dp = blackBoxPtr(*[N]u8, c.dsts[i]);

                @memcpy(dp, sp);

                acc +%= @as(u64, dp[0]) +% (@as(u64, dp[N - 1]) << 8);
            }

            return acc;
        }
    }.f);

    checkChecksums(all_ok, "mem_copy_fixed_32B", z_res.checksum, s_res.checksum);

    try printComparisonNote(gpa, "zsimd_mem", "mem_copy_fixed_32B", total_bytes, z_res, s_res);

    printRow("zig_memcpy", "mem_copy_fixed_32B", total_bytes, s_res, "");
}

fn benchLargeCopy(
    gpa: std.mem.Allocator,
    io: std.Io,
    len: usize,
    name: []const u8,
    head_to_head_nt: bool,
    all_ok: *bool,
) !void {
    const src = try gpa.alignedAlloc(u8, .@"64", len);

    defer gpa.free(src);

    const dst = try gpa.alignedAlloc(u8, .@"64", len);

    defer gpa.free(dst);

    var rng: u64 = 0xCAFE0000 +% len;

    for (src, 0..) |*b, i| {
        b.* = @truncate(splitmix64(&rng) ^ (i >> 3));
    }

    const CopyCtx = struct {
        src: []const u8,
        dst: []u8,
    };

    const ctx = CopyCtx{ .src = src, .dst = dst };
    const src_hash = fnv1a64(src);

    // Full-buffer verify copyBytesLarge
    @memset(dst, 0x33);
    MemSimd.copyBytesLarge(dst, src);
    checkChecksums(all_ok, name, fnv1a64(dst), src_hash);
    // Full-buffer verify copyBytesSimd64
    @memset(dst, 0x33);
    MemSimd.copyBytesSimd64(dst, src);
    checkChecksums(all_ok, name, fnv1a64(dst), src_hash);
    // Full-buffer verify copyBytesNonTemporal
    @memset(dst, 0x33);
    MemSimd.copyBytesNonTemporal(dst, src);
    checkChecksums(all_ok, name, fnv1a64(dst), src_hash);
    @memset(dst, 0);

    const std_res = try runBench(io, len, ctx, struct {
        fn f(c: CopyCtx) !u64 {
            const s = blackBoxSlice(c.src);
            const d = blackBoxMutSlice(c.dst);

            @memcpy(d, s);

            return @as(u64, d[0]) +% (@as(u64, d[d.len - 1]) << 8);
        }
    }.f);

    @memset(dst, 0);

    const large_res = try runBench(io, len, ctx, struct {
        fn f(c: CopyCtx) !u64 {
            const s = blackBoxSlice(c.src);
            const d = blackBoxMutSlice(c.dst);

            MemSimd.copyBytesLarge(d, s);

            return @as(u64, d[0]) +% (@as(u64, d[d.len - 1]) << 8);
        }
    }.f);

    checkChecksums(all_ok, name, large_res.checksum, std_res.checksum);

    if (head_to_head_nt) {
        @memset(dst, 0);

        const simd64_res = try runBench(io, len, ctx, struct {
            fn f(c: CopyCtx) !u64 {
                const s = blackBoxSlice(c.src);
                const d = blackBoxMutSlice(c.dst);

                MemSimd.copyBytesSimd64(d, s);

                return @as(u64, d[0]) +% (@as(u64, d[d.len - 1]) << 8);
            }
        }.f);

        @memset(dst, 0);

        const nt_res = try runBench(io, len, ctx, struct {
            fn f(c: CopyCtx) !u64 {
                const s = blackBoxSlice(c.src);
                const d = blackBoxMutSlice(c.dst);

                MemSimd.copyBytesNonTemporal(d, s);

                return @as(u64, d[0]) +% (@as(u64, d[d.len - 1]) << 8);
            }
        }.f);

        checkChecksums(all_ok, name, simd64_res.checksum, std_res.checksum);
        checkChecksums(all_ok, name, nt_res.checksum, std_res.checksum);

        try printComparisonNote(gpa, "zsimd_mem", name, len, large_res, std_res);
        try printComparisonNote(gpa, "zsimd_simd64", name, len, simd64_res, std_res);
        try printComparisonNote(gpa, "zsimd_nt", name, len, nt_res, std_res);

        printRow("zig_memcpy", name, len, std_res, "");
    } else {
        try printComparisonNote(gpa, "zsimd_mem", name, len, large_res, std_res);

        printRow("zig_memcpy", name, len, std_res, "");
    }
}

fn benchBatchEql(
    gpa: std.mem.Allocator,
    io: std.Io,
    comptime item_len: usize,
    name: []const u8,
    all_ok: *bool,
) !void {
    const total_bytes = batch_count * item_len;
    const arena_bytes = batch_count * batch_stride;
    const a_arena = try gpa.alloc(u8, arena_bytes);

    defer gpa.free(a_arena);

    const b_arena = try gpa.alloc(u8, arena_bytes);

    defer gpa.free(b_arena);

    var rng: u64 = 0xE01B47C4 +% item_len;

    for (a_arena, 0..) |*b, i| {
        b.* = @truncate(splitmix64(&rng) ^ i);
    }

    @memcpy(b_arena, a_arena);

    const a_slices = try gpa.alloc([]const u8, batch_count);

    defer gpa.free(a_slices);

    const b_slices = try gpa.alloc([]const u8, batch_count);

    defer gpa.free(b_slices);

    for (0..batch_count) |i| {
        const base = i * batch_stride;
        const a_off: usize = @intCast(splitmix64(&rng) & 15);
        const b_off: usize = @intCast(splitmix64(&rng) & 15);
        const a = a_arena[base + a_off .. base + a_off + item_len];
        const b = b_arena[base + b_off .. base + b_off + item_len];

        @memcpy(b, a);

        // Mix equal (50%), suffix diff (25%), mid-tail diff (25%)
        const kind = i % 4;

        if (kind == 1) {
            b[item_len - 1] ^= 0x01;
        } else if (kind == 2) {
            b[item_len / 2] ^= 0x80;
        }

        a_slices[i] = a;
        b_slices[i] = b;
    }

    const Ctx = struct {
        a: []const []const u8,
        b: []const []const u8,
    };

    const ctx = Ctx{ .a = a_slices, .b = b_slices };

    const z_res = try runBench(io, total_bytes, ctx, struct {
        fn f(c: Ctx) !u64 {
            var acc: u64 = 14695981039346656037;

            for (0..batch_count) |i| {
                const eq = MemSimd.eqlBytes(blackBoxSlice(c.a[i]), blackBoxSlice(c.b[i]));

                acc = (acc ^ @intFromBool(eq)) *% 1099511628211;
            }

            return acc;
        }
    }.f);

    const s_res = try runBench(io, total_bytes, ctx, struct {
        fn f(c: Ctx) !u64 {
            var acc: u64 = 14695981039346656037;

            for (0..batch_count) |i| {
                const eq = std.mem.eql(u8, blackBoxSlice(c.a[i]), blackBoxSlice(c.b[i]));

                acc = (acc ^ @intFromBool(eq)) *% 1099511628211;
            }

            return acc;
        }
    }.f);

    checkChecksums(all_ok, name, z_res.checksum, s_res.checksum);

    try printComparisonNote(gpa, "zsimd_mem", name, total_bytes, z_res, s_res);

    printRow("zig_std", name, total_bytes, s_res, "");
}

fn benchFixedEql16(gpa: std.mem.Allocator, io: std.Io, all_ok: *bool) !void {
    const N = 16;
    const total_bytes = batch_count * N;
    const arena_bytes = batch_count * batch_stride;
    const a_arena = try gpa.alloc(u8, arena_bytes);

    defer gpa.free(a_arena);

    const b_arena = try gpa.alloc(u8, arena_bytes);

    defer gpa.free(b_arena);

    var rng: u64 = 0xF1CED016;

    for (a_arena, 0..) |*b, i| {
        b.* = @truncate(splitmix64(&rng) ^ i);
    }

    const a_slices = try gpa.alloc([]const u8, batch_count);

    defer gpa.free(a_slices);

    const b_ptrs = try gpa.alloc(*const [N]u8, batch_count);

    defer gpa.free(b_ptrs);

    for (0..batch_count) |i| {
        const base = i * batch_stride;
        const a_off: usize = @intCast(splitmix64(&rng) & 15);
        const b_off: usize = @intCast(splitmix64(&rng) & 15);
        const a = a_arena[base + a_off .. base + a_off + N];
        const b = b_arena[base + b_off .. base + b_off + N];

        @memcpy(b, a);

        if (i % 3 == 1) {
            b[N - 1] ^= 0x01;
        } else if (i % 3 == 2) {
            b[N / 2] ^= 0x40;
        }

        a_slices[i] = a;
        b_ptrs[i] = @ptrCast(b.ptr);
    }

    const Ctx = struct {
        a: []const []const u8,
        b: []const *const [N]u8,
    };

    const ctx = Ctx{ .a = a_slices, .b = b_ptrs };

    const z_res = try runBench(io, total_bytes, ctx, struct {
        fn f(c: Ctx) !u64 {
            var acc: u64 = 14695981039346656037;

            for (0..batch_count) |i| {
                const eq = MemSimd.eqlBytesFixed(N, blackBoxSlice(c.a[i]), blackBoxPtr(*const [N]u8, c.b[i]));

                acc = (acc ^ @intFromBool(eq)) *% 1099511628211;
            }

            return acc;
        }
    }.f);

    const s_res = try runBench(io, total_bytes, ctx, struct {
        fn f(c: Ctx) !u64 {
            var acc: u64 = 14695981039346656037;

            for (0..batch_count) |i| {
                const bp = blackBoxPtr(*const [N]u8, c.b[i]);
                const eq = std.mem.eql(u8, blackBoxSlice(c.a[i]), bp[0..]);

                acc = (acc ^ @intFromBool(eq)) *% 1099511628211;
            }

            return acc;
        }
    }.f);

    checkChecksums(all_ok, "mem_eql_fixed_16B", z_res.checksum, s_res.checksum);

    try printComparisonNote(gpa, "zsimd_mem", "mem_eql_fixed_16B", total_bytes, z_res, s_res);

    printRow("zig_std", "mem_eql_fixed_16B", total_bytes, s_res, "");
}

fn benchLargeEql(
    gpa: std.mem.Allocator,
    io: std.Io,
    len: usize,
    name: []const u8,
    use_large_api: bool,
    all_ok: *bool,
) !void {
    const a = try gpa.alignedAlloc(u8, .@"64", len);

    defer gpa.free(a);

    const b = try gpa.alignedAlloc(u8, .@"64", len);

    defer gpa.free(b);

    var rng: u64 = 0xE017A49E +% len;

    for (a, 0..) |*byte, i| {
        byte.* = @truncate(splitmix64(&rng) ^ i);
    }

    @memcpy(b, a);

    // Match until last byte
    b[len - 1] ^= 0x01;

    const Ctx = struct {
        a: []const u8,
        b: []const u8,
    };

    const ctx = Ctx{ .a = a, .b = b };

    const z_res = if (use_large_api)
        try runBench(io, len, ctx, struct {
            fn f(c: Ctx) !u64 {
                return @intFromBool(MemSimd.eqlBytesLarge(blackBoxSlice(c.a), blackBoxSlice(c.b)));
            }
        }.f)
    else
        try runBench(io, len, ctx, struct {
            fn f(c: Ctx) !u64 {
                return @intFromBool(MemSimd.eqlBytes(blackBoxSlice(c.a), blackBoxSlice(c.b)));
            }
        }.f);

    const s_res = try runBench(io, len, ctx, struct {
        fn f(c: Ctx) !u64 {
            return @intFromBool(std.mem.eql(u8, blackBoxSlice(c.a), blackBoxSlice(c.b)));
        }
    }.f);

    checkChecksums(all_ok, name, z_res.checksum, s_res.checksum);

    try printComparisonNote(gpa, "zsimd_mem", name, len, z_res, s_res);

    printRow("zig_std", name, len, s_res, "");
}

fn benchBatchLt(
    gpa: std.mem.Allocator,
    io: std.Io,
    comptime item_len: usize,
    name: []const u8,
    all_ok: *bool,
) !void {
    const total_bytes = batch_count * item_len;
    const arena_bytes = batch_count * batch_stride;
    const a_arena = try gpa.alloc(u8, arena_bytes);

    defer gpa.free(a_arena);

    const b_arena = try gpa.alloc(u8, arena_bytes);

    defer gpa.free(b_arena);

    var rng: u64 = 0x17B47C4 +% item_len;

    for (a_arena, 0..) |*b, i| {
        b.* = @truncate(splitmix64(&rng) ^ i);
    }

    const a_slices = try gpa.alloc([]const u8, batch_count);

    defer gpa.free(a_slices);

    const b_slices = try gpa.alloc([]const u8, batch_count);

    defer gpa.free(b_slices);

    for (0..batch_count) |i| {
        const base = i * batch_stride;
        const a_off: usize = @intCast(splitmix64(&rng) & 15);
        const b_off: usize = @intCast(splitmix64(&rng) & 15);
        const a = a_arena[base + a_off .. base + a_off + item_len];
        const b = b_arena[base + b_off .. base + b_off + item_len];

        @memcpy(b, a);

        switch (i % 4) {
            0 => {}, // equal
            1 => { // a < b at last byte
                a[item_len - 1] = 0x10;
                b[item_len - 1] = 0x20;
            },
            2 => { // a > b at last byte
                a[item_len - 1] = 0xfe;
                b[item_len - 1] = 0x7f;
            },
            else => { // diff in middle
                a[item_len / 2] = 0x7f;
                b[item_len / 2] = 0x80;
            },
        }

        a_slices[i] = a;
        b_slices[i] = b;
    }

    const Ctx = struct {
        a: []const []const u8,
        b: []const []const u8,
    };

    const ctx = Ctx{ .a = a_slices, .b = b_slices };
    // Verify orderBytes parity across all batch entries
    var z_ord_acc: u64 = 14695981039346656037;
    var s_ord_acc: u64 = 14695981039346656037;

    for (0..batch_count) |i| {
        z_ord_acc = (z_ord_acc ^ @intFromEnum(MemSimd.orderBytes(a_slices[i], b_slices[i]))) *% 1099511628211;
        s_ord_acc = (s_ord_acc ^ @intFromEnum(std.mem.order(u8, a_slices[i], b_slices[i]))) *% 1099511628211;
    }

    checkChecksums(all_ok, name, z_ord_acc, s_ord_acc);

    const z_res = try runBench(io, total_bytes, ctx, struct {
        fn f(c: Ctx) !u64 {
            var acc: u64 = 14695981039346656037;

            for (0..batch_count) |i| {
                const lt = MemSimd.lessThanBytes(blackBoxSlice(c.a[i]), blackBoxSlice(c.b[i]));

                acc = (acc ^ @intFromBool(lt)) *% 1099511628211;
            }

            return acc;
        }
    }.f);

    const s_res = try runBench(io, total_bytes, ctx, struct {
        fn f(c: Ctx) !u64 {
            var acc: u64 = 14695981039346656037;

            for (0..batch_count) |i| {
                const lt = std.mem.lessThan(u8, blackBoxSlice(c.a[i]), blackBoxSlice(c.b[i]));

                acc = (acc ^ @intFromBool(lt)) *% 1099511628211;
            }

            return acc;
        }
    }.f);

    checkChecksums(all_ok, name, z_res.checksum, s_res.checksum);

    try printComparisonNote(gpa, "zsimd_mem", name, total_bytes, z_res, s_res);

    printRow("zig_std", name, total_bytes, s_res, "");
}

fn benchLargeLt(
    gpa: std.mem.Allocator,
    io: std.Io,
    len: usize,
    name: []const u8,
    use_large_api: bool,
    all_ok: *bool,
) !void {
    const a = try gpa.alignedAlloc(u8, .@"64", len);

    defer gpa.free(a);

    const b = try gpa.alignedAlloc(u8, .@"64", len);

    defer gpa.free(b);

    var rng: u64 = 0x177A49E +% len;

    for (a, 0..) |*byte, i| {
        byte.* = @truncate(splitmix64(&rng) ^ i);
    }

    @memcpy(b, a);

    // Match until last byte: a < b
    a[len - 1] = 0x7f;
    b[len - 1] = 0x80;

    const Ctx = struct {
        a: []const u8,
        b: []const u8,
    };

    const ctx = Ctx{ .a = a, .b = b };
    const ord_z = if (use_large_api) MemSimd.orderBytesLarge(a, b) else MemSimd.orderBytes(a, b);
    const ord_s = std.mem.order(u8, a, b);

    checkChecksums(all_ok, name, @intFromEnum(ord_z), @intFromEnum(ord_s));

    const z_res = if (use_large_api)
        try runBench(io, len, ctx, struct {
            fn f(c: Ctx) !u64 {
                return @intFromBool(MemSimd.orderBytesLarge(blackBoxSlice(c.a), blackBoxSlice(c.b)) == .lt);
            }
        }.f)
    else
        try runBench(io, len, ctx, struct {
            fn f(c: Ctx) !u64 {
                return @intFromBool(MemSimd.lessThanBytes(blackBoxSlice(c.a), blackBoxSlice(c.b)));
            }
        }.f);

    const s_res = try runBench(io, len, ctx, struct {
        fn f(c: Ctx) !u64 {
            return @intFromBool(std.mem.lessThan(u8, blackBoxSlice(c.a), blackBoxSlice(c.b)));
        }
    }.f);

    checkChecksums(all_ok, name, z_res.checksum, s_res.checksum);

    try printComparisonNote(gpa, "zsimd_mem", name, len, z_res, s_res);

    printRow("zig_std", name, len, s_res, "");
}

pub fn run(gpa: std.mem.Allocator, io: std.Io) !void {
    std.debug.print("\n--- Pure Zig SIMD: zsimd.mem (copyBytes / eqlBytes / orderBytes / NT stream) ---\n", .{});

    var all_ok = true;

    // 1. Small/medium batched unaligned copy
    try benchBatchCopy(gpa, io, 8, "mem_copy_batch_8B", &all_ok);
    try benchBatchCopy(gpa, io, 24, "mem_copy_batch_24B", &all_ok);
    try benchBatchCopy(gpa, io, 48, "mem_copy_batch_48B", &all_ok);
    try benchBatchCopy(gpa, io, 64, "mem_copy_batch_64B", &all_ok);
    try benchFixedCopy32(gpa, io, &all_ok);
    // 2. Large copy (including head-to-head simd64 vs nt vs @memcpy at >= 256 KiB)
    try benchLargeCopy(gpa, io, 4096, "mem_copy_4kb", false, &all_ok);
    try benchLargeCopy(gpa, io, 65536, "mem_copy_64kb", false, &all_ok);
    try benchLargeCopy(gpa, io, 262144, "mem_copy_256kb", true, &all_ok);
    try benchLargeCopy(gpa, io, 1048576, "mem_copy_1mb", true, &all_ok);
    try benchLargeCopy(gpa, io, 4194304, "mem_copy_4mb", true, &all_ok);
    // 3. Equality (eqlBytes vs std.mem.eql)
    try benchBatchEql(gpa, io, 12, "mem_eql_batch_12B", &all_ok);
    try benchBatchEql(gpa, io, 28, "mem_eql_batch_28B", &all_ok);
    try benchBatchEql(gpa, io, 56, "mem_eql_batch_56B", &all_ok);
    try benchFixedEql16(gpa, io, &all_ok);
    try benchLargeEql(gpa, io, 4096, "mem_eql_4kb", false, &all_ok);
    try benchLargeEql(gpa, io, 65536, "mem_eql_64kb", false, &all_ok);
    try benchLargeEql(gpa, io, 1048576, "mem_eql_1mb", true, &all_ok);
    // 4. Ordering (lessThanBytes / orderBytes vs std.mem.lessThan)
    try benchBatchLt(gpa, io, 12, "mem_lt_batch_12B", &all_ok);
    try benchBatchLt(gpa, io, 32, "mem_lt_batch_32B", &all_ok);
    try benchBatchLt(gpa, io, 64, "mem_lt_batch_64B", &all_ok);
    try benchLargeLt(gpa, io, 4096, "mem_lt_4kb", false, &all_ok);
    try benchLargeLt(gpa, io, 65536, "mem_lt_64kb", false, &all_ok);
    try benchLargeLt(gpa, io, 1048576, "mem_lt_1mb", true, &all_ok);

    if (!all_ok) {
        std.debug.print("MEM_BENCH_CHECKSUM_PASS=false\n", .{});

        return error.MemBenchChecksumMismatch;
    }

    std.debug.print("MEM_BENCH_CHECKSUM_PASS=true\n", .{});
}
