const std = @import("std");
const bench_entry = @import("bench_entry");
const zsimd = @import("zsimd");
const simd = @import("simd");
const roaring = zsimd.roaring;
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
    const single_sum = try func(ctx);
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
        .checksum = single_sum,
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

fn unwrapResult(raw: anytype) if (@typeInfo(@TypeOf(raw)) == .pointer) @typeInfo(@TypeOf(raw)).pointer.child else @TypeOf(raw) {
    return if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;
}

const ZrayRoaringBitmap = blk: {
    const fn_info = @typeInfo(@TypeOf(bench_entry.execute)).@"fn";
    const input_ptr_or_val = fn_info.param_types[1].?;
    const InputT = if (@typeInfo(input_ptr_or_val) == .pointer) @typeInfo(input_ptr_or_val).pointer.child else input_ptr_or_val;

    break :blk @FieldType(InputT, "a");
};

fn zrayExecBitmap(arena: *std.heap.ArenaAllocator, op: u8, a: ZrayRoaringBitmap, b: ZrayRoaringBitmap, values: []const u32, r_min: u32, r_max: u32) !ZrayRoaringBitmap {
    const raw = unwrapResult(try bench_entry.execute(arena, .{
        .op = op,
        .a = a,
        .b = b,
        .values = values,
        .range_min = r_min,
        .range_max = r_max,
    }));

    return switch (raw) {
        .Bitmap => |bm| bm,
        else => return error.UnexpectedBenchOutput,
    };
}

fn zrayExecCard(arena: *std.heap.ArenaAllocator, a: ZrayRoaringBitmap, b: ZrayRoaringBitmap) !u64 {
    const raw = unwrapResult(try bench_entry.execute(arena, .{
        .op = 2,
        .a = a,
        .b = b,
        .values = &.{},
        .range_min = 0,
        .range_max = 0,
    }));

    return switch (raw) {
        .Card => |c| c,
        else => return error.UnexpectedBenchOutput,
    };
}

fn zrayExecToArray(arena: *std.heap.ArenaAllocator, a: ZrayRoaringBitmap) ![]const u32 {
    const raw = unwrapResult(try bench_entry.execute(arena, .{
        .op = 6,
        .a = a,
        .b = .{ .entries = &.{} },
        .values = &.{},
        .range_min = 0,
        .range_max = 0,
    }));

    return switch (raw) {
        .Array => |arr| arr,
        else => return error.UnexpectedBenchOutput,
    };
}

fn zrayCard(bm: ZrayRoaringBitmap) u64 {
    var total: u64 = 0;

    for (bm.entries) |e| {
        total += switch (e.container) {
            .Array => |arr| arr.len,
            .Bitmap => |bmp| bmp.card,
            .Run => |runs| blk: {
                var c: u64 = 0;

                for (runs) |r| c += @as(u64, r.length) + 1;

                break :blk c;
            },
        };
    }

    return total;
}

