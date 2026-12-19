const std = @import("std");
const program = @import("program");
const zsimd = @import("zsimd");
const simd = @import("simd");
const allocation_testing = @import("allocation_testing");
const roaring = zsimd.roaring;
const testing = std.testing;
const Arena = std.heap.ArenaAllocator;

const CaseSpec = struct {
    op: []const u8 = "exercise",
    vals_a: []const u32 = &.{},
    vals_b: []const u32 = &.{},
    range_a: []const u32 = &.{},
    range_b: []const u32 = &.{},
    optimize_a: bool = false,
    optimize_b: bool = false,
    remove_run_a: bool = false,
    remove_run_b: bool = false,
    remove_vals: []const u32 = &.{},
    remove_range: []const u32 = &.{},
    use_closed_range: bool = false,
    query_val: u32 = 0,
    select_idx: u64 = 0,
    key: u16 = 0,
};

fn unwrapOutput(raw: anytype) program.Output {
    return if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;
}

fn runZx(arena: *Arena, spec: CaseSpec) !program.Output {
    const raw = try program.execute(arena, .{
        .op = spec.op,
        .vals_a = spec.vals_a,
        .vals_b = spec.vals_b,
        .range_a = spec.range_a,
        .range_b = spec.range_b,
        .optimize_a = spec.optimize_a,
        .optimize_b = spec.optimize_b,
        .remove_run_a = spec.remove_run_a,
        .remove_run_b = spec.remove_run_b,
        .remove_vals = spec.remove_vals,
        .remove_range = spec.remove_range,
        .use_closed_range = spec.use_closed_range,
        .query_val = spec.query_val,
        .select_idx = spec.select_idx,
        .key = spec.key,
    });

    return unwrapOutput(raw);
}

const NormKind = enum { array, bitmap, run };

fn normZxKind(k: anytype) ?NormKind {
    const v = k orelse return null;

    return switch (v) {
        .Array => .array,
        .Bitmap => .bitmap,
        .Run => .run,
    };
}

fn normZsimdKind(k: ?roaring.ContainerKind) ?NormKind {
    const v = k orelse return null;

    return switch (v) {
        .array => .array,
        .bitmap => .bitmap,
        .run => .run,
    };
}

fn normSimdKind(k: ?simd.ContainerKind) ?NormKind {
    const v = k orelse return null;

    return switch (v) {
        .array => .array,
        .bitset => .bitmap,
        .run => .run,
    };
}

fn buildZsimdRoaring(
    allocator: std.mem.Allocator,
    vals: []const u32,
    ranges: []const u32,
    closed: bool,
    single_add: bool,
    optimize: bool,
    remove_run: bool,
    rm_vals: []const u32,
    rm_ranges: []const u32,
) !roaring.RoaringBitmap {
    var bm = roaring.RoaringBitmap.empty;

    errdefer bm.deinit(allocator);

    var i: usize = 0;

    while (i + 1 < ranges.len) : (i += 2) {
        if (closed) {
            try bm.addRangeClosed(allocator, ranges[i], ranges[i + 1]);
        } else {
            try bm.addRange(allocator, ranges[i], ranges[i + 1]);
        }
    }

    if (single_add) {
        for (vals) |v| try bm.add(allocator, v);
    } else {
        try bm.addMany(allocator, vals);
    }

    if (optimize) _ = try bm.runOptimize(allocator);
    if (remove_run) _ = try bm.removeRunCompression(allocator);
    for (rm_vals) |v| bm.remove(allocator, v);

    i = 0;

    while (i + 1 < rm_ranges.len) : (i += 2) {
        try bm.removeRange(allocator, rm_ranges[i], rm_ranges[i + 1]);
    }

    return bm;
}

fn buildScalarBitSet(
    allocator: std.mem.Allocator,
    vals: []const u32,
    ranges: []const u32,
    closed: bool,
    rm_vals: []const u32,
    rm_ranges: []const u32,
) !roaring.ScalarBitSet {
    var bm = roaring.ScalarBitSet.empty;

    errdefer bm.deinit(allocator);

    var i: usize = 0;

    while (i + 1 < ranges.len) : (i += 2) {
        if (closed) {
            try bm.addRangeClosed(allocator, ranges[i], ranges[i + 1]);
        } else {
            try bm.addRange(allocator, ranges[i], ranges[i + 1]);
        }
    }

    for (vals) |v| try bm.add(allocator, v);
    for (rm_vals) |v| bm.remove(v);

    i = 0;

    while (i + 1 < rm_ranges.len) : (i += 2) {
        bm.removeRange(rm_ranges[i], rm_ranges[i + 1]);
    }

    return bm;
}

