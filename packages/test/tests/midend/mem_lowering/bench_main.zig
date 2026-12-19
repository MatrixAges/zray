const std = @import("std");
const bench_entry = @import("bench_entry");
const program_abi = @import("program_abi");
const zsimd = @import("zsimd");
const ZxMem = program_abi.zx.mem;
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

fn unwrapResult(raw: anytype) if (@typeInfo(@TypeOf(raw)) == .pointer and @typeInfo(@TypeOf(raw)).pointer.size == .one) @typeInfo(@TypeOf(raw)).pointer.child else @TypeOf(raw) {
    return if (@typeInfo(@TypeOf(raw)) == .pointer and @typeInfo(@TypeOf(raw)).pointer.size == .one) raw.* else raw;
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

fn checkChecksums(all_ok: *bool, label: []const u8, zray_sum: u64, zsimd_sum: u64) void {
    if (zray_sum != zsimd_sum) {
        std.debug.print("CHECKSUM MISMATCH [{s}]: zray=0x{x:0>16} zsimd=0x{x:0>16}\n", .{ label, zray_sum, zsimd_sum });

        all_ok.* = false;
    }
}

fn recordAndPrint(
    name: []const u8,
    bytes: usize,
    zray_res: BenchResult,
    zsimd_res: BenchResult,
    min_ratio: ?*f64,
) void {
    const ratio = if (zsimd_res.median_gbps > 0) zray_res.median_gbps / zsimd_res.median_gbps else 0;

    if (min_ratio) |mr| {
        mr.* = @min(mr.*, ratio);
    }

    std.debug.print("{s:<26}{d:>10} B  zray_gb_s={d:>7.3}  zsimd_gb_s={d:>7.3}  ratio={d:.4}  zray_us={d:>8.2}  zsimd_us={d:>8.2}\n", .{
        name,
        bytes,
        zray_res.median_gbps,
        zsimd_res.median_gbps,
        ratio,
        zray_res.median_us,
        zsimd_res.median_us,
    });
}

const batch_count: usize = 4096;
const batch_stride: usize = 128;

fn benchBatchCopy(
    gpa: std.mem.Allocator,
    io: std.Io,
    comptime item_len: usize,
    name: []const u8,
    all_ok: *bool,
    min_ratio: *f64,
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

    @memset(dst_arena, 0x55);

    for (0..batch_count) |i| {
        ZxMem.copyBytes(dsts[i], srcs[i]);
    }

    var zray_full_hash: u64 = 14695981039346656037;

    for (dsts) |d| {
        zray_full_hash ^= fnv1a64(d);
        zray_full_hash *%= 1099511628211;
    }

    @memset(dst_arena, 0x55);

    for (0..batch_count) |i| {
        MemSimd.copyBytes(dsts[i], srcs[i]);
    }

    var zsimd_full_hash: u64 = 14695981039346656037;

    for (dsts) |d| {
        zsimd_full_hash ^= fnv1a64(d);
        zsimd_full_hash *%= 1099511628211;
    }

    checkChecksums(all_ok, name, zray_full_hash, zsimd_full_hash);
    @memset(dst_arena, 0);

    const zray_res = try runBench(io, total_bytes, ctx, struct {
        fn f(c: Ctx) !u64 {
            var acc: u64 = 0;

            for (0..batch_count) |i| {
                const s = blackBoxSlice(c.srcs[i]);
                const d = blackBoxMutSlice(c.dsts[i]);

                ZxMem.copyBytes(d, s);

                acc +%= @as(u64, d[0]) +% (@as(u64, d[d.len - 1]) << 8);
            }

            return acc;
        }
    }.f);

    @memset(dst_arena, 0);

    const zsimd_res = try runBench(io, total_bytes, ctx, struct {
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

    checkChecksums(all_ok, name, zray_res.checksum, zsimd_res.checksum);
    recordAndPrint(name, total_bytes, zray_res, zsimd_res, min_ratio);
}

fn benchFixedCopy32(
    gpa: std.mem.Allocator,
    io: std.Io,
    all_ok: *bool,
    min_ratio: *f64,
) !void {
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
        ZxMem.copyBytesFixed(N, dsts[i], srcs[i]);
    }

    var zray_full_hash: u64 = 14695981039346656037;

    for (dsts) |d| {
        zray_full_hash ^= fnv1a64(d[0..]);
        zray_full_hash *%= 1099511628211;
    }

    @memset(dst_arena, 0x55);

    for (0..batch_count) |i| {
        MemSimd.copyBytesFixed(N, dsts[i], srcs[i]);
    }

    var zsimd_full_hash: u64 = 14695981039346656037;

    for (dsts) |d| {
        zsimd_full_hash ^= fnv1a64(d[0..]);
        zsimd_full_hash *%= 1099511628211;
    }

    checkChecksums(all_ok, "mem_copy_fixed_32B_full", zray_full_hash, zsimd_full_hash);
    @memset(dst_arena, 0);

    const zray_res = try runBench(io, total_bytes, ctx, struct {
        fn f(c: Ctx) !u64 {
            var acc: u64 = 0;

            for (0..batch_count) |i| {
                const sp = blackBoxPtr(*const [N]u8, c.srcs[i]);
                const dp = blackBoxPtr(*[N]u8, c.dsts[i]);

                ZxMem.copyBytesFixed(N, dp, sp);

                acc +%= @as(u64, dp[0]) +% (@as(u64, dp[N - 1]) << 8);
            }

            return acc;
        }
    }.f);

    @memset(dst_arena, 0);

    const zsimd_res = try runBench(io, total_bytes, ctx, struct {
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

    checkChecksums(all_ok, "mem_copy_fixed_32B", zray_res.checksum, zsimd_res.checksum);
    recordAndPrint("mem_copy_fixed_32B", total_bytes, zray_res, zsimd_res, min_ratio);
}

fn benchLargeCopy(
    gpa: std.mem.Allocator,
    io: std.Io,
    len: usize,
    name: []const u8,
    all_ok: *bool,
    min_ratio: *f64,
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

    @memset(dst, 0x33);
    ZxMem.copyBytes(dst, src);

    const zray_hash = fnv1a64(dst);

    @memset(dst, 0x33);
    MemSimd.copyBytesLarge(dst, src);

    const zsimd_hash = fnv1a64(dst);

    checkChecksums(all_ok, name, zray_hash, zsimd_hash);
    @memset(dst, 0);

    const zray_res = try runBench(io, len, ctx, struct {
        fn f(c: CopyCtx) !u64 {
            const s = blackBoxSlice(c.src);
            const d = blackBoxMutSlice(c.dst);

            ZxMem.copyBytes(d, s);

            return @as(u64, d[0]) +% (@as(u64, d[d.len - 1]) << 8);
        }
    }.f);

    @memset(dst, 0);

    const zsimd_res = try runBench(io, len, ctx, struct {
        fn f(c: CopyCtx) !u64 {
            const s = blackBoxSlice(c.src);
            const d = blackBoxMutSlice(c.dst);

            MemSimd.copyBytesLarge(d, s);

            return @as(u64, d[0]) +% (@as(u64, d[d.len - 1]) << 8);
        }
    }.f);

    checkChecksums(all_ok, name, zray_res.checksum, zsimd_res.checksum);
    recordAndPrint(name, len, zray_res, zsimd_res, min_ratio);
}

fn benchBatchEql(
    gpa: std.mem.Allocator,
    io: std.Io,
    comptime item_len: usize,
    name: []const u8,
    all_ok: *bool,
    min_ratio: *f64,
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

    const zray_res = try runBench(io, total_bytes, ctx, struct {
        fn f(c: Ctx) !u64 {
            var acc: u64 = 14695981039346656037;

            for (0..batch_count) |i| {
                const eq = ZxMem.eqlBytes(blackBoxSlice(c.a[i]), blackBoxSlice(c.b[i]));

                acc = (acc ^ @intFromBool(eq)) *% 1099511628211;
            }

            return acc;
        }
    }.f);

    const zsimd_res = try runBench(io, total_bytes, ctx, struct {
        fn f(c: Ctx) !u64 {
            var acc: u64 = 14695981039346656037;

            for (0..batch_count) |i| {
                const eq = MemSimd.eqlBytes(blackBoxSlice(c.a[i]), blackBoxSlice(c.b[i]));

                acc = (acc ^ @intFromBool(eq)) *% 1099511628211;
            }

            return acc;
        }
    }.f);

    checkChecksums(all_ok, name, zray_res.checksum, zsimd_res.checksum);
    recordAndPrint(name, total_bytes, zray_res, zsimd_res, min_ratio);
}

fn benchFixedEql16(
    gpa: std.mem.Allocator,
    io: std.Io,
    all_ok: *bool,
    min_ratio: *f64,
) !void {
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

    const zray_res = try runBench(io, total_bytes, ctx, struct {
        fn f(c: Ctx) !u64 {
            var acc: u64 = 14695981039346656037;

            for (0..batch_count) |i| {
                const eq = ZxMem.eqlBytesFixed(N, blackBoxSlice(c.a[i]), blackBoxPtr(*const [N]u8, c.b[i]));

                acc = (acc ^ @intFromBool(eq)) *% 1099511628211;
            }

            return acc;
        }
    }.f);

    const zsimd_res = try runBench(io, total_bytes, ctx, struct {
        fn f(c: Ctx) !u64 {
            var acc: u64 = 14695981039346656037;

            for (0..batch_count) |i| {
                const eq = MemSimd.eqlBytesFixed(N, blackBoxSlice(c.a[i]), blackBoxPtr(*const [N]u8, c.b[i]));

                acc = (acc ^ @intFromBool(eq)) *% 1099511628211;
            }

            return acc;
        }
    }.f);

    checkChecksums(all_ok, "mem_eql_fixed_16B", zray_res.checksum, zsimd_res.checksum);
    recordAndPrint("mem_eql_fixed_16B", total_bytes, zray_res, zsimd_res, min_ratio);
}

fn benchLargeEql(
    gpa: std.mem.Allocator,
    io: std.Io,
    len: usize,
    name: []const u8,
    use_large_api: bool,
    all_ok: *bool,
    min_ratio: *f64,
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

    b[len - 1] ^= 0x01;

    const Ctx = struct {
        a: []const u8,
        b: []const u8,
    };

    const ctx = Ctx{ .a = a, .b = b };

    const zray_res = if (use_large_api)
        try runBench(io, len, ctx, struct {
            fn f(c: Ctx) !u64 {
                return @intFromBool(ZxMem.eqlBytes(blackBoxSlice(c.a), blackBoxSlice(c.b)));
            }
        }.f)
    else
        try runBench(io, len, ctx, struct {
            fn f(c: Ctx) !u64 {
                return @intFromBool(ZxMem.eqlBytes(blackBoxSlice(c.a), blackBoxSlice(c.b)));
            }
        }.f);

    const zsimd_res = if (use_large_api)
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

    checkChecksums(all_ok, name, zray_res.checksum, zsimd_res.checksum);
    recordAndPrint(name, len, zray_res, zsimd_res, min_ratio);
}

fn benchBatchLt(
    gpa: std.mem.Allocator,
    io: std.Io,
    comptime item_len: usize,
    name: []const u8,
    all_ok: *bool,
    min_ratio: *f64,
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
            0 => {},
            1 => {
                a[item_len - 1] = 0x10;
                b[item_len - 1] = 0x20;
            },
            2 => {
                a[item_len - 1] = 0xfe;
                b[item_len - 1] = 0x7f;
            },
            else => {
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

    const zray_res = try runBench(io, total_bytes, ctx, struct {
        fn f(c: Ctx) !u64 {
            var acc: u64 = 14695981039346656037;

            for (0..batch_count) |i| {
                const lt = ZxMem.lessThanBytes(blackBoxSlice(c.a[i]), blackBoxSlice(c.b[i]));

                acc = (acc ^ @intFromBool(lt)) *% 1099511628211;
            }

            return acc;
        }
    }.f);

    const zsimd_res = try runBench(io, total_bytes, ctx, struct {
        fn f(c: Ctx) !u64 {
            var acc: u64 = 14695981039346656037;

            for (0..batch_count) |i| {
                const lt = MemSimd.lessThanBytes(blackBoxSlice(c.a[i]), blackBoxSlice(c.b[i]));

                acc = (acc ^ @intFromBool(lt)) *% 1099511628211;
            }

            return acc;
        }
    }.f);

    checkChecksums(all_ok, name, zray_res.checksum, zsimd_res.checksum);
    recordAndPrint(name, total_bytes, zray_res, zsimd_res, min_ratio);
}

fn benchLargeLt(
    gpa: std.mem.Allocator,
    io: std.Io,
    len: usize,
    name: []const u8,
    use_large_api: bool,
    all_ok: *bool,
    min_ratio: *f64,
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

    a[len - 1] = 0x7f;
    b[len - 1] = 0x80;

    const Ctx = struct {
        a: []const u8,
        b: []const u8,
    };

    const ctx = Ctx{ .a = a, .b = b };

    const zray_res = if (use_large_api)
        try runBench(io, len, ctx, struct {
            fn f(c: Ctx) !u64 {
                return @intFromBool(ZxMem.lessThanBytes(blackBoxSlice(c.a), blackBoxSlice(c.b)));
            }
        }.f)
    else
        try runBench(io, len, ctx, struct {
            fn f(c: Ctx) !u64 {
                return @intFromBool(ZxMem.lessThanBytes(blackBoxSlice(c.a), blackBoxSlice(c.b)));
            }
        }.f);

    const zsimd_res = if (use_large_api)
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

    checkChecksums(all_ok, name, zray_res.checksum, zsimd_res.checksum);
    recordAndPrint(name, len, zray_res, zsimd_res, min_ratio);
}

fn benchZxStrEq12B(gpa: std.mem.Allocator, io: std.Io, all_ok: *bool) !void {
    const item_len = 12;
    const total_bytes = batch_count * item_len;
    const arena_bytes = batch_count * batch_stride;
    const a_arena = try gpa.alloc(u8, arena_bytes);

    defer gpa.free(a_arena);

    const b_arena = try gpa.alloc(u8, arena_bytes);

    defer gpa.free(b_arena);

    var rng: u64 = 0x2A7E012B;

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

        if (i % 4 == 1) {
            b[item_len - 1] ^= 0x01;
        } else if (i % 4 == 2) {
            b[item_len / 2] ^= 0x80;
        }

        a_slices[i] = a;
        b_slices[i] = b;
    }

    var op_arena = std.heap.ArenaAllocator.init(gpa);

    defer op_arena.deinit();

    const ZxCtx = struct {
        arena: *std.heap.ArenaAllocator,
        a: []const []const u8,
        b: []const []const u8,
    };

    const zx_ctx = ZxCtx{ .arena = &op_arena, .a = a_slices, .b = b_slices };

    const zray_res = try runBench(io, total_bytes, zx_ctx, struct {
        fn f(c: ZxCtx) !u64 {
            _ = c.arena.reset(.retain_capacity);

            var acc: u64 = 14695981039346656037;

            for (0..batch_count) |i| {
                const raw = unwrapResult(try bench_entry.execute(c.arena, .{ .StrEq = .{
                    .a = blackBoxSlice(c.a[i]),
                    .b = blackBoxSlice(c.b[i]),
                } }));

                const eq = switch (raw) {
                    .Bool => |v| v,
                    else => return error.UnexpectedBenchOutput,
                };

                acc = (acc ^ @intFromBool(eq)) *% 1099511628211;
            }

            return acc;
        }
    }.f);

    const SimdCtx = struct {
        a: []const []const u8,
        b: []const []const u8,
    };

    const zsimd_res = try runBench(io, total_bytes, SimdCtx{ .a = a_slices, .b = b_slices }, struct {
        fn f(c: SimdCtx) !u64 {
            var acc: u64 = 14695981039346656037;

            for (0..batch_count) |i| {
                const eq = MemSimd.eqlBytes(blackBoxSlice(c.a[i]), blackBoxSlice(c.b[i]));

                acc = (acc ^ @intFromBool(eq)) *% 1099511628211;
            }

            return acc;
        }
    }.f);

    checkChecksums(all_ok, "zx_str_eq_12B", zray_res.checksum, zsimd_res.checksum);
    recordAndPrint("zx_str_eq_12B", total_bytes, zray_res, zsimd_res, null);
}

fn benchZxStrEq4kb(gpa: std.mem.Allocator, io: std.Io, all_ok: *bool) !void {
    const len = 4096;
    const a = try gpa.alignedAlloc(u8, .@"64", len);

    defer gpa.free(a);

    const b = try gpa.alignedAlloc(u8, .@"64", len);

    defer gpa.free(b);

    var rng: u64 = 0x2A7E4096;

    for (a, 0..) |*byte, i| {
        byte.* = @truncate(splitmix64(&rng) ^ i);
    }

    @memcpy(b, a);

    b[len - 1] ^= 0x01;

    var op_arena = std.heap.ArenaAllocator.init(gpa);

    defer op_arena.deinit();

    const ZxCtx = struct {
        arena: *std.heap.ArenaAllocator,
        a: []const u8,
        b: []const u8,
    };

    const zray_res = try runBench(io, len, ZxCtx{ .arena = &op_arena, .a = a, .b = b }, struct {
        fn f(c: ZxCtx) !u64 {
            _ = c.arena.reset(.retain_capacity);

            const raw = unwrapResult(try bench_entry.execute(c.arena, .{ .StrEq = .{
                .a = blackBoxSlice(c.a),
                .b = blackBoxSlice(c.b),
            } }));

            return switch (raw) {
                .Bool => |v| @intFromBool(v),
                else => error.UnexpectedBenchOutput,
            };
        }
    }.f);

    const SimdCtx = struct {
        a: []const u8,
        b: []const u8,
    };

    const zsimd_res = try runBench(io, len, SimdCtx{ .a = a, .b = b }, struct {
        fn f(c: SimdCtx) !u64 {
            return @intFromBool(MemSimd.eqlBytes(blackBoxSlice(c.a), blackBoxSlice(c.b)));
        }
    }.f);

    checkChecksums(all_ok, "zx_str_eq_4kb", zray_res.checksum, zsimd_res.checksum);
    recordAndPrint("zx_str_eq_4kb", len, zray_res, zsimd_res, null);
}

fn benchZxConcatBytes4kb(gpa: std.mem.Allocator, io: std.Io, all_ok: *bool) !void {
    const len = 4096;
    const total_bytes = len * 2;
    const a = try gpa.alignedAlloc(u8, .@"64", len);

    defer gpa.free(a);

    const b = try gpa.alignedAlloc(u8, .@"64", len);

    defer gpa.free(b);

    var rng: u64 = 0xC0CCA74B;

    for (a, 0..) |*byte, i| {
        byte.* = @truncate(splitmix64(&rng) ^ i);
    }

    for (b, 0..) |*byte, i| {
        byte.* = @truncate(splitmix64(&rng) ^ (i *% 5));
    }

    var zray_arena = std.heap.ArenaAllocator.init(gpa);

    defer zray_arena.deinit();

    var zsimd_arena = std.heap.ArenaAllocator.init(gpa);

    defer zsimd_arena.deinit();

    const Ctx = struct {
        arena: *std.heap.ArenaAllocator,
        a: []const u8,
        b: []const u8,
    };

    const zray_res = try runBench(io, total_bytes, Ctx{ .arena = &zray_arena, .a = a, .b = b }, struct {
        fn f(c: Ctx) !u64 {
            _ = c.arena.reset(.retain_capacity);

            const raw = unwrapResult(try bench_entry.execute(c.arena, .{ .ConcatBytes = .{
                .a = blackBoxSlice(c.a),
                .b = blackBoxSlice(c.b),
            } }));

            return switch (raw) {
                .Bytes => |out| fnv1a64(out),
                else => error.UnexpectedBenchOutput,
            };
        }
    }.f);

    const zsimd_res = try runBench(io, total_bytes, Ctx{ .arena = &zsimd_arena, .a = a, .b = b }, struct {
        fn f(c: Ctx) !u64 {
            _ = c.arena.reset(.retain_capacity);

            const sa = blackBoxSlice(c.a);
            const sb = blackBoxSlice(c.b);
            const out = try c.arena.allocator().alloc(u8, sa.len + sb.len);

            MemSimd.copyBytes(out[0..sa.len], sa);
            MemSimd.copyBytes(out[sa.len..], sb);

            return fnv1a64(out);
        }
    }.f);

    checkChecksums(all_ok, "zx_concat_bytes_4kb", zray_res.checksum, zsimd_res.checksum);
    recordAndPrint("zx_concat_bytes_4kb", total_bytes, zray_res, zsimd_res, null);
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;

    std.debug.print("\n--- ST-12b Mem Lowering Parity Benchmark: program_abi.zx.mem vs zsimd.mem.Mem(false) ---\n", .{});

    var all_ok = true;
    var min_parity_ratio: f64 = 1.0;

    // 1. copyBytes (8B, 24B, 48B, 64B, copyBytesFixed(32), 4KB, 64KB, 256KB, 1MB, 4MB)
    try benchBatchCopy(gpa, io, 8, "mem_copy_batch_8B", &all_ok, &min_parity_ratio);
    try benchBatchCopy(gpa, io, 24, "mem_copy_batch_24B", &all_ok, &min_parity_ratio);
    try benchBatchCopy(gpa, io, 48, "mem_copy_batch_48B", &all_ok, &min_parity_ratio);
    try benchBatchCopy(gpa, io, 64, "mem_copy_batch_64B", &all_ok, &min_parity_ratio);
    try benchFixedCopy32(gpa, io, &all_ok, &min_parity_ratio);
    try benchLargeCopy(gpa, io, 4096, "mem_copy_4kb", &all_ok, &min_parity_ratio);
    try benchLargeCopy(gpa, io, 65536, "mem_copy_64kb", &all_ok, &min_parity_ratio);
    try benchLargeCopy(gpa, io, 262144, "mem_copy_256kb", &all_ok, &min_parity_ratio);
    try benchLargeCopy(gpa, io, 1048576, "mem_copy_1mb", &all_ok, &min_parity_ratio);
    try benchLargeCopy(gpa, io, 4194304, "mem_copy_4mb", &all_ok, &min_parity_ratio);
    // 2. eqlBytes (12B, 28B, 56B, eqlBytesFixed(16), 4KB, 64KB, 1MB)
    try benchBatchEql(gpa, io, 12, "mem_eql_batch_12B", &all_ok, &min_parity_ratio);
    try benchBatchEql(gpa, io, 28, "mem_eql_batch_28B", &all_ok, &min_parity_ratio);
    try benchBatchEql(gpa, io, 56, "mem_eql_batch_56B", &all_ok, &min_parity_ratio);
    try benchFixedEql16(gpa, io, &all_ok, &min_parity_ratio);
    try benchLargeEql(gpa, io, 4096, "mem_eql_4kb", false, &all_ok, &min_parity_ratio);
    try benchLargeEql(gpa, io, 65536, "mem_eql_64kb", false, &all_ok, &min_parity_ratio);
    try benchLargeEql(gpa, io, 1048576, "mem_eql_1mb", true, &all_ok, &min_parity_ratio);
    // 3. lessThanBytes (12B, 32B, 64B, 4KB, 64KB, 1MB)
    try benchBatchLt(gpa, io, 12, "mem_lt_batch_12B", &all_ok, &min_parity_ratio);
    try benchBatchLt(gpa, io, 32, "mem_lt_batch_32B", &all_ok, &min_parity_ratio);
    try benchBatchLt(gpa, io, 64, "mem_lt_batch_64B", &all_ok, &min_parity_ratio);
    try benchLargeLt(gpa, io, 4096, "mem_lt_4kb", false, &all_ok, &min_parity_ratio);
    try benchLargeLt(gpa, io, 65536, "mem_lt_64kb", false, &all_ok, &min_parity_ratio);
    try benchLargeLt(gpa, io, 1048576, "mem_lt_1mb", true, &all_ok, &min_parity_ratio);
    // 4. End-to-end ZX calls (strEq at 12B/4KB, concatBytes at 4KB)
    try benchZxStrEq12B(gpa, io, &all_ok);
    try benchZxStrEq4kb(gpa, io, &all_ok);
    try benchZxConcatBytes4kb(gpa, io, &all_ok);

    const all_pass = all_ok and min_parity_ratio >= 0.9400;

    std.debug.print("MIN_PARITY_RATIO={d:.4}\n", .{min_parity_ratio});
    std.debug.print("ALL_PARITY_PASS={s}\n", .{if (all_pass) "true" else "false"});

    if (!all_ok) {
        return error.MemBenchChecksumMismatch;
    }

    if (min_parity_ratio < 0.9400) {
        return error.ParityRatioBelowThreshold;
    }
}