fn verifyPairParity(
    gpa: std.mem.Allocator,
    scratch_arena: *std.heap.ArenaAllocator,
    ra: *const roaring.RoaringBitmap,
    rb: *const roaring.RoaringBitmap,
    ma: *const simd.SimdBitSet,
    mb: *const simd.SimdBitSet,
    za: ZrayRoaringBitmap,
    zb: ZrayRoaringBitmap,
) !void {
    if (ra.cardinality() != ma.cardinality() or ra.cardinality() != zrayCard(za)) {
        return error.RoaringCardinalityMismatch;
    }

    if (rb.cardinality() != mb.cardinality() or rb.cardinality() != zrayCard(zb)) {
        return error.RoaringCardinalityMismatch;
    }

    var r_or = try roaring.RoaringBitmap.unionOf(gpa, ra, rb);

    defer r_or.deinit(gpa);

    var m_or = try simd.SimdBitSet.unionOf(gpa, ma, mb);

    defer m_or.deinit(gpa);

    _ = scratch_arena.reset(.retain_capacity);

    const z_or = try zrayExecBitmap(scratch_arena, 0, za, zb, &.{}, 0, 0);
    const z_or_arr = try zrayExecToArray(scratch_arena, z_or);
    const r_or_arr = try r_or.toArray(gpa);

    defer gpa.free(r_or_arr);

    const m_or_arr = try m_or.toArray(gpa);

    defer gpa.free(m_or_arr);

    if (!std.mem.eql(u32, r_or_arr, m_or_arr) or !std.mem.eql(u32, r_or_arr, z_or_arr)) {
        return error.RoaringUnionParityMismatch;
    }

    var r_and = try roaring.RoaringBitmap.intersectOf(gpa, ra, rb);

    defer r_and.deinit(gpa);

    var m_and = try simd.SimdBitSet.intersectOf(gpa, ma, mb);

    defer m_and.deinit(gpa);

    _ = scratch_arena.reset(.retain_capacity);

    const z_and = try zrayExecBitmap(scratch_arena, 1, za, zb, &.{}, 0, 0);
    const z_and_arr = try zrayExecToArray(scratch_arena, z_and);
    const r_and_arr = try r_and.toArray(gpa);

    defer gpa.free(r_and_arr);

    const m_and_arr = try m_and.toArray(gpa);

    defer gpa.free(m_and_arr);

    if (!std.mem.eql(u32, r_and_arr, m_and_arr) or !std.mem.eql(u32, r_and_arr, z_and_arr)) {
        return error.RoaringIntersectParityMismatch;
    }

    _ = scratch_arena.reset(.retain_capacity);

    const r_card = roaring.RoaringBitmap.andCardinality(ra, rb);
    const m_card = simd.SimdBitSet.andCardinality(ma, mb);
    const z_card = try zrayExecCard(scratch_arena, za, zb);

    if (r_card != m_card or r_card != z_card or r_card != r_and.cardinality()) {
        return error.RoaringAndCardParityMismatch;
    }
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const chunks: usize = 32;
    const universe_bytes: usize = chunks * 65536 / 8;
    var setup_arena = std.heap.ArenaAllocator.init(gpa);

    defer setup_arena.deinit();

    var scratch_arena = std.heap.ArenaAllocator.init(gpa);

    defer scratch_arena.deinit();

    var op_arena = std.heap.ArenaAllocator.init(gpa);

    defer op_arena.deinit();

    var dense_a = roaring.RoaringBitmap.empty;

    defer dense_a.deinit(gpa);

    var dense_b = roaring.RoaringBitmap.empty;

    defer dense_b.deinit(gpa);

    var sparse_a = roaring.RoaringBitmap.empty;

    defer sparse_a.deinit(gpa);

    var sparse_b = roaring.RoaringBitmap.empty;

    defer sparse_b.deinit(gpa);

    var runs_a = roaring.RoaringBitmap.empty;

    defer runs_a.deinit(gpa);

    var runs_b = roaring.RoaringBitmap.empty;

    defer runs_b.deinit(gpa);

    var m_dense_a = simd.SimdBitSet.empty;

    defer m_dense_a.deinit(gpa);

    var m_dense_b = simd.SimdBitSet.empty;

    defer m_dense_b.deinit(gpa);

    var m_sparse_a = simd.SimdBitSet.empty;

    defer m_sparse_a.deinit(gpa);

    var m_sparse_b = simd.SimdBitSet.empty;

    defer m_sparse_b.deinit(gpa);

    var m_runs_a = simd.SimdBitSet.empty;

    defer m_runs_a.deinit(gpa);

    var m_runs_b = simd.SimdBitSet.empty;

    defer m_runs_b.deinit(gpa);

    var dense_vals_a: std.ArrayList(u32) = .empty;

    defer dense_vals_a.deinit(gpa);

    var dense_vals_b: std.ArrayList(u32) = .empty;

    defer dense_vals_b.deinit(gpa);

    var sparse_vals_a: std.ArrayList(u32) = .empty;

    defer sparse_vals_a.deinit(gpa);

    var sparse_vals_b: std.ArrayList(u32) = .empty;

    defer sparse_vals_b.deinit(gpa);

    var z_runs_a: ZrayRoaringBitmap = .{ .entries = &.{} };
    var z_runs_b: ZrayRoaringBitmap = .{ .entries = &.{} };
    var rng_a: u64 = 0x1234_5678_9abc_def0;
    var rng_b: u64 = 0xfedc_ba98_7654_3210;

    for (0..chunks) |k| {
        const base: u32 = @intCast(k * 65536);
        var off_a: u32 = 0;

        while (off_a < 65536) {
            const va = base + off_a;

            try dense_a.add(gpa, va);
            try m_dense_a.add(gpa, va);
            try dense_vals_a.append(gpa, va);

            off_a += if ((splitmix64(&rng_a) & 1) == 0) 1 else 3;
        }

        var off_b: u32 = 1;

        while (off_b < 65536) {
            const vb = base + off_b;

            try dense_b.add(gpa, vb);
            try m_dense_b.add(gpa, vb);
            try dense_vals_b.append(gpa, vb);

            off_b += if ((splitmix64(&rng_b) & 1) == 0) 1 else 3;
        }

        for (0..128) |i| {
            const va = base + @as(u32, @intCast(i * 503 + 7));
            const vb = base + @as(u32, @intCast(if ((i & 1) == 0) i * 503 + 7 else i * 503 + 251));

            try sparse_a.add(gpa, va);
            try m_sparse_a.add(gpa, va);
            try sparse_vals_a.append(gpa, va);
            try sparse_b.add(gpa, vb);
            try m_sparse_b.add(gpa, vb);
            try sparse_vals_b.append(gpa, vb);
        }

        const ranges_a = [_][2]u32{
            .{ base + 2000, base + 12000 },
            .{ base + 16000, base + 30000 },
            .{ base + 35000, base + 48000 },
            .{ base + 52000, base + 62000 },
        };

        for (ranges_a) |rg| {
            try runs_a.addRange(gpa, rg[0], rg[1]);
            try m_runs_a.addRange(gpa, rg[0], rg[1]);

            z_runs_a = try zrayExecBitmap(&setup_arena, 4, z_runs_a, .{ .entries = &.{} }, &.{}, rg[0], rg[1]);
        }

        const ranges_b = [_][2]u32{
            .{ base + 4000, base + 18000 },
            .{ base + 22000, base + 38000 },
            .{ base + 42000, base + 56000 },
            .{ base + 58000, base + 64000 },
        };

        for (ranges_b) |rg| {
            try runs_b.addRange(gpa, rg[0], rg[1]);
            try m_runs_b.addRange(gpa, rg[0], rg[1]);

            z_runs_b = try zrayExecBitmap(&setup_arena, 4, z_runs_b, .{ .entries = &.{} }, &.{}, rg[0], rg[1]);
        }
    }

    _ = try runs_a.runOptimize(gpa);
    _ = try runs_b.runOptimize(gpa);
    _ = try m_runs_a.runOptimize(gpa);
    _ = try m_runs_b.runOptimize(gpa);
    const z_dense_a = try zrayExecBitmap(&setup_arena, 3, .{ .entries = &.{} }, .{ .entries = &.{} }, dense_vals_a.items, 0, 0);
    const z_dense_b = try zrayExecBitmap(&setup_arena, 3, .{ .entries = &.{} }, .{ .entries = &.{} }, dense_vals_b.items, 0, 0);
    const z_sparse_a = try zrayExecBitmap(&setup_arena, 3, .{ .entries = &.{} }, .{ .entries = &.{} }, sparse_vals_a.items, 0, 0);
    const z_sparse_b = try zrayExecBitmap(&setup_arena, 3, .{ .entries = &.{} }, .{ .entries = &.{} }, sparse_vals_b.items, 0, 0);
    z_runs_a = try zrayExecBitmap(&setup_arena, 5, z_runs_a, .{ .entries = &.{} }, &.{}, 0, 0);
    z_runs_b = try zrayExecBitmap(&setup_arena, 5, z_runs_b, .{ .entries = &.{} }, &.{}, 0, 0);

    if (dense_a.containerKindForKey(0) != .bitmap or
        dense_b.containerKindForKey(0) != .bitmap or
        sparse_a.containerKindForKey(0) != .array or
        sparse_b.containerKindForKey(0) != .array or
        runs_a.containerKindForKey(0) != .run or
        runs_b.containerKindForKey(0) != .run)
    {
        return error.RoaringUnexpectedContainerKind;
    }

    try verifyPairParity(gpa, &scratch_arena, &dense_a, &dense_b, &m_dense_a, &m_dense_b, z_dense_a, z_dense_b);
    try verifyPairParity(gpa, &scratch_arena, &sparse_a, &sparse_b, &m_sparse_a, &m_sparse_b, z_sparse_a, z_sparse_b);
    try verifyPairParity(gpa, &scratch_arena, &runs_a, &runs_b, &m_runs_a, &m_runs_b, z_runs_a, z_runs_b);
    try verifyPairParity(gpa, &scratch_arena, &sparse_a, &dense_b, &m_sparse_a, &m_dense_b, z_sparse_a, z_dense_b);
    try verifyPairParity(gpa, &scratch_arena, &runs_a, &dense_b, &m_runs_a, &m_dense_b, z_runs_a, z_dense_b);

    std.debug.print("\n--- ST-9b Roaring Benchmark: Pure RX/ZX std:bitset vs packages/simd vs zsimd.roaring ---\n", .{});

    const OpKind = enum { union_op, intersect_op };

    const PairCtx = struct {
        gpa: std.mem.Allocator,
        arena: *std.heap.ArenaAllocator,
        ra: *const roaring.RoaringBitmap,
        rb: *const roaring.RoaringBitmap,
        ma: *const simd.SimdBitSet,
        mb: *const simd.SimdBitSet,
        za: ZrayRoaringBitmap,
        zb: ZrayRoaringBitmap,
    };

    const Workload = struct {
        name: []const u8,
        op: OpKind,
        ctx: PairCtx,
    };

    const workloads = [_]Workload{
        .{ .name = "roaring_dense_or", .op = .union_op, .ctx = .{ .gpa = gpa, .arena = &op_arena, .ra = &dense_a, .rb = &dense_b, .ma = &m_dense_a, .mb = &m_dense_b, .za = z_dense_a, .zb = z_dense_b } },
        .{ .name = "roaring_dense_and", .op = .intersect_op, .ctx = .{ .gpa = gpa, .arena = &op_arena, .ra = &dense_a, .rb = &dense_b, .ma = &m_dense_a, .mb = &m_dense_b, .za = z_dense_a, .zb = z_dense_b } },
        .{ .name = "roaring_sparse_and", .op = .intersect_op, .ctx = .{ .gpa = gpa, .arena = &op_arena, .ra = &sparse_a, .rb = &sparse_b, .ma = &m_sparse_a, .mb = &m_sparse_b, .za = z_sparse_a, .zb = z_sparse_b } },
        .{ .name = "roaring_sparse_or", .op = .union_op, .ctx = .{ .gpa = gpa, .arena = &op_arena, .ra = &sparse_a, .rb = &sparse_b, .ma = &m_sparse_a, .mb = &m_sparse_b, .za = z_sparse_a, .zb = z_sparse_b } },
        .{ .name = "roaring_runs_or", .op = .union_op, .ctx = .{ .gpa = gpa, .arena = &op_arena, .ra = &runs_a, .rb = &runs_b, .ma = &m_runs_a, .mb = &m_runs_b, .za = z_runs_a, .zb = z_runs_b } },
        .{ .name = "roaring_runs_and", .op = .intersect_op, .ctx = .{ .gpa = gpa, .arena = &op_arena, .ra = &runs_a, .rb = &runs_b, .ma = &m_runs_a, .mb = &m_runs_b, .za = z_runs_a, .zb = z_runs_b } },
    };

    var min_parity_ratio: f64 = std.math.inf(f64);

    for (workloads) |w| {
        const z_res = switch (w.op) {
            .union_op => try runBench(io, universe_bytes, w.ctx, struct {
                fn f(c: PairCtx) !u64 {
                    _ = c.arena.reset(.retain_capacity);

                    const out = try zrayExecBitmap(c.arena, 0, c.za, c.zb, &.{}, 0, 0);

                    return zrayCard(out);
                }
            }.f),
            .intersect_op => try runBench(io, universe_bytes, w.ctx, struct {
                fn f(c: PairCtx) !u64 {
                    _ = c.arena.reset(.retain_capacity);

                    const out = try zrayExecBitmap(c.arena, 1, c.za, c.zb, &.{}, 0, 0);

                    return zrayCard(out);
                }
            }.f),
        };

        const m_res = switch (w.op) {
            .union_op => try runBench(io, universe_bytes, w.ctx, struct {
                fn f(c: PairCtx) !u64 {
                    _ = c.arena.reset(.retain_capacity);
                    const alloc = c.arena.allocator();

                    const out = try simd.SimdBitSet.unionOf(
                        alloc,
                        blackBoxPtr(*const simd.SimdBitSet, c.ma),
                        blackBoxPtr(*const simd.SimdBitSet, c.mb),
                    );

                    return out.cardinality();
                }
            }.f),
            .intersect_op => try runBench(io, universe_bytes, w.ctx, struct {
                fn f(c: PairCtx) !u64 {
                    _ = c.arena.reset(.retain_capacity);

                    const alloc = c.arena.allocator();

                    const out = try simd.SimdBitSet.intersectOf(
                        alloc,
                        blackBoxPtr(*const simd.SimdBitSet, c.ma),
                        blackBoxPtr(*const simd.SimdBitSet, c.mb),
                    );

                    return out.cardinality();
                }
            }.f),
        };

        const r_res = switch (w.op) {
            .union_op => try runBench(io, universe_bytes, w.ctx, struct {
                fn f(c: PairCtx) !u64 {
                    _ = c.arena.reset(.retain_capacity);
                    const alloc = c.arena.allocator();

                    const out = try roaring.RoaringBitmap.unionOf(
                        alloc,
                        blackBoxPtr(*const roaring.RoaringBitmap, c.ra),
                        blackBoxPtr(*const roaring.RoaringBitmap, c.rb),
                    );

                    return out.cardinality();
                }
            }.f),
            .intersect_op => try runBench(io, universe_bytes, w.ctx, struct {
                fn f(c: PairCtx) !u64 {
                    _ = c.arena.reset(.retain_capacity);

                    const alloc = c.arena.allocator();

                    const out = try roaring.RoaringBitmap.intersectOf(
                        alloc,
                        blackBoxPtr(*const roaring.RoaringBitmap, c.ra),
                        blackBoxPtr(*const roaring.RoaringBitmap, c.rb),
                    );

                    return out.cardinality();
                }
            }.f),
        };

        if (z_res.checksum != r_res.checksum or m_res.checksum != r_res.checksum) {
            return error.RoaringBenchChecksumMismatch;
        }

        const parity_ratio = if (r_res.median_gbps > 0) z_res.median_gbps / r_res.median_gbps else 0;
        const simd_parity_ratio = if (r_res.median_gbps > 0) m_res.median_gbps / r_res.median_gbps else 0;

        min_parity_ratio = @min(min_parity_ratio, @min(parity_ratio, simd_parity_ratio));

        const note = try std.fmt.allocPrint(gpa, "PARITY_RATIO={d:.4}", .{parity_ratio});

        defer gpa.free(note);

        const simd_note = try std.fmt.allocPrint(gpa, "SIMD_PARITY_RATIO={d:.4}", .{simd_parity_ratio});

        defer gpa.free(simd_note);
        printRow("zray_roaring", w.name, universe_bytes, z_res, note);
        printRow("simd_roaring", w.name, universe_bytes, m_res, simd_note);
        printRow("zsimd_roaring", w.name, universe_bytes, r_res, "");
    }

    const MixedCtx = struct {
        arena: *std.heap.ArenaAllocator,
        r_pairs: [5][2]*const roaring.RoaringBitmap,
        m_pairs: [5][2]*const simd.SimdBitSet,
        z_pairs: [5][2]ZrayRoaringBitmap,
    };

    const mixed_ctx = MixedCtx{
        .arena = &op_arena,
        .r_pairs = .{
            .{ &dense_a, &dense_b },
            .{ &sparse_a, &sparse_b },
            .{ &runs_a, &runs_b },
            .{ &sparse_a, &dense_b },
            .{ &runs_a, &dense_b },
        },
        .m_pairs = .{
            .{ &m_dense_a, &m_dense_b },
            .{ &m_sparse_a, &m_sparse_b },
            .{ &m_runs_a, &m_runs_b },
            .{ &m_sparse_a, &m_dense_b },
            .{ &m_runs_a, &m_dense_b },
        },
        .z_pairs = .{
            .{ z_dense_a, z_dense_b },
            .{ z_sparse_a, z_sparse_b },
            .{ z_runs_a, z_runs_b },
            .{ z_sparse_a, z_dense_b },
            .{ z_runs_a, z_dense_b },
        },
    };

    const mixed_bytes = universe_bytes * mixed_ctx.r_pairs.len;

    const z_card_res = try runBench(io, mixed_bytes, mixed_ctx, struct {
        fn f(c: MixedCtx) !u64 {
            var sum: u64 = 0;

            for (c.z_pairs) |pair| {
                _ = c.arena.reset(.retain_capacity);
                sum +%= try zrayExecCard(c.arena, pair[0], pair[1]);
            }

            return sum;
        }
    }.f);

    const m_card_res = try runBench(io, mixed_bytes, mixed_ctx, struct {
        fn f(c: MixedCtx) !u64 {
            var sum: u64 = 0;

            for (c.m_pairs) |pair| {
                sum +%= simd.SimdBitSet.andCardinality(
                    blackBoxPtr(*const simd.SimdBitSet, pair[0]),
                    blackBoxPtr(*const simd.SimdBitSet, pair[1]),
                );
            }

            return sum;
        }
    }.f);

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

    if (z_card_res.checksum != r_card_res.checksum or m_card_res.checksum != r_card_res.checksum) {
        return error.RoaringBenchChecksumMismatch;
    }

    const card_parity = if (r_card_res.median_gbps > 0) z_card_res.median_gbps / r_card_res.median_gbps else 0;
    const simd_card_parity = if (r_card_res.median_gbps > 0) m_card_res.median_gbps / r_card_res.median_gbps else 0;

    min_parity_ratio = @min(min_parity_ratio, @min(card_parity, simd_card_parity));

    const card_note = try std.fmt.allocPrint(gpa, "PARITY_RATIO={d:.4}", .{card_parity});

    defer gpa.free(card_note);

    const simd_card_note = try std.fmt.allocPrint(gpa, "SIMD_PARITY_RATIO={d:.4}", .{simd_card_parity});

    defer gpa.free(simd_card_note);
    printRow("zray_roaring", "roaring_and_card", mixed_bytes, z_card_res, card_note);
    printRow("simd_roaring", "roaring_and_card", mixed_bytes, m_card_res, simd_card_note);
    printRow("zsimd_roaring", "roaring_and_card", mixed_bytes, r_card_res, "");

    const all_pass = min_parity_ratio >= 0.9400;

    std.debug.print("MIN_PARITY_RATIO={d:.4}\n", .{min_parity_ratio});
    std.debug.print("ALL_PARITY_PASS={s}\n", .{if (all_pass) "true" else "false"});
}