fn buildSimdBitSet(
    allocator: std.mem.Allocator,
    vals: []const u32,
    ranges: []const u32,
    closed: bool,
    single_add: bool,
    optimize: bool,
    remove_run: bool,
    rm_vals: []const u32,
    rm_ranges: []const u32,
) !simd.SimdBitSet {
    var bm = simd.SimdBitSet.empty;

    errdefer bm.deinit(allocator);

    var i: usize = 0;

    while (i + 1 < ranges.len) : (i += 2) {
        if (closed) {
            try bm.addRangeClosed(allocator, ranges[i], ranges[i + 1]);
        } else {
            try bm.addRange(allocator, ranges[i], ranges[i + 1]);
        }
    }

    if (single_add) {
        for (vals) |v| try bm.add(allocator, v);
    } else {
        try bm.addMany(allocator, vals);
    }

    if (optimize) _ = try bm.runOptimize(allocator);
    if (remove_run) _ = try bm.removeRunCompression(allocator);
    for (rm_vals) |v| bm.remove(allocator, v);

    i = 0;

    while (i + 1 < rm_ranges.len) : (i += 2) {
        try bm.removeRange(allocator, rm_ranges[i], rm_ranges[i + 1]);
    }

    return bm;
}

fn assertParity(allocator: std.mem.Allocator, spec: CaseSpec) !void {
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const single_add = std.mem.eql(u8, spec.op, "single_add");
    const zx = try runZx(&arena, spec);

    var ra = try buildZsimdRoaring(
        allocator,
        spec.vals_a,
        spec.range_a,
        spec.use_closed_range,
        single_add,
        spec.optimize_a,
        spec.remove_run_a,
        spec.remove_vals,
        spec.remove_range,
    );

    defer ra.deinit(allocator);

    var rb = try buildZsimdRoaring(
        allocator,
        spec.vals_b,
        spec.range_b,
        spec.use_closed_range,
        single_add,
        spec.optimize_b,
        spec.remove_run_b,
        &.{},
        &.{},
    );

    defer rb.deinit(allocator);

    var sa = try buildScalarBitSet(
        allocator,
        spec.vals_a,
        spec.range_a,
        spec.use_closed_range,
        spec.remove_vals,
        spec.remove_range,
    );

    defer sa.deinit(allocator);

    var sb = try buildScalarBitSet(
        allocator,
        spec.vals_b,
        spec.range_b,
        spec.use_closed_range,
        &.{},
        &.{},
    );

    defer sb.deinit(allocator);

    var ma = try buildSimdBitSet(
        allocator,
        spec.vals_a,
        spec.range_a,
        spec.use_closed_range,
        single_add,
        spec.optimize_a,
        spec.remove_run_a,
        spec.remove_vals,
        spec.remove_range,
    );

    defer ma.deinit(allocator);

    var mb = try buildSimdBitSet(
        allocator,
        spec.vals_b,
        spec.range_b,
        spec.use_closed_range,
        single_add,
        spec.optimize_b,
        spec.remove_run_b,
        &.{},
        &.{},
    );

    defer mb.deinit(allocator);

    // Array & cardinality checks against all 3 baselines
    const ra_arr = try ra.toArray(allocator);

    defer allocator.free(ra_arr);

    const sa_arr = try sa.toArray(allocator);

    defer allocator.free(sa_arr);

    const ma_arr = try ma.toArray(allocator);

    defer allocator.free(ma_arr);

    try testing.expectEqualSlices(u32, sa_arr, ra_arr);
    try testing.expectEqualSlices(u32, sa_arr, ma_arr);
    try testing.expectEqualSlices(u32, sa_arr, zx.arr_a);

    const rb_arr = try rb.toArray(allocator);

    defer allocator.free(rb_arr);

    const sb_arr = try sb.toArray(allocator);

    defer allocator.free(sb_arr);

    const mb_arr = try mb.toArray(allocator);

    defer allocator.free(mb_arr);

    try testing.expectEqualSlices(u32, sb_arr, rb_arr);
    try testing.expectEqualSlices(u32, sb_arr, mb_arr);
    try testing.expectEqualSlices(u32, sb_arr, zx.arr_b);
    try testing.expectEqual(sa.cardinality(), ra.cardinality());
    try testing.expectEqual(sa.cardinality(), ma.cardinality());
    try testing.expectEqual(sa.cardinality(), zx.card_a);
    try testing.expectEqual(sb.cardinality(), rb.cardinality());
    try testing.expectEqual(sb.cardinality(), mb.cardinality());
    try testing.expectEqual(sb.cardinality(), zx.card_b);

    // Union
    var ru = try roaring.RoaringBitmap.unionOf(allocator, &ra, &rb);

    defer ru.deinit(allocator);

    var su = try roaring.ScalarBitSet.unionOf(allocator, &sa, &sb);

    defer su.deinit(allocator);

    var mu = try simd.SimdBitSet.unionOf(allocator, &ma, &mb);

    defer mu.deinit(allocator);

    const ru_arr = try ru.toArray(allocator);

    defer allocator.free(ru_arr);

    const su_arr = try su.toArray(allocator);

    defer allocator.free(su_arr);

    const mu_arr = try mu.toArray(allocator);

    defer allocator.free(mu_arr);

    try testing.expectEqualSlices(u32, su_arr, ru_arr);
    try testing.expectEqualSlices(u32, su_arr, mu_arr);
    try testing.expectEqualSlices(u32, su_arr, zx.union_arr);

    // Intersect
    var ri = try roaring.RoaringBitmap.intersectOf(allocator, &ra, &rb);

    defer ri.deinit(allocator);

    var si = try roaring.ScalarBitSet.intersectOf(allocator, &sa, &sb);

    defer si.deinit(allocator);

    var mi = try simd.SimdBitSet.intersectOf(allocator, &ma, &mb);

    defer mi.deinit(allocator);

    const ri_arr = try ri.toArray(allocator);

    defer allocator.free(ri_arr);

    const si_arr = try si.toArray(allocator);

    defer allocator.free(si_arr);

    const mi_arr = try mi.toArray(allocator);

    defer allocator.free(mi_arr);

    try testing.expectEqualSlices(u32, si_arr, ri_arr);
    try testing.expectEqualSlices(u32, si_arr, mi_arr);
    try testing.expectEqualSlices(u32, si_arr, zx.inter_arr);

    // Difference
    var rd = try roaring.RoaringBitmap.differenceOf(allocator, &ra, &rb);

    defer rd.deinit(allocator);

    var sd = try roaring.ScalarBitSet.differenceOf(allocator, &sa, &sb);

    defer sd.deinit(allocator);

    var md = try simd.SimdBitSet.differenceOf(allocator, &ma, &mb);

    defer md.deinit(allocator);

    const rd_arr = try rd.toArray(allocator);

    defer allocator.free(rd_arr);

    const sd_arr = try sd.toArray(allocator);

    defer allocator.free(sd_arr);

    const md_arr = try md.toArray(allocator);

    defer allocator.free(md_arr);

    try testing.expectEqualSlices(u32, sd_arr, rd_arr);
    try testing.expectEqualSlices(u32, sd_arr, md_arr);
    try testing.expectEqualSlices(u32, sd_arr, zx.diff_arr);

    // Xor
    var rx = try roaring.RoaringBitmap.xorOf(allocator, &ra, &rb);

    defer rx.deinit(allocator);

    var sx = try roaring.ScalarBitSet.xorOf(allocator, &sa, &sb);

    defer sx.deinit(allocator);

    var mx = try simd.SimdBitSet.xorOf(allocator, &ma, &mb);

    defer mx.deinit(allocator);

    const rx_arr = try rx.toArray(allocator);

    defer allocator.free(rx_arr);

    const sx_arr = try sx.toArray(allocator);

    defer allocator.free(sx_arr);

    const mx_arr = try mx.toArray(allocator);

    defer allocator.free(mx_arr);

    try testing.expectEqualSlices(u32, sx_arr, rx_arr);
    try testing.expectEqualSlices(u32, sx_arr, mx_arr);
    try testing.expectEqualSlices(u32, sx_arr, zx.xor_arr);
    // andCardinality / orCardinality
    try testing.expectEqual(sa.andCardinality(&sb), ra.andCardinality(&rb));
    try testing.expectEqual(sa.andCardinality(&sb), ma.andCardinality(&mb));
    try testing.expectEqual(sa.andCardinality(&sb), zx.and_card);
    try testing.expectEqual(sa.orCardinality(&sb), ra.orCardinality(&rb));
    try testing.expectEqual(sa.orCardinality(&sb), ma.orCardinality(&mb));
    try testing.expectEqual(sa.orCardinality(&sb), zx.or_card);
    // equals / contains / rank / select
    try testing.expectEqual(sa.equals(&sb), ra.equals(&rb));
    try testing.expectEqual(sa.equals(&sb), ma.equals(&mb));
    try testing.expectEqual(sa.equals(&sb), zx.eq_ab);
    try testing.expect(zx.eq_aa);
    try testing.expectEqual(sa.contains(spec.query_val), ra.contains(spec.query_val));
    try testing.expectEqual(sa.contains(spec.query_val), ma.contains(spec.query_val));
    try testing.expectEqual(sa.contains(spec.query_val), zx.contains);
    try testing.expectEqual(sa.rank(spec.query_val), ra.rank(spec.query_val));
    try testing.expectEqual(sa.rank(spec.query_val), ma.rank(spec.query_val));
    try testing.expectEqual(sa.rank(spec.query_val), zx.rank);
    try testing.expectEqual(sa.select(spec.select_idx), ra.select(spec.select_idx));
    try testing.expectEqual(sa.select(spec.select_idx), ma.select(spec.select_idx));
    try testing.expectEqual(sa.select(spec.select_idx), zx.selected);
    // ContainerKind & Stats parity vs zsimd.roaring and packages/simd
    try testing.expectEqual(normZsimdKind(ra.containerKindForKey(spec.key)), normZxKind(zx.kind));
    try testing.expectEqual(normSimdKind(ma.containerKindForKey(spec.key)), normZxKind(zx.kind));

    const r_stats = ra.stats();
    const m_stats = ma.stats();

    try testing.expectEqual(@as(u64, r_stats.array_containers), zx.stats_a.array_containers);
    try testing.expectEqual(@as(u64, r_stats.bitmap_containers), zx.stats_a.bitmap_containers);
    try testing.expectEqual(@as(u64, r_stats.run_containers), zx.stats_a.run_containers);
    try testing.expectEqual(r_stats.cardinality, zx.stats_a.cardinality);
    try testing.expectEqual(@as(u64, r_stats.bytes_used), zx.stats_a.bytes_used);
    try testing.expectEqual(@as(u64, m_stats.array_containers), zx.stats_a.array_containers);
    try testing.expectEqual(@as(u64, m_stats.bitmap_containers), zx.stats_a.bitmap_containers);
    try testing.expectEqual(@as(u64, m_stats.run_containers), zx.stats_a.run_containers);
    try testing.expectEqual(m_stats.cardinality, zx.stats_a.cardinality);
    try testing.expectEqual(@as(u64, m_stats.bytes_used), zx.stats_a.bytes_used);
}

test "std:bitset 3x3 container matrix parity across Array, Bitmap, and Run" {
    const allocator = testing.allocator;
    // Container 0 patterns:
    // - Array: 120 sparse elements
    var arr_vals_a: [120]u32 = undefined;
    var arr_vals_b: [120]u32 = undefined;

    for (0..120) |i| {
        arr_vals_a[i] = @intCast(i * 41 + 3);
        arr_vals_b[i] = @intCast(if ((i & 1) == 0) i * 41 + 3 else i * 41 + 19);
    }

    // - Bitmap: >4096 non-run-compressible elements (step 3 -> ~21845 elements, ~10922 runs > 2048 so runOptimize keeps Bitmap)
    var bmp_vals_a: std.ArrayList(u32) = .empty;

    defer bmp_vals_a.deinit(allocator);

    var bmp_vals_b: std.ArrayList(u32) = .empty;

    defer bmp_vals_b.deinit(allocator);

    var v: u32 = 0;

    while (v < 65536) : (v += 3) {
        try bmp_vals_a.append(allocator, v);

        if ((v & 1) == 0) {
            try bmp_vals_b.append(allocator, v + 1);
        } else {
            try bmp_vals_b.append(allocator, v);
        }
    }

    // - Run: 3 long contiguous runs
    const run_ranges_a = [_]u32{ 1000, 12000, 20000, 35000, 45000, 60000 };
    const run_ranges_b = [_]u32{ 5000, 15000, 25000, 40000, 50000, 63000 };

    const Shape = struct {
        kind: NormKind,
        vals: []const u32,
        ranges: []const u32,
        opt: bool,
    };

    const shapes_a = [_]Shape{
        .{ .kind = .array, .vals = &arr_vals_a, .ranges = &.{}, .opt = false },
        .{ .kind = .bitmap, .vals = bmp_vals_a.items, .ranges = &.{}, .opt = true },
        .{ .kind = .run, .vals = &.{}, .ranges = &run_ranges_a, .opt = true },
    };

    const shapes_b = [_]Shape{
        .{ .kind = .array, .vals = &arr_vals_b, .ranges = &.{}, .opt = false },
        .{ .kind = .bitmap, .vals = bmp_vals_b.items, .ranges = &.{}, .opt = true },
        .{ .kind = .run, .vals = &.{}, .ranges = &run_ranges_b, .opt = true },
    };

    for (shapes_a) |sa| {
        for (shapes_b) |sb| {
            const spec: CaseSpec = .{
                .op = "matrix",
                .vals_a = sa.vals,
                .vals_b = sb.vals,
                .range_a = sa.ranges,
                .range_b = sb.ranges,
                .optimize_a = sa.opt,
                .optimize_b = sb.opt,
                .query_val = 25000,
                .select_idx = 50,
                .key = 0,
            };

            try assertParity(allocator, spec);

            var arena = Arena.init(allocator);

            defer arena.deinit();

            const out = try runZx(&arena, spec);

            try testing.expectEqual(@as(?NormKind, sa.kind), normZxKind(out.kind));
        }
    }
}

test "std:bitset boundary cases: 0, 0xFFFFFFFF, [0, 65535], 4096<->4097 threshold, run split/coalesce" {
    const allocator = testing.allocator;

    // Empty vs empty and empty vs non-empty
    try assertParity(allocator, .{ .op = "exercise" });
    try assertParity(allocator, .{ .op = "single_add", .vals_a = &.{0}, .vals_b = &.{0xFFFF_FFFF}, .query_val = 0xFFFF_FFFF, .select_idx = 0, .key = 0 });

    try assertParity(allocator, .{
        .op = "single_add",
        .vals_a = &.{ 0, 65535, 65536, 0xFFFF_FFFF },
        .vals_b = &.{ 0, 0xFFFF_FFFF },
        .query_val = 0xFFFF_FFFF,
        .select_idx = 3,
        .key = 0xFFFF,
    });

    // Closed range including 0xFFFF_FFFF and full container [0, 65535]
    try assertParity(allocator, .{
        .op = "exercise",
        .range_a = &.{ 0, 65535, 0xFFFF_FFE0, 0xFFFF_FFFF },
        .range_b = &.{ 100, 65500, 0xFFFF_FFF0, 0xFFFF_FFFF },
        .use_closed_range = true,
        .optimize_a = true,
        .optimize_b = true,
        .remove_vals = &.{ 0, 32768, 0xFFFF_FFFF },
        .remove_range = &.{ 1000, 2000 },
        .query_val = 0xFFFF_FFFE,
        .select_idx = 65000,
        .key = 0,
    });

    // 4096 <-> 4097 Array/Bitmap threshold transition (add + remove + shrink)
    var vals_4096: [4096]u32 = undefined;
    var vals_4097: [4097]u32 = undefined;

    for (0..4096) |i| {
        const val: u32 = @intCast(i * 2);
        vals_4096[i] = val;
        vals_4097[i] = val;
    }

    vals_4097[4096] = 10001;

    try assertParity(allocator, .{
        .op = "exercise",
        .vals_a = &vals_4096,
        .vals_b = &vals_4097,
        .query_val = 4096,
        .select_idx = 4095,
        .key = 0,
    });

    // 4097 -> remove 1 -> back to 4096 (Array!)
    try assertParity(allocator, .{
        .op = "exercise",
        .vals_a = &vals_4097,
        .vals_b = &.{ 10, 20 },
        .remove_vals = &.{10001},
        .query_val = 10001,
        .select_idx = 4095,
        .key = 0,
    });

    // Run coalescing, splitting, runOptimize, and removeRunCompression
    try assertParity(allocator, .{
        .op = "exercise",
        .range_a = &.{ 10, 21, 21, 35, 100, 9000 },
        .range_b = &.{ 15, 25, 4000, 12000 },
        .optimize_a = true,
        .optimize_b = true,
        .remove_range = &.{ 12, 18, 5000, 5100 },
        .query_val = 5050,
        .select_idx = 100,
        .key = 0,
    });

    try assertParity(allocator, .{
        .op = "exercise",
        .range_a = &.{ 1000, 9000, 131072, 131200 },
        .range_b = &.{ 2000, 4000 },
        .optimize_a = true,
        .remove_run_a = true,
        .query_val = 131150,
        .select_idx = 8050,
        .key = 2,
    });
}

test "std:bitset 300-case deterministic PRNG differential fuzz parity" {
    const allocator = testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x5eed_b175_e700_0009);
    const rand = prng.random();
    var vals_a: std.ArrayList(u32) = .empty;

    defer vals_a.deinit(allocator);

    var vals_b: std.ArrayList(u32) = .empty;

    defer vals_b.deinit(allocator);

    var range_a: std.ArrayList(u32) = .empty;

    defer range_a.deinit(allocator);

    var range_b: std.ArrayList(u32) = .empty;

    defer range_b.deinit(allocator);

    var rm_vals: std.ArrayList(u32) = .empty;

    defer rm_vals.deinit(allocator);

    var rm_range: std.ArrayList(u32) = .empty;

    defer rm_range.deinit(allocator);

    for (0..300) |case_idx| {
        vals_a.clearRetainingCapacity();
        vals_b.clearRetainingCapacity();
        range_a.clearRetainingCapacity();
        range_b.clearRetainingCapacity();
        rm_vals.clearRetainingCapacity();
        rm_range.clearRetainingCapacity();

        const key_span: u32 = @intCast(rand.intRangeAtMost(usize, 1, 6));
        const n_va = rand.intRangeAtMost(usize, 0, 220);
        const n_vb = rand.intRangeAtMost(usize, 0, 220);

        for (0..n_va) |_| {
            const k: u32 = if (rand.uintLessThan(u8, 16) == 0) 0xFFFF else rand.uintLessThan(u32, key_span);
            const lo: u32 = rand.uintLessThan(u32, 65536);

            try vals_a.append(allocator, (k << 16) | lo);
        }

        for (0..n_vb) |_| {
            const k: u32 = if (rand.uintLessThan(u8, 16) == 0) 0xFFFF else rand.uintLessThan(u32, key_span);
            const lo: u32 = rand.uintLessThan(u32, 65536);

            try vals_b.append(allocator, (k << 16) | lo);
        }

        const n_ra = rand.intRangeAtMost(usize, 0, 4);
        const n_rb = rand.intRangeAtMost(usize, 0, 4);

        for (0..n_ra) |_| {
            const k = rand.uintLessThan(u32, key_span);
            const a0 = (k << 16) | rand.uintLessThan(u32, 65536);
            const len = rand.intRangeAtMost(u32, 0, 12000);
            const a1 = a0 +| len;

            try range_a.append(allocator, a0);
            try range_a.append(allocator, a1);
        }

        for (0..n_rb) |_| {
            const k = rand.uintLessThan(u32, key_span);
            const b0 = (k << 16) | rand.uintLessThan(u32, 65536);
            const len = rand.intRangeAtMost(u32, 0, 12000);
            const b1 = b0 +| len;

            try range_b.append(allocator, b0);
            try range_b.append(allocator, b1);
        }

        const n_rmv = rand.intRangeAtMost(usize, 0, 12);

        for (0..n_rmv) |_| {
            if (vals_a.items.len > 0 and rand.boolean()) {
                try rm_vals.append(allocator, vals_a.items[rand.uintLessThan(usize, vals_a.items.len)]);
            } else {
                const k = rand.uintLessThan(u32, key_span);

                try rm_vals.append(allocator, (k << 16) | rand.uintLessThan(u32, 65536));
            }
        }

        if (rand.boolean()) {
            const k = rand.uintLessThan(u32, key_span);
            const r0 = (k << 16) | rand.uintLessThan(u32, 65536);
            const r1 = r0 +| rand.intRangeAtMost(u32, 0, 8000);

            try rm_range.append(allocator, r0);
            try rm_range.append(allocator, r1);
        }

        const qk = rand.uintLessThan(u32, key_span);

        const qv = if (vals_a.items.len > 0 and rand.boolean())
            vals_a.items[rand.uintLessThan(usize, vals_a.items.len)]

        else
            (qk << 16) | rand.uintLessThan(u32, 65536);

        const sel_idx: u64 = if (rand.uintLessThan(u8, 5) == 0)
            500000
        else
            rand.uintLessThan(u64, 5000);

        try assertParity(allocator, .{
            .op = if ((case_idx & 7) == 0) "single_add" else "fuzz_pair",
            .vals_a = vals_a.items,
            .vals_b = vals_b.items,
            .range_a = range_a.items,
            .range_b = range_b.items,
            .optimize_a = (case_idx & 1) != 0,
            .optimize_b = (case_idx & 2) != 0,
            .remove_run_a = (case_idx % 11) == 0,
            .remove_run_b = (case_idx % 13) == 0,
            .remove_vals = rm_vals.items,
            .remove_range = rm_range.items,
            .use_closed_range = (case_idx % 9) == 0,
            .query_val = qv,
            .select_idx = sel_idx,
            .key = @intCast(rand.uintLessThan(u32, key_span)),
        });
    }
}

fn checkBitsetAllocations(allocator: std.mem.Allocator) !void {
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const out = try runZx(&arena, .{
        .op = "exercise",
        .vals_a = &.{ 1, 5, 100, 70000 },
        .vals_b = &.{ 5, 200, 70000 },
        .range_a = &.{ 1000, 6000 },
        .range_b = &.{ 3000, 8000 },
        .optimize_a = true,
        .optimize_b = true,
        .remove_vals = &.{5},
        .remove_range = &.{ 2000, 2500 },
        .query_val = 3000,
        .select_idx = 10,
        .key = 0,
    });

    try testing.expect(out.card_a > 0);
}

test "std:bitset constants, failing-allocator empty input, and OOM cleanup" {
    var zero_arena = Arena.init(testing.failing_allocator);

    defer zero_arena.deinit();

    {
        const empty_out = try runZx(&zero_arena, .{ .op = "empty_check", .query_val = 42, .select_idx = 0, .key = 0 });

        try testing.expectEqual(@as(u64, 0), empty_out.card_a);
        try testing.expectEqual(@as(u64, 0), empty_out.card_b);
        try testing.expectEqual(@as(u64, 0), empty_out.and_card);
        try testing.expectEqual(@as(u64, 0), empty_out.or_card);
        try testing.expect(empty_out.eq_ab);
        try testing.expect(!empty_out.contains);
        try testing.expectEqual(@as(u64, 0), empty_out.rank);
        try testing.expectEqual(@as(?u32, null), empty_out.selected);
        try testing.expectEqual(@as(?NormKind, null), normZxKind(empty_out.kind));
        try testing.expectEqual(@as(usize, 0), empty_out.arr_a.len);
        try testing.expectEqual(@as(usize, 0), empty_out.union_arr.len);
    }

    var arena = Arena.init(testing.allocator);

    defer arena.deinit();

    {
        const constants = try runZx(&arena, .{ .op = "constants" });

        try testing.expectEqualSlices(
            u64,
            &.{
                roaring.ARRAY_MAX_CARDINALITY,
                roaring.BITMAP_WORDS,
                roaring.RUN_MAX_COUNT,
                65535,
            },
            constants.const_vals,
        );
    }

    try allocation_testing.checkAllAllocationFailures(testing.allocator, checkBitsetAllocations, .{});
}
